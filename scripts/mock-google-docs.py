#!/usr/bin/env python3
"""Stand-in for Google sign-in, the Docs API and the bits of Drive Ernest uses, for testing.

Run it, then launch Ernest with:
  ERNEST_GOOGLE_AUTH_URL=http://127.0.0.1:8737/auth
  ERNEST_GOOGLE_TOKEN_URL=http://127.0.0.1:8737/token
  ERNEST_GOOGLE_DOCS_URL=http://127.0.0.1:8737/v1/documents
  ERNEST_GOOGLE_DRIVE_URL=http://127.0.0.1:8737
  ERNEST_GOOGLE_EDITOR_URL=http://127.0.0.1:8737/document/d/
Google sends the code back through Ernest's com.googleusercontent.apps.* URL scheme,
and the token endpoint rejects any client_secret.

Documents live in memory (the fixtures are loaded on first use) and support the batchUpdate requests Ernest sends,
with index checks and requiredRevisionId like the real API. Open /document/d/<id>/edit to see a doc;
its "Edit as a collaborator" button changes it remotely to trigger Ernest's conflict prompt. /mock/log lists the writes.
"""
import copy, html, itertools, json, struct, sys, threading, time, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlparse

FIXTURES = Path(__file__).resolve().parent.parent / "Tests/ErnestCoreTests/Fixtures/google-docs"
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8737
CODE, TOKEN = "mock-code", "mock-access-token"
WRITE_SCOPES = ("https://www.googleapis.com/auth/documents", "https://www.googleapis.com/auth/drive.file")
LOCK = threading.Lock()
DOCS, FILES, COPIES, LOG = {}, {}, {}, []
GRANTED = {"scope": ""}
IDS = itertools.count(1)


def png(width=480, height=200):
    rows = b"".join(b"\0" + bytes(c for x in range(width) for c in (48 + x * 150 // width, 134, 246 - y * 80 // height))
                    for y in range(height))
    chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + \
        chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


class Bad(Exception):
    pass


# Document model: a tab body is a list of items. A character is {"ch", "s": textStyle} and a newline also carries
# "p" (its paragraph's style and bullet); an image is {"img": uri}; a table is {"rows": [[cell items]]}.

def u16(ch):
    return len(ch.encode("utf-16-le")) // 2


def size(item):
    if "rows" in item:
        return 1 + sum(1 + sum(1 + body_size(cell) for cell in row) for row in item["rows"])
    return 1 if "img" in item else u16(item["ch"])


def body_size(items):
    return sum(size(item) for item in items)


def newline(p=None):
    return {"ch": "\n", "s": {}, "p": copy.deepcopy(p) if p else {"namedStyleType": "NORMAL_TEXT"}}


def cells(table, offset):
    o = offset + 1
    for row in table["rows"]:
        o += 1
        for cell in row:
            yield cell, o + 1
            o += 1 + body_size(cell)


def locate(items, index, base):
    """The list and position an index points before, descending into table cells."""
    offset = base
    for i, item in enumerate(items):
        if index == offset:
            if "rows" in item:
                raise Bad(f"index {index} is the start of a table")
            return items, i
        end = offset + size(item)
        if "rows" in item and offset < index < end:
            for cell, start in cells(item, offset):
                if start <= index < start + body_size(cell):
                    return locate(cell, index, start)
            raise Bad(f"index {index} is inside a table's structure")
        offset = end
    raise Bad(f"index {index} is past the end of the segment")


def paragraphs(items, base):
    """(start, end, newline item) for each paragraph, including those in table cells."""
    offset, start = base, base
    for item in items:
        if "rows" in item:
            for cell, cell_start in cells(item, offset):
                yield from paragraphs(cell, cell_start)
            offset += size(item)
            start = offset
            continue
        offset += size(item)
        if item.get("ch") == "\n":
            yield start, offset, item
            start = offset


def spans(items, base):
    """(start, end, item) for every non-table item, including those in table cells."""
    offset = base
    for item in items:
        if "rows" in item:
            for cell, cell_start in cells(item, offset):
                yield from spans(cell, cell_start)
        else:
            yield offset, offset + size(item), item
        offset += size(item)


class Tab:
    def __init__(self, tab_id, title, items=None):
        self.id, self.title, self.children = tab_id, title, []
        self.items = items or [newline()]
        self.lists = {}

    def all(self):
        yield self
        for child in self.children:
            yield from child.all()


class Doc:
    def __init__(self, doc_id, title):
        self.id, self.title, self.revision = doc_id, title, 1
        self.tabs = [Tab("t.0", "Tab 1")]

    def tab(self, tab_id):
        found = [tab for top in self.tabs for tab in top.all() if tab.id == (tab_id or self.tabs[0].id)]
        if not found:
            raise Bad(f"no tab {tab_id}")
        return found[0]

    def apply(self, request):
        (kind, body), = request.items()
        target = body.get("location") or body.get("range") or {}
        tab = self.tab(target.get("tabId")) if kind not in ("addDocumentTab", "updateDocumentTabProperties") else None
        if kind == "insertText":
            items, pos = locate(tab.items, target["index"], 1)
            following = next((it for it in items[pos:] if it.get("ch") == "\n"), None)
            before = items[pos - 1] if pos > 0 and items[pos - 1].get("ch") not in (None, "\n") else None
            style = copy.deepcopy((before or {}).get("s") or {})
            new = [newline(following and following["p"]) if ch == "\n" else {"ch": ch, "s": copy.deepcopy(style)} for ch in body["text"]]
            items[pos:pos] = new
        elif kind == "deleteContentRange":
            self.delete(tab, target["startIndex"], target["endIndex"])
        elif kind == "updateTextStyle":
            fields = body["fields"].split(",")
            for start, end, item in spans(tab.items, 1):
                if start >= target["startIndex"] and end <= target["endIndex"]:
                    for field in fields:
                        if field in body["textStyle"]:
                            item["s"][field] = copy.deepcopy(body["textStyle"][field])
                        else:
                            item["s"].pop(field, None)
        elif kind in ("updateParagraphStyle", "createParagraphBullets", "deleteParagraphBullets"):
            list_id = None
            if kind == "createParagraphBullets":
                list_id = f"kix.{next(IDS)}"
                preset = body["bulletPreset"]
                glyph = (["DECIMAL", "ALPHA", "ROMAN"] * 3) if preset.startswith("NUMBERED") else \
                    (["GLYPH_TYPE_UNSPECIFIED"] * 9) if "CHECKBOX" in preset else None
                tab.lists[list_id] = {"listProperties": {"nestingLevels": [{"glyphType": g} for g in glyph] if glyph
                                                         else [{"glyphSymbol": "●"} for _ in range(9)]}}
            touched = [(s, e, nl) for s, e, nl in paragraphs(tab.items, 1)
                       if s < target["endIndex"] and e > target["startIndex"]]
            for _, _, nl in touched:
                if kind == "updateParagraphStyle":
                    for field in body["fields"].split(","):
                        if field in body["paragraphStyle"]:
                            nl["p"][field] = copy.deepcopy(body["paragraphStyle"][field])
                        else:
                            nl["p"].pop(field, None)
                elif kind == "deleteParagraphBullets":
                    nl["p"].pop("bullet", None)
                else:
                    nl["p"]["bullet"] = {"listId": list_id, "nestingLevel": 0}
            if kind == "createParagraphBullets":
                self.strip_tabs(tab, [nl for _, _, nl in touched])
        elif kind == "insertTable":
            items, pos = locate(tab.items, target["index"], 1)
            following = next((it for it in items[pos:] if it.get("ch") == "\n"), None)
            table = {"rows": [[[newline()] for _ in range(body["columns"])] for _ in range(body["rows"])]}
            items[pos:pos] = [newline(following and following["p"]), table]
        elif kind == "insertInlineImage":
            uri = body["uri"]
            if "/uc?" in uri:
                file = FILES.get(parse_qs(urlparse(uri).query).get("id", [""])[0])
                if not file or not file["shared"]:
                    raise Bad("the image at uri could not be retrieved")
                copy_id = f"img{next(IDS)}"
                COPIES[copy_id] = (file["data"], file["type"])
                uri = f"http://127.0.0.1:{PORT}/mock/image/{copy_id}"
            items, pos = locate(tab.items, target["index"], 1)
            items[pos:pos] = [{"img": uri, "s": {}}]
        elif kind == "addDocumentTab":
            props = body.get("tabProperties", {})
            new = Tab(f"t.{next(IDS)}", props.get("title", "Untitled tab"))
            siblings = self.tab(props["parentTabId"]).children if props.get("parentTabId") else self.tabs
            siblings.insert(props.get("index", len(siblings)), new)
            return {"addDocumentTab": {"tabProperties": {"tabId": new.id, "title": new.title}}}
        elif kind == "updateDocumentTabProperties":
            props = body["tabProperties"]
            if "title" in body["fields"].split(","):
                self.tab(props["tabId"]).title = props["title"]
        else:
            raise Bad(f"unsupported request {kind}")
        return {}

    @staticmethod
    def strip_tabs(tab, newlines):
        for items in [tab.items] + [cell for item in tab.items if "rows" in item for row in item["rows"] for cell in row]:
            i = 0
            while i < len(items):
                j = i
                while j < len(items) and items[j].get("ch") != "\n" and "rows" not in items[j]:
                    j += 1
                if j < len(items) and any(items[j] is nl for nl in newlines):
                    level = 0
                    while i + level < j and items[i + level].get("ch") == "\t":
                        level += 1
                    del items[i:i + level]
                    j -= level
                    items[j]["p"]["bullet"]["nestingLevel"] = level
                i = j + 1

    def delete(self, tab, start, end):
        if start >= end:
            raise Bad("empty range")
        total = 1 + body_size(tab.items)
        if end >= total:
            raise Bad("the range can't include the last newline of the segment")
        offset, keep = 1, []
        for i, item in enumerate(tab.items):
            item_end = offset + size(item)
            if "rows" in item and (offset < start < item_end or offset < end < item_end):
                for cell, cell_start in cells(item, offset):
                    if cell_start <= start and end < cell_start + body_size(cell):
                        o, kept = cell_start, []
                        for it in cell:
                            if not (start <= o and o + size(it) <= end):
                                kept.append(it)
                            o += size(it)
                        cell[:] = kept
                        return
                raise Bad("the range partially covers a table")
            inside = start <= offset and item_end <= end
            if inside and item.get("ch") == "\n" and i + 1 < len(tab.items) and "rows" in tab.items[i + 1] \
                    and end <= item_end:
                raise Bad("can't delete the newline before a table")
            if not inside:
                keep.append(item)
            offset = item_end
        tab.items[:] = keep

    # JSON in the Docs API's shape

    def json(self):
        def tab_json(tab, index, parent, level):
            objects = {}
            props = {"tabId": tab.id, "title": tab.title, "index": index, "nestingLevel": level}
            if parent:
                props["parentTabId"] = parent
            content = [{"startIndex": 0, "endIndex": 1, "sectionBreak": {"sectionStyle": {}}}] + serialize(tab.items, 1, objects)
            return {"tabProperties": props, "childTabs": [tab_json(c, i, tab.id, level + 1) for i, c in enumerate(tab.children)],
                    "documentTab": {"body": {"content": content}, "lists": tab.lists, "inlineObjects": objects}}

        return {"documentId": self.id, "title": self.title, "revisionId": f"rev-{self.revision}",
                "tabs": [tab_json(tab, i, None, 0) for i, tab in enumerate(self.tabs)]}


def serialize(items, offset, objects):
    content, paragraph, start = [], [], offset
    for item in items:
        if "rows" in item:
            rows, o = [], offset + 1
            for row in item["rows"]:
                row_start, tcells = o, []
                o += 1
                for cell in row:
                    tcells.append({"startIndex": o, "endIndex": o + 1 + body_size(cell), "content": serialize(cell, o + 1, objects)})
                    o += 1 + body_size(cell)
                rows.append({"startIndex": row_start, "endIndex": o, "tableCells": tcells})
            content.append({"startIndex": offset, "endIndex": o, "table": {
                "rows": len(item["rows"]), "columns": len(item["rows"][0]) if item["rows"] else 0, "tableRows": rows}})
            offset, start = o, o
            continue
        paragraph.append((offset, item))
        offset += size(item)
        if item.get("ch") == "\n":
            elements = []
            for at, it in paragraph:
                if "img" in it:
                    object_id = f"kix.obj{len(objects) + 1}"
                    objects[object_id] = {"inlineObjectProperties": {"embeddedObject": {"imageProperties": {"contentUri": it["img"]}}}}
                    elements.append({"startIndex": at, "endIndex": at + 1, "inlineObjectElement": {"inlineObjectId": object_id, "textStyle": {}}})
                elif elements and "textRun" in elements[-1] and elements[-1]["textRun"]["textStyle"] == it["s"]:
                    elements[-1]["textRun"]["content"] += it["ch"]
                    elements[-1]["endIndex"] += size(it)
                else:
                    elements.append({"startIndex": at, "endIndex": at + size(it), "textRun": {"content": it["ch"], "textStyle": copy.deepcopy(it["s"])}})
            style = {k: v for k, v in item["p"].items() if k != "bullet"}
            element = {"startIndex": start, "endIndex": offset, "paragraph": {"elements": elements, "paragraphStyle": style}}
            if "bullet" in item["p"]:
                element["paragraph"]["bullet"] = copy.deepcopy(item["p"]["bullet"])
            content.append(element)
            paragraph, start = [], offset
    return content


def load_fixture(doc_id):
    file = FIXTURES / f"{doc_id}.json"
    if not file.is_file():
        return None
    data = json.loads(file.read_text())
    doc = Doc(doc_id, data.get("title", "Untitled"))

    def items_of(content, objects):
        items = []
        for element in content:
            if "paragraph" in element:
                para = element["paragraph"]
                for el in para.get("elements", []):
                    if "textRun" in el:
                        for ch in el["textRun"]["content"].replace("\n", ""):
                            items.append({"ch": ch, "s": copy.deepcopy(el["textRun"].get("textStyle", {}))})
                    elif "inlineObjectElement" in el:
                        props = objects.get(el["inlineObjectElement"]["inlineObjectId"], {})
                        uri = props.get("inlineObjectProperties", {}).get("embeddedObject", {}).get("imageProperties", {}).get("contentUri", "")
                        items.append({"img": uri, "s": {}})
                p = copy.deepcopy(para.get("paragraphStyle", {}))
                if "bullet" in para:
                    p["bullet"] = copy.deepcopy(para["bullet"])
                items.append(newline(p))
            elif "table" in element:
                items.append({"rows": [[items_of(cell.get("content", []), objects) or [newline()] for cell in row.get("tableCells", [])]
                                       for row in element["table"].get("tableRows", [])]})
        return items or [newline()]

    def tab_of(data):
        props, body = data.get("tabProperties", {}), data.get("documentTab", {})
        tab = Tab(props.get("tabId", "t.0"), props.get("title", "Tab"), items_of(body.get("body", {}).get("content", []), body.get("inlineObjects", {})))
        tab.lists = copy.deepcopy(body.get("lists", {}))
        tab.children = [tab_of(child) for child in data.get("childTabs", [])]
        return tab

    doc.tabs = [tab_of(t) for t in data["tabs"]] if "tabs" in data else \
        [tab_of({"tabProperties": {"tabId": "t.0", "title": doc.title}, "documentTab": data})]
    return doc


def get_doc(doc_id):
    if doc_id not in DOCS:
        loaded = load_fixture(doc_id)
        if loaded:
            DOCS[doc_id] = loaded
    return DOCS.get(doc_id)


def plain(tab, limit=None):
    return "".join(it.get("ch", "") for it in tab.items)[:limit]


def render(doc, tab_id):
    tab = doc.tab(tab_id)
    data = doc.json()
    found = [t for top in data["tabs"] for t in walk(top) if t["tabProperties"]["tabId"] == tab.id][0]["documentTab"]
    lists, objects = found["lists"], found["inlineObjects"]

    def runs(paragraph):
        out = []
        for el in paragraph["elements"]:
            if "inlineObjectElement" in el:
                uri = objects[el["inlineObjectElement"]["inlineObjectId"]]["inlineObjectProperties"]["embeddedObject"]["imageProperties"]["contentUri"]
                out.append(f'<img src="{html.escape(uri)}">')
                continue
            run = el["textRun"]
            text = html.escape(run["content"].rstrip("\n")).replace("\v", "<br>")
            style = run["textStyle"]
            if style.get("bold"): text = f"<b>{text}</b>"
            if style.get("italic"): text = f"<i>{text}</i>"
            if style.get("strikethrough"): text = f"<s>{text}</s>"
            font = style.get("weightedFontFamily", {}).get("fontFamily", "")
            if "Mono" in font: text = f"<code>{text}</code>"
            if font == "STIX Two Text": text = f'<span class="math">{text}</span>'
            link = style.get("link", {})
            if link.get("url"): text = f'<a href="{html.escape(link["url"])}">{text}</a>'
            elif link.get("tabId"): text = f'<a href="?tab={html.escape(link["tabId"])}">{text}</a>'
            out.append(text)
        return "".join(out)

    def block(content):
        out, counters = [], {}
        for element in content:
            if "table" in element:
                rows = "".join("<tr>" + "".join(f"<td>{block(c['content'])}</td>" for c in r["tableCells"]) + "</tr>" for r in element["table"]["tableRows"])
                out.append(f"<table>{rows}</table>")
                continue
            if "paragraph" not in element:
                continue
            p = element["paragraph"]
            body = runs(p)
            style = p["paragraphStyle"]
            named = style.get("namedStyleType", "NORMAL_TEXT")
            if "bullet" in p:
                b = p["bullet"]
                level = b.get("nestingLevel", 0)
                levels = lists.get(b["listId"], {}).get("listProperties", {}).get("nestingLevels", [{}])
                glyph = levels[min(level, len(levels) - 1)].get("glyphType")
                key = (b["listId"], level)
                counters[key] = counters.get(key, 0) + 1
                marker = f"{counters[key]}." if glyph in ("DECIMAL", "ALPHA", "ROMAN") else "☐" if glyph == "GLYPH_TYPE_UNSPECIFIED" else "•"
                out.append(f'<p class="li" style="margin-left:{24 + level * 24}px"><span class="m">{marker}</span>{body}</p>')
            elif named.startswith("HEADING_") or named == "TITLE":
                n = 1 if named == "TITLE" else int(named[-1])
                out.append(f"<h{n}>{body}</h{n}>")
            elif style.get("indentStart"):
                out.append(f"<blockquote>{body}</blockquote>")
            else:
                align = ' class="center"' if style.get("alignment") == "CENTER" else ""
                out.append(f"<p{align}>{body or '&nbsp;'}</p>")
        return "".join(out)

    def tree(tabs, depth=0):
        return "".join(f'<a class="tab{" on" if t.id == tab.id else ""}" style="padding-left:{12 + depth * 14}px" href="?tab={t.id}">{html.escape(t.title)}</a>'
                       + tree(t.children, depth + 1) for t in tabs)

    return f"""<!doctype html><meta charset=utf-8><title>{html.escape(doc.title)} - Google Docs</title>
<style>body{{margin:0;font:14px Arial,sans-serif;background:#f9fbfd;color:#1f1f1f}}header{{display:flex;align-items:center;gap:10px;padding:10px 16px;background:#fff;border-bottom:1px solid #e3e3e3}}
header b{{font-size:18px;font-weight:400}}header .rev{{color:#5f6368;font-size:12px;margin-left:auto}}header button{{font:13px Arial;border:1px solid #c4c7c5;border-radius:16px;background:#fff;padding:6px 14px;cursor:pointer}}
main{{display:flex}}nav{{width:220px;padding:14px 0}}nav .tab{{display:block;padding:7px 12px;color:#1f1f1f;text-decoration:none;border-radius:0 16px 16px 0;margin-right:12px}}nav .on{{background:#c2e7ff}}
article{{background:#fff;width:640px;min-height:80vh;margin:16px auto;padding:56px 72px;box-shadow:0 1px 3px #0002}}h1{{font-size:26px;font-weight:400}}h2{{font-size:20px;font-weight:400}}
img{{max-width:100%;display:block}}table{{border-collapse:collapse}}td{{border:1px solid #c4c7c5;padding:4px 8px}}td p{{margin:0}}.li{{margin:2px 0}}.m{{display:inline-block;width:22px;margin-left:-22px}}code{{font-family:'Roboto Mono',Menlo,monospace}}blockquote{{margin-left:36px}}
.math{{font-family:'STIX Two Text','Times New Roman',serif}}.center{{text-align:center}}</style>
<header><svg width="20" height="27" viewBox="0 0 64 88"><path fill="#3086F6" d="M58 88H6c-3.3 0-6-2.7-6-6V6c0-3.3 2.7-6 6-6h36l22 22v60c0 3.3-2.7 6-6 6z"/><path fill="#0C67D6" d="M42 0l22 22H42V0z"/><path fill="#FDFFFF" d="M50 39H14v-5h36v5zm0 7H14v5h36v-5zM40 58H14v5h26v-5z"/></svg>
<b>{html.escape(doc.title)}</b><span class="rev">Mock Google Docs · revision {doc.revision}</span>
<form method=post action="/mock/collaborate/{doc.id}?tab={tab.id}" style="margin:0"><button>Edit as a collaborator</button></form></header>
<main><nav>{tree(doc.tabs)}</nav><article>{block(found["body"]["content"][1:])}</article></main>
<script>const rev={doc.revision};setInterval(async()=>{{const r=await fetch('/mock/revision/{doc.id}');if((await r.text())!=String(rev))location.reload()}},1000)</script>"""


def walk(tab):
    yield tab
    for child in tab.get("childTabs", []):
        yield from walk(child)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (time.strftime("%H:%M:%S"), fmt % args))

    def reply(self, status, body, kind="application/json"):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def error(self, status, message, reason="INVALID_ARGUMENT"):
        return self.reply(status, json.dumps({"error": {"code": status, "message": message, "status": reason}}))

    def authorized(self, write=False):
        if self.headers.get("Authorization") != f"Bearer {TOKEN}":
            self.error(401, "unauthenticated", "UNAUTHENTICATED")
            return False
        if write and not all(scope in GRANTED["scope"].split() for scope in WRITE_SCOPES):
            self.error(403, "insufficient scopes", "PERMISSION_DENIED")
            return False
        return True

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def do_GET(self):
        url = urlparse(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path == "/auth":
            if query.get("code_challenge_method") != "S256" or not query.get("code_challenge"):
                return self.reply(400, "PKCE required", "text/plain")
            GRANTED["pending"] = query.get("scope", "")
            target = query["redirect_uri"] + "?" + urlencode({"code": CODE, "state": query.get("state", "")})
            writes = all(scope in query.get("scope", "").split() for scope in WRITE_SCOPES)
            ask = "see, edit and create your Google Docs" if writes else "view your Google Docs"
            page = f"""<!doctype html><meta charset=utf-8><title>Sign in – Google Accounts</title>
<body style="font:15px -apple-system;max-width:420px;margin:12vh auto;text-align:center">
<h2 style="font-weight:500">Ernest wants to {ask}</h2>
<p style="color:#555">Mock Google sign-in for testing</p>
<a href="{html.escape(target)}" style="display:inline-block;margin-top:16px;padding:9px 22px;border-radius:6px;background:#1a73e8;color:#fff;text-decoration:none">Allow</a></body>"""
            return self.reply(200, page, "text/html; charset=utf-8")
        if url.path.startswith("/images/"):
            return self.reply(200, png(), "image/png")
        if url.path.startswith("/mock/image/"):
            data = COPIES.get(url.path.rsplit("/", 1)[1])
            return self.reply(200, data[0], data[1]) if data else self.reply(404, "", "text/plain")
        if url.path == "/uc":
            file = FILES.get(query.get("id", ""))
            return self.reply(200, file["data"], file["type"]) if file and file["shared"] else self.reply(404, "", "text/plain")
        if url.path == "/mock/log":
            return self.reply(200, json.dumps(LOG, indent=1))
        if url.path.startswith("/mock/revision/"):
            with LOCK:
                doc = get_doc(url.path.rsplit("/", 1)[1])
            return self.reply(200, str(doc.revision if doc else 0), "text/plain")
        if url.path.startswith("/document/d/"):
            with LOCK:
                doc = get_doc(url.path.split("/")[3])
                return self.reply(200, render(doc, query.get("tab")), "text/html; charset=utf-8") if doc else self.reply(404, "No such doc", "text/plain")
        if url.path.startswith("/v1/documents/"):
            if not self.authorized():
                return
            if query.get("includeTabsContent") != "true":
                return self.error(400, "includeTabsContent=true required")
            with LOCK:
                doc = get_doc(url.path.rsplit("/", 1)[1])
                return self.reply(200, json.dumps(doc.json())) if doc else self.error(404, "not found", "NOT_FOUND")
        self.reply(404, "Not found", "text/plain")

    def do_DELETE(self):
        url = urlparse(self.path)
        if url.path.startswith("/drive/v3/files/") and self.authorized(write=True):
            FILES.pop(url.path.rsplit("/", 1)[1], None)
            self.send_response(204)
            self.end_headers()

    def do_POST(self):
        url = urlparse(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path == "/token":
            form = {k: v[0] for k, v in parse_qs(self.body().decode()).items()}
            if "client_secret" in form or not form.get("client_id"):
                return self.reply(400, '{"error":"invalid_client"}')
            if form.get("grant_type") == "authorization_code":
                if form.get("code") != CODE or not form.get("code_verifier") or not form.get("redirect_uri", "").startswith("com.googleusercontent.apps."):
                    return self.reply(400, '{"error":"invalid_grant"}')
                GRANTED["scope"] = GRANTED.get("pending", "")
            return self.reply(200, json.dumps({"access_token": TOKEN, "expires_in": 3600, "refresh_token": "mock-refresh-token",
                                               "scope": GRANTED["scope"]}))
        if url.path.startswith("/mock/collaborate/"):
            with LOCK:
                doc = get_doc(url.path.rsplit("/", 1)[1])
                tab = doc.tab(query.get("tab"))
                tab.items[0:0] = [{"ch": ch, "s": {"italic": True}} for ch in "Alex added this line in Google Docs."] + [newline()]
                doc.revision += 1
                LOG.append({"time": time.time(), "doc": doc.id, "collaborator": True, "revision": doc.revision})
            self.send_response(303)
            self.send_header("Location", f"/document/d/{doc.id}/edit?tab={tab.id}")
            self.end_headers()
            return
        if url.path == "/upload/drive/v3/files":
            if not self.authorized(write=True):
                return
            boundary = self.headers.get("Content-Type", "").split("boundary=")[-1].encode()
            parts = [p for p in self.body().split(b"--" + boundary) if p.strip() not in (b"", b"--")]
            if query.get("uploadType") != "multipart" or len(parts) != 2:
                return self.error(400, "expected a multipart upload")
            head, data = parts[1].split(b"\r\n\r\n", 1)
            kind = [line.split(b":", 1)[1].strip().decode() for line in head.split(b"\r\n") if line.lower().startswith(b"content-type")][0]
            file_id = f"file{next(IDS)}"
            FILES[file_id] = {"data": data[:-2] if data.endswith(b"\r\n") else data, "type": kind, "shared": False}
            return self.reply(200, json.dumps({"id": file_id}))
        if url.path.startswith("/drive/v3/files/") and url.path.endswith("/permissions"):
            if not self.authorized(write=True):
                return
            file = FILES.get(url.path.split("/")[4])
            if not file:
                return self.error(404, "file not found", "NOT_FOUND")
            file["shared"] = json.loads(self.body()).get("type") == "anyone"
            return self.reply(200, '{"id":"anyoneWithLink"}')
        if url.path == "/v1/documents":
            if not self.authorized(write=True):
                return
            title = json.loads(self.body() or b"{}").get("title", "Untitled document")
            with LOCK:
                doc = Doc(f"1Mock{next(IDS):04d}DocErnestUpload{int(time.time())}", title)
                DOCS[doc.id] = doc
                LOG.append({"time": time.time(), "doc": doc.id, "create": title})
                return self.reply(200, json.dumps(doc.json()))
        if url.path.startswith("/v1/documents/") and url.path.endswith(":batchUpdate"):
            if not self.authorized(write=True):
                return
            payload = json.loads(self.body())
            with LOCK:
                doc = get_doc(url.path.split("/")[3].split(":")[0])
                if not doc:
                    return self.error(404, "not found", "NOT_FOUND")
                required = payload.get("writeControl", {}).get("requiredRevisionId")
                if required and required != f"rev-{doc.revision}":
                    LOG.append({"time": time.time(), "doc": doc.id, "rejected": "stale revision", "required": required})
                    return self.error(400, "The required revision ID does not match the latest revision.", "FAILED_PRECONDITION")
                draft = copy.deepcopy(doc)
                try:
                    replies = [draft.apply(r) for r in payload["requests"]]
                except (Bad, KeyError, ValueError) as error:
                    LOG.append({"time": time.time(), "doc": doc.id, "rejected": str(error)})
                    return self.error(400, f"Invalid requests: {error}")
                draft.revision += 1
                DOCS[doc.id] = draft
                LOG.append({"time": time.time(), "doc": doc.id, "requests": len(payload["requests"]), "revision": draft.revision,
                            "kinds": sorted({next(iter(r)) for r in payload["requests"]})})
                return self.reply(200, json.dumps({"documentId": doc.id, "replies": replies,
                                                   "writeControl": {"requiredRevisionId": f"rev-{draft.revision}"}}))
        self.error(404, "not found", "NOT_FOUND")


if __name__ == "__main__":
    print(f"Mock Google Docs on http://127.0.0.1:{PORT}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
