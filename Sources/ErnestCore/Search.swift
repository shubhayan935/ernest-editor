import CSQLite
import Foundation
import NaturalLanguage

public struct SearchHit: Codable {
    public var page: String
    public var kind: String
    public var title: String
    public var passage: String
    public var edited: Date
    public var created: Date
    public var state: String?
    public var author: String?
}

public final class SearchIndex {
    private let db: OpaquePointer
    private let embedding = NLEmbedding.sentenceEmbedding(for: .english)
    private var vectors: [String: [Double]] = [:]

    public init(at url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw CocoaError(.fileWriteUnknown)
        }
        db = handle
        guard sqlite3_exec(db, "CREATE VIRTUAL TABLE IF NOT EXISTS documents USING fts5(page UNINDEXED, payload UNINDEXED, text, tokenize='unicode61')", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    public func rebuild(_ library: Library) -> [String: Date] {
        let pages = library.pages()
        sqlite3_exec(db, "BEGIN; DELETE FROM documents", nil, nil, nil)
        for page in pages { update(page, library: library) }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        if query("PRAGMA user_version").first == "0",
           sqlite3_exec(db, "VACUUM", nil, nil, nil) == SQLITE_OK {
            sqlite3_exec(db, "PRAGMA user_version = 1", nil, nil, nil)
        }
        return Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0.edited) })
    }

    public func updateChangedPages(_ pages: [Page], library: Library, indexedAt: inout [String: Date]) {
        let indexedPages = Set(query("SELECT DISTINCT page FROM documents"))
        for page in pages where indexedAt[page.id] != page.edited || !indexedPages.contains(page.id) {
            update(page, library: library)
            indexedAt[page.id] = page.edited
        }
    }

    public func update(_ page: Page, library: Library) {
        query("DELETE FROM documents WHERE page=?", [page.id])
        guard let doc = try? library.indexDocument(page.id), let markdown = doc["markdown"] as? String else { return }
        func add(_ kind: String, _ title: String, _ passage: String, state: String? = nil, author: String? = nil) {
            guard kind == "page" || !passage.isEmpty else { return }
            let hit = SearchHit(page: page.id, kind: kind, title: title, passage: passage, edited: page.edited, created: page.created, state: state, author: author)
            if let data = try? JSONEncoder().encode(hit), let payload = String(data: data, encoding: .utf8) {
                query("INSERT INTO documents VALUES (?, ?, ?)", [page.id, payload, title + " " + passage])
            }
        }
        add("page", page.title, "")
        for line in markdown.split(separator: "\n") {
            let source = String(line)
            let text = searchableText(source.contains("<!-- ernest:") ? source.replacing(DocBlocks.alignmentMetadata, with: "") : source)
            if let marker = text.range(of: #"^[-+*] \[[ xX]\] "#, options: .regularExpression) {
                add("todo", page.title, String(text[marker.upperBound...]), state: text.contains("[ ]") ? "open" : "done")
            } else if text.hasPrefix("#") {
                let heading = text.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                let passage = if heading.contains(/<br\s*\/?>/.ignoresCase()) {
                    DocBlocks.pieces(heading, link: { _ in nil }).compactMap(\.span?.text).joined()
                        .replacingOccurrences(of: "\u{0b}", with: " ").trimmingCharacters(in: .whitespaces)
                } else {
                    heading
                }
                add("heading", page.title, passage)
            } else if !text.hasPrefix("<!--"), let passage = cleanPassage(text) {
                add("passage", page.title, passage)
            }
        }
        for comment in doc["comments"] as? [[String: Any]] ?? [] {
            let messages = [comment["text"] as? String ?? ""] + (comment["replies"] as? [String] ?? [])
            add("comment", page.title, searchableText(messages.joined(separator: " ")), author: comment["author"] as? String ?? "me")
        }
        for canvas in (doc["canvases"] as? [String: Any] ?? [:]).values {
            for node in (canvas as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] {
                if let label = (node["data"] as? [String: Any])?["label"] as? String { add("canvas", page.title, searchableText(label)) }
            }
        }
    }

    private static let imageTargets = try! NSRegularExpression(
        pattern: #"!\[((?:\\.|[^\]\\])*)\]\(\s*(?:<[^>\n]*>|(?:\\.|\([^()\n]*\)|[^()\s])*)(?:\s+(?:"[^"]*"|'[^']*'|\([^()]*\)))?\s*\)"#)
    private static let dataURLs = try! NSRegularExpression(pattern: #"(?i)(?<![\w])data:[^\s<>"'`\])]+"#)

    private func searchableText(_ text: String) -> String {
        var result = text
        if result.range(of: "data:", options: .caseInsensitive) != nil {
            result = Self.dataURLs.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
        }
        if result.contains("![") {
            result = Self.imageTargets.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "$1")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private let entityPattern = /&(#(?:[0-9]+|[xX][0-9a-fA-F]+)|[A-Za-z][A-Za-z0-9]+);/

    private func cleanPassage(_ text: String) -> String? {
        let named = ["nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ", "amp": "&",
                     "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "copy": "©",
                     "mdash": "—", "ndash": "–", "hellip": "…"]
        var decoded = text
        for match in text.matches(of: entityPattern).reversed() {
            let name = String(match.1)
            if let replacement = named[name] {
                decoded.replaceSubrange(match.range, with: replacement)
            } else if name.hasPrefix("#") {
                let number = name.dropFirst()
                let hex = number.lowercased().hasPrefix("x")
                if let value = UInt32(hex ? number.dropFirst() : number, radix: hex ? 16 : 10),
                   let scalar = Unicode.Scalar(value) {
                    decoded.replaceSubrange(match.range, with: String(scalar))
                }
            }
        }
        let passage = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        let emptyBlocks: Set<String> = ["", "---", "***", "___", ">", "-", "*", "+"]
        return emptyBlocks.contains(passage) ? nil : passage
    }

    @discardableResult
    private func query(_ sql: String, _ arguments: [String] = []) -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in arguments.enumerated() {
            sqlite3_bind_text(statement, Int32(offset + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) { rows.append(String(cString: text)) }
        }
        return rows
    }

    private func vector(_ text: String) -> [Double]? {
        if let cached = vectors[text] { return cached }
        guard let vector = embedding?.vector(for: String(text.prefix(800))) else { return nil }
        let length = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard length > 0 else { return nil }
        let normalized = vector.map { $0 / length }
        if vectors.count >= 4096 { vectors.removeAll(keepingCapacity: true) }
        vectors[text] = normalized
        return normalized
    }

    private func similarity(_ a: [Double]?, _ b: [Double]?) -> Double {
        guard let a, let b else { return 0 }
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    public func rank(_ query: String, options: [[String]]) -> [Int] {
        guard !query.isEmpty else { return Array(options.indices) }
        let needle = vector(query)
        let scores: [(index: Int, score: Double)] = options.enumerated().map { index, descriptions in
            let similarities = descriptions.map { similarity(needle, vector($0)) }
            return (index, similarities.max() ?? 0)
        }
        return scores.sorted {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }.map(\.index)
    }

    public func search(_ text: String, hint: Hint?) -> [SearchHit] {
        let words = text.split { !$0.isLetter && !$0.isNumber }
        let lexical = Set(words.isEmpty ? [] : query(
            "SELECT payload FROM documents WHERE documents MATCH ?",
            [words.map { "\"\($0)\"*" }.joined(separator: " OR ")]
        ))
        let needle = vector(text)
        let kinds = ["page", "comment", "todo", "canvas", "heading", "code"]
        let kindDescriptions = [
            ["pages", "documents"], ["comments", "discussion", "feedback"], ["checklist", "tasks", "to do"],
            ["canvas", "diagrams", "whiteboard"], ["headings", "sections", "titles"], ["code", "snippets"]
        ]
        let semanticKind = hint.flatMap { h in
            h.filter == nil && !h.remainder.isEmpty ? rank(h.remainder, options: kindDescriptions).first.map { kinds[$0] } : nil
        }
        return query("SELECT payload FROM documents").compactMap { payload -> (SearchHit, Double)? in
            guard let row = try? JSONDecoder().decode(SearchHit.self, from: Data(payload.utf8)) else { return nil }
            if text.isEmpty && hint == nil && row.kind != "page" { return nil }
            let match = text.isEmpty ? 0 : similarity(needle, vector(row.title + " " + row.passage))
            let found = lexical.contains(payload)
            guard text.isEmpty || found || match > 0.4 else { return nil }
            var score = match + (found ? 1.2 : 0)
            if let hint {
                let filter = hint.filter
                let kind = filter?.kinds.contains(row.kind) == true || semanticKind == row.kind
                let date = hint.range.map {
                    let moment = $0.field == "created" ? row.created : row.edited
                    return moment >= $0.start && moment < $0.end
                } ?? true
                let state = filter.map { $0.todo_state == "any" || $0.todo_state == row.state } ?? true
                let author = filter.map { $0.author == "none" || $0.author == row.author } ?? true
                let inside = row.page.deletingLastPathComponent.lowercased() == hint.remainder
                let specifiesKind = !(filter?.kinds.isEmpty ?? true) || semanticKind != nil
                if date && state && author && (!specifiesKind || kind || inside) { score += 3 }
                if inside { score += 1 }
            }
            return (row, score)
        }.sorted { $0.1 == $1.1 ? $0.0.edited > $1.0.edited : $0.1 > $1.1 }.prefix(40).map(\.0)
    }
}

private extension String {
    var deletingLastPathComponent: String { (self as NSString).deletingLastPathComponent.components(separatedBy: "/").last ?? "" }
}
