import Foundation

public struct GoogleDocTab: Equatable, Sendable {
    public let id: String
    public let title: String
    public let markdown: String
    public let images: [String: URL]
    public let children: [GoogleDocTab]
    /// `DocBlocks.signature` of the tab, recorded so a later sync can tell whether it changed in Google Docs.
    public var signature: String = ""
}

public struct GoogleDoc: Equatable, Sendable {
    public let id: String
    public let title: String
    public let tabs: [GoogleDocTab]
    public var revision: String = ""

    public var linkedDocumentIDs: [String] {
        var seen: Set<String> = [id], result: [String] = []
        func visit(_ tab: GoogleDocTab) {
            for target in GoogleDocs.linkTargets(in: tab.markdown) {
                if let linked = GoogleDocs.documentID(in: target), seen.insert(linked).inserted { result.append(linked) }
            }
            tab.children.forEach(visit)
        }
        tabs.forEach(visit)
        return result
    }
}

public enum GoogleDocs {
    public static let imageScheme = "ernest-gdoc-image://"
    public static let tabScheme = "ernest-gdoc-tab://"

    public static func documentID(in text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.lowercased() == "docs.google.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let marker = parts.firstIndex(of: "d"), parts.indices.contains(marker + 1), parts.prefix(marker).contains("document") else { return nil }
        let id = parts[marker + 1]
        return id.count >= 20 && id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) ? id : nil
    }

    public static func tabID(in text: String) -> String? {
        URLComponents(string: text)?.queryItems?.first(where: { $0.name == "tab" })?.value
    }

    public static func parse(_ json: [String: Any]) -> GoogleDoc {
        let id = json["documentId"] as? String ?? ""
        let tabs: [GoogleDocTab]
        if let list = json["tabs"] as? [[String: Any]], !list.isEmpty {
            tabs = list.map { parseTab($0, document: id) }
        } else {
            tabs = [convert(json, tabID: "", title: json["title"] as? String ?? "Untitled", document: id, children: [])]
        }
        var doc = GoogleDoc(id: id, title: json["title"] as? String ?? "Untitled", tabs: tabs)
        doc.revision = json["revisionId"] as? String ?? ""
        return doc
    }

    static func parseTab(_ tab: [String: Any], document: String) -> GoogleDocTab {
        let properties = tab["tabProperties"] as? [String: Any] ?? [:]
        let children = (tab["childTabs"] as? [[String: Any]] ?? []).map { parseTab($0, document: document) }
        return convert(tab["documentTab"] as? [String: Any] ?? [:], tabID: properties["tabId"] as? String ?? "",
                       title: properties["title"] as? String ?? "Untitled", document: document, children: children)
    }

    static func convert(_ tab: [String: Any], tabID: String, title: String, document: String, children: [GoogleDocTab]) -> GoogleDocTab {
        var converter = Converter(document: document, lists: tab["lists"] as? [String: Any] ?? [:],
                                  objects: tab["inlineObjects"] as? [String: Any] ?? [:])
        let content = (tab["body"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        let markdown = converter.blocks(content)
        var result = GoogleDocTab(id: tabID, title: title, markdown: markdown, images: converter.images, children: children)
        result.signature = DocBlocks.signature(DocBlocks.blocks(tab))
        return result
    }

    public static func linkTargets(in markdown: String) -> [String] {
        var targets: [String] = []
        _ = mapOutsideCodeFences(markdown) { line in
            targets += line.matches(of: /\]\(([^)\s]+)\)/).map { String($0.1) }
            return line
        }
        return targets
    }

    public static func resolve(_ markdown: String, link: (String) -> String?) -> String {
        mapOutsideCodeFences(markdown) { line in
            line.replacing(/\]\(([^)\s]+)\)/) { match in
                "](" + (link(String(match.1)) ?? String(match.1)) + ")"
            }
        }
    }

    private static func mapOutsideCodeFences(_ markdown: String, _ transform: (String) -> String) -> String {
        var fence: String?
        return markdown.components(separatedBy: "\n").map { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if DocBlocks.closesFence(text, open) { fence = nil }
                return line
            }
            fence = DocBlocks.fence(text)
            return fence == nil ? transform(line) : line
        }.joined(separator: "\n")
    }

    static let monospaceFonts: Set<String> = ["courier new", "consolas", "roboto mono", "source code pro", "inconsolata", "menlo", "monaco", "courier", "ubuntu mono", "fira code", "jetbrains mono"]
    static let orderedGlyphs: Set<String> = ["DECIMAL", "ZERO_DECIMAL", "UPPER_ALPHA", "ALPHA", "UPPER_ROMAN", "ROMAN"]

    static func isMonospace(_ style: [String: Any]) -> Bool {
        let family = (style["weightedFontFamily"] as? [String: Any])?["fontFamily"] as? String ?? ""
        return monospaceFonts.contains(family.lowercased())
    }

    fileprivate static func backtickFence(for text: String, minimum: Int) -> String {
        var length = minimum, run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            length = max(length, run + 1)
        }
        return String(repeating: "`", count: length)
    }

    struct CodeGroup {
        let lastIndex: Int
        let text: String

        var markdown: String {
            let fence = GoogleDocs.backtickFence(for: text, minimum: 3)
            return fence + "\n" + text.replacingOccurrences(of: "\u{0b}", with: "\n") + "\n" + fence
        }
    }

    static func codeGroups(_ content: [[String: Any]]) -> [Int: CodeGroup] {
        var groups: [Int: CodeGroup] = [:]
        var lines: [String] = []
        func flush(at end: Int) {
            if lines.count > 1 || lines.first?.contains("\u{0b}") == true {
                groups[end - lines.count] = CodeGroup(lastIndex: end - 1, text: lines.joined(separator: "\u{0b}"))
            }
            lines.removeAll(keepingCapacity: true)
        }
        for (index, element) in content.enumerated() {
            if let paragraph = element["paragraph"] as? [String: Any], let text = monospaceText(paragraph) {
                lines.append(text)
            } else {
                flush(at: index)
            }
        }
        flush(at: content.count)
        return groups
    }

    private static func monospaceText(_ paragraph: [String: Any]) -> String? {
        let paragraphStyle = paragraph["paragraphStyle"] as? [String: Any] ?? [:]
        guard paragraph["bullet"] == nil, headingLevel(paragraphStyle) == 0,
              let elements = paragraph["elements"] as? [[String: Any]] else { return nil }
        var text = "", hasMonospace = false
        for element in elements {
            guard let run = element["textRun"] as? [String: Any], let content = run["content"] as? String else { return nil }
            let style = run["textStyle"] as? [String: Any] ?? [:]
            let line = content.replacingOccurrences(of: "\n", with: "")
            if !line.isEmpty, style["link"] != nil { return nil }
            if isMonospace(style) {
                hasMonospace = hasMonospace || !content.isEmpty
            } else if !line.isEmpty {
                return nil
            }
            text += line
        }
        return hasMonospace ? text : nil
    }

    static func headingLevel(_ style: [String: Any]) -> Int {
        switch style["namedStyleType"] as? String ?? "" {
        case "TITLE", "HEADING_1": 1
        case "HEADING_2": 2
        case "HEADING_3": 3
        case "HEADING_4": 4
        case "HEADING_5": 5
        case "HEADING_6": 6
        default: 0
        }
    }

    static func isOrdered(_ lists: [String: Any], _ id: String, _ level: Int) -> Bool {
        let levels = ((lists[id] as? [String: Any])?["listProperties"] as? [String: Any])?["nestingLevels"] as? [[String: Any]] ?? []
        guard levels.indices.contains(level) else { return false }
        return orderedGlyphs.contains(levels[level]["glyphType"] as? String ?? "")
    }

    /// Finds a tab's JSON (with `tabProperties` and `documentTab`) anywhere in a document's tab tree.
    public static func tabJSON(_ document: [String: Any], id: String) -> [String: Any]? {
        guard let tabs = document["tabs"] as? [[String: Any]] else { return id.isEmpty ? ["documentTab": document] : nil }
        if id.isEmpty { return tabs.first }
        func find(_ list: [[String: Any]]) -> [String: Any]? {
            for tab in list {
                if (tab["tabProperties"] as? [String: Any])?["tabId"] as? String == id { return tab }
                if let found = find(tab["childTabs"] as? [[String: Any]] ?? []) { return found }
            }
            return nil
        }
        return find(tabs)
    }

    public static func tabTitleRequest(tab: String, title: String) -> [String: Any] {
        ["updateDocumentTabProperties": ["tabProperties": ["tabId": tab, "title": title], "fields": "title"]]
    }

    static func escape(_ text: String) -> String {
        var result = ""
        for character in text {
            if character == "&" { result += "&amp;"; continue }
            if character == "\u{a0}" { result += "&#160;"; continue }
            if "\\`*_[]<>~|$".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }
}

private struct Converter {
    let document: String
    let lists: [String: Any]
    let objects: [String: Any]
    var images: [String: URL] = [:]


    init(document: String, lists: [String: Any], objects: [String: Any]) {
        self.document = document
        self.lists = lists
        self.objects = objects
    }

    mutating func blocks(_ content: [[String: Any]]) -> String {
        var output: [String] = []
        var listLines: [String] = []
        var widths: [Int] = []
        var currentList: String?
        var numbers: [String: [Int: Int]] = [:]
        func flushList() {
            if !listLines.isEmpty { output.append(listLines.joined(separator: "\n")) }
            listLines = []
            widths = []
            currentList = nil
        }
        let codeGroups = GoogleDocs.codeGroups(content)
        var codeEnd = -1
        for (index, element) in content.enumerated() where index > codeEnd {
            if let group = codeGroups[index] {
                flushList()
                output.append(group.markdown)
                codeEnd = group.lastIndex
                continue
            }
            if let paragraph = element["paragraph"] as? [String: Any] {
                if let equation = DocBlocks.displayMath(in: paragraph) {
                    flushList()
                    output.append("$$\n" + equation.replacingOccurrences(of: "\u{0b}", with: "\n") + "\n$$")
                    continue
                }
                let style = paragraph["paragraphStyle"] as? [String: Any] ?? [:]
                let elements = paragraph["elements"] as? [[String: Any]] ?? []
                if elements.contains(where: { $0["horizontalRule"] != nil }) {
                    flushList()
                    let text = inline(elements)
                    if !text.isEmpty { output.append(text) }
                    output.append("---")
                    continue
                }
                if paragraph["bullet"] == nil, elements.contains(where: { $0["inlineObjectElement"] != nil }) {
                    flushList()
                    var group: [[String: Any]] = []
                    for element in elements + [["inlineObjectElement": [:]]] {
                        guard element["inlineObjectElement"] != nil else { group.append(element); continue }
                        let text = inline(group), image = inline([element])
                        if !text.isEmpty { output.append(styled(text, style)) }
                        if !image.isEmpty { output.append(image) }
                        group = []
                    }
                    continue
                }
                let text = inline(elements)
                if let bullet = paragraph["bullet"] as? [String: Any] {
                    let listID = bullet["listId"] as? String ?? ""
                    let level = bullet["nestingLevel"] as? Int ?? 0
                    if level == 0, currentList != nil, currentList != listID { flushList() }
                    if currentList == nil { currentList = listID }
                    let isOrdered = orderedList(listID, level)
                    var count = numbers[listID, default: [:]]
                    count[level, default: 0] += 1
                    for deeper in count.keys where deeper > level { count[deeper] = 0 }
                    numbers[listID] = count
                    let marker = isOrdered ? "\(count[level]!). " : "- "
                    if widths.count > level { widths.removeLast(widths.count - level) }
                    while widths.count < level { widths.append(2) }
                    let indent = String(repeating: " ", count: widths.reduce(0, +))
                    widths.append(marker.count)
                    listLines.append(indent + marker + text)
                    continue
                }
                flushList()
                guard !text.isEmpty else { continue }
                output.append(styled(text, style))
            } else if let table = element["table"] as? [String: Any] {
                flushList()
                let rows = (table["tableRows"] as? [[String: Any]] ?? []).map { row in
                    (row["tableCells"] as? [[String: Any]] ?? []).map { cell in
                        cellText(cell["content"] as? [[String: Any]] ?? [])
                    }
                }
                guard let header = rows.first, !header.isEmpty else { continue }
                let width = rows.map(\.count).max() ?? header.count
                func line(_ cells: [String]) -> String {
                    "| " + (cells + Array(repeating: "", count: width - cells.count)).joined(separator: " | ") + " |"
                }
                output.append(([line(header), line(Array(repeating: "---", count: width))] + rows.dropFirst().map(line)).joined(separator: "\n"))
            }
        }
        flushList()
        return output.joined(separator: "\n\n") + (output.isEmpty ? "" : "\n")
    }

    private func orderedList(_ id: String, _ level: Int) -> Bool { GoogleDocs.isOrdered(lists, id, level) }

    private func styled(_ text: String, _ style: [String: Any]) -> String {
        let heading = GoogleDocs.headingLevel(style)
        return heading == 0 ? blockSafe(text) : String(repeating: "#", count: heading) + " " + text
    }

    private func blockSafe(_ text: String) -> String {
        if let first = text.first, "#>-+".contains(first) { return "\\" + text }
        if let match = text.firstMatch(of: #/^(\d+)\. /#) { return match.1 + "\\. " + text.dropFirst(match.0.count) }
        return text
    }

    private mutating func cellText(_ content: [[String: Any]]) -> String {
        content.compactMap { element -> String? in
            guard let paragraph = element["paragraph"] as? [String: Any] else { return nil }
            let text = inline(paragraph["elements"] as? [[String: Any]] ?? [], inTable: true)
            return text.isEmpty ? nil : text
        }.joined(separator: " ").replacingOccurrences(of: "\\\n", with: " ")
    }

    private struct Run {
        var text: String
        var bold = false, italic = false, strike = false, code = false, math = false
        var alternateMathWeight = false
        var link: String?

        func sharesMarks(with other: Run) -> Bool {
            bold == other.bold && italic == other.italic && strike == other.strike && link == other.link
        }
    }

    private mutating func inline(_ elements: [[String: Any]], inTable: Bool = false) -> String {
        var runs: [Run] = []
        for element in elements {
            if let textRun = element["textRun"] as? [String: Any] {
                let style = textRun["textStyle"] as? [String: Any] ?? [:]
                var run = Run(text: (textRun["content"] as? String ?? "").replacingOccurrences(of: "\n", with: ""))
                run.bold = style["bold"] as? Bool ?? false
                run.italic = style["italic"] as? Bool ?? false
                run.strike = style["strikethrough"] as? Bool ?? false
                run.code = GoogleDocs.isMonospace(style)
                run.math = DocBlocks.isMath(style)
                run.alternateMathWeight = run.math && DocBlocks.hasAlternateMathWeight(style)
                run.link = link(style["link"] as? [String: Any])
                runs.append(run)
            } else if let rich = element["richLink"] as? [String: Any],
                      let properties = rich["richLinkProperties"] as? [String: Any], let uri = properties["uri"] as? String {
                var run = Run(text: properties["title"] as? String ?? uri)
                run.link = uri
                runs.append(run)
            } else if let object = element["inlineObjectElement"] as? [String: Any], let id = object["inlineObjectId"] as? String,
                      let embedded = ((objects[id] as? [String: Any])?["inlineObjectProperties"] as? [String: Any])?["embeddedObject"] as? [String: Any],
                      let source = (embedded["imageProperties"] as? [String: Any])?["contentUri"] as? String, let url = URL(string: source) {
                images[id] = url
                let alt = GoogleDocs.escape(embedded["title"] as? String ?? embedded["description"] as? String ?? "")
                runs.append(Run(text: "\u{0}![\(alt)](\(GoogleDocs.imageScheme)\(id))"))
            }
        }
        var merged: [Run] = []
        for run in runs {
            if var last = merged.last, !run.text.hasPrefix("\u{0}"), !last.text.hasPrefix("\u{0}"),
               last.sharesMarks(with: run), last.code == run.code, last.math == run.math, last.alternateMathWeight == run.alternateMathWeight {
                last.text += run.text
                merged[merged.count - 1] = last
            } else {
                merged.append(run)
            }
        }
        var groups: [(run: Run, followingMath: [String])] = []
        for run in merged {
            if let first = groups.last?.run, first.math, run.math, first.sharesMarks(with: run),
               first.text.last?.isWhitespace == false, run.text.first?.isWhitespace == false, run.text.last?.isWhitespace == false {
                groups[groups.count - 1].followingMath.append(run.text)
            } else {
                groups.append((run, []))
            }
        }
        return groups.map { render($0.run, inTable: inTable, followingMath: $0.followingMath) }.joined()
            .replacingOccurrences(of: "\u{0b}", with: "\\\n")
            .trimmingCharacters(in: .whitespaces)
    }

    private func render(_ run: Run, inTable: Bool, followingMath: [String] = []) -> String {
        if run.text.hasPrefix("\u{0}") { return String(run.text.dropFirst()) }
        let core = run.text.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !core.isEmpty else { return run.text }
        let leading = String(run.text.prefix { $0 == " " || $0 == "\t" })
        let trailing = String(run.text.reversed().prefix { $0 == " " || $0 == "\t" })
        var text: String
        if run.code {
            let fence = GoogleDocs.backtickFence(for: core, minimum: 1)
            if fence.count >= 3, run.text.contains("\u{0b}") {
                return run.text.components(separatedBy: "\u{0b}").map { line in
                    var part = run
                    part.text = line
                    return render(part, inTable: inTable)
                }.joined(separator: "\u{0b}")
            }
            let padding = core.first == "`" || core.last == "`" ? " " : ""
            text = fence + padding + core + padding + fence
        } else if run.math {
            text = ([core] + followingMath).map { "$" + DocBlocks.encodeInlineMath($0, inTable: inTable) + "$" }.joined()
        } else {
            text = GoogleDocs.escape(core)
        }
        if run.strike { text = "~~" + text + "~~" }
        if run.italic { text = "*" + text + "*" }
        if run.bold { text = "**" + text + "**" }
        if let link = run.link { text = "[" + text + "](" + link + ")" }
        return leading + text + trailing
    }

    private func link(_ value: [String: Any]?) -> String? {
        guard let value else { return nil }
        if let url = value["url"] as? String {
            return url.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29")
        }
        if let tab = value["tabId"] as? String { return GoogleDocs.tabScheme + document + "/" + tab }
        if value["headingId"] != nil || value["bookmarkId"] != nil { return "https://docs.google.com/document/d/\(document)/edit" }
        return nil
    }
}
