import CryptoKit
import Foundation

/// A run of text with the inline formatting Ernest and Google Docs share.
public struct DocSpan: Equatable, Sendable {
    public var text: String
    public var bold = false, italic = false, strike = false, code = false, math = false
    public var link: String?
    var alternateMathWeight = false

    public init(_ text: String, bold: Bool = false, italic: Bool = false, strike: Bool = false, code: Bool = false, math: Bool = false, link: String? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.strike = strike
        self.code = code
        self.math = math
        self.link = link
    }

    func sameStyle(_ other: DocSpan) -> Bool {
        bold == other.bold && italic == other.italic && strike == other.strike && code == other.code
            && math == other.math && alternateMathWeight == other.alternateMathWeight && link == other.link
    }
}

/// One paragraph-level block, the unit Ernest compares and rewrites when it syncs a page to Google Docs.
public enum DocBlock: Equatable, Sendable {
    case paragraph(heading: Int, quote: Bool, spans: [DocSpan])
    case item(level: Int, ordered: Bool, task: Bool, spans: [DocSpan])
    case table([[[DocSpan]]])
    case image(String)
    case rule
    case math(String)

    /// Compares only what survives a round trip through Google Docs.
    public var signature: String {
        switch self {
        case let .paragraph(heading, quote, spans): "p\(heading)\(quote ? "q" : "")|" + DocBlocks.key(spans)
        case let .item(level, ordered, task, spans): "i\(level)\(level == 0 && ordered && !task ? "o" : "")|" + DocBlocks.key(spans)
        case let .table(rows): "t|" + rows.map { $0.map(DocBlocks.key).joined(separator: "\u{1f}") }.joined(separator: "\u{1e}")
        case .image: "img"
        case .rule: "hr"
        case let .math(text): "math|" + text
        }
    }
}

/// A body element of a Google Docs tab with its index range; `block` is nil for empty paragraphs.
public struct DocElement: Sendable {
    public let block: DocBlock?
    public let start: Int
    public let end: Int
    public let isTable: Bool
}

public enum DocBlocks {
    public static let ruleText = "⸻"

    public static func signature(_ blocks: [DocBlock]) -> String {
        SHA256.hash(data: Data(blocks.map(\.signature).joined(separator: "\n").utf8)).description
    }

    /// Links compare by target: any Google Docs URL becomes `gdoc:<id>`, a tab in the same doc `tab:<id>`.
    public static func normalizeLink(_ url: String) -> String? {
        if let id = GoogleDocs.documentID(in: url) { return "gdoc:" + id }
        return url
    }

    static func key(_ spans: [DocSpan]) -> String {
        spans.map { span in
            let math = span.math ? (span.alternateMathWeight ? "m2" : "m") : ""
            return (span.bold ? "b" : "") + (span.italic ? "i" : "") + (span.strike ? "s" : "") + (span.code ? "c" : "") + math
                + "\u{1c}" + span.text + "\u{1c}" + (span.link ?? "")
        }.joined(separator: "\u{1d}")
    }

    static func normalize(_ spans: [DocSpan]) -> [DocSpan] {
        var merged: [DocSpan] = []
        for var span in spans where !span.text.isEmpty {
            if span.text.allSatisfy({ $0 == " " || $0 == "\t" }) { span = DocSpan(span.text) }
            if let last = merged.last, last.sameStyle(span) { merged[merged.count - 1].text += span.text }
            else { merged.append(span) }
        }
        if !merged.isEmpty {
            merged[0].text = String(merged[0].text.drop { $0 == " " || $0 == "\t" })
            if merged[0].text.isEmpty { merged.removeFirst() }
        }
        if !merged.isEmpty {
            let last = merged.count - 1
            merged[last].text = String(merged[last].text.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
            if merged[last].text.isEmpty { merged.removeLast() }
        }
        return merged
    }

    // MARK: Markdown

    static var alignmentMetadata: Regex<Substring> {
        #/<!-- ernest:(?:align (?:left|center|right|justify)|image (?:left|center|right|justify) (?:auto|[1-9][0-9]*)) -->/#
    }

    public static func parse(_ markdown: String, link: (String) -> String? = normalizeLink) -> [DocBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return parse(lines[...], link: link)
    }

    private static func parse(_ lines: ArraySlice<String>, link: (String) -> String?) -> [DocBlock] {
        var blocks: [DocBlock] = []
        var i = lines.startIndex
        func trimmed(_ index: Int) -> String { lines[index].trimmingCharacters(in: .whitespaces) }
        while i < lines.endIndex {
            let line = lines[i], text = trimmed(i)
            if text.isEmpty { i += 1; continue }
            if text.hasPrefix("<!--") && text.hasSuffix("-->") { i += 1; continue }
            if let equation = displayMath(lines, at: i) {
                if !equation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(.math(equation.text))
                }
                i = equation.end
                continue
            }
            if let fence = fence(text) {
                var body: [String] = []
                i += 1
                while i < lines.endIndex, !closesFence(trimmed(i), fence) { body.append(lines[i]); i += 1 }
                i += 1
                let code = body.joined(separator: "\u{0b}")
                if !code.trimmingCharacters(in: .whitespaces).isEmpty {
                    blocks.append(.paragraph(heading: 0, quote: false, spans: [DocSpan(code, code: true)]))
                }
                continue
            }
            if let match = line.wholeMatch(of: #/ {0,3}(#{1,6})[ \t]+(.*)/#) {
                let spans = normalize(pieces(String(match.2), link: link).compactMap(\.span))
                if !spans.isEmpty { blocks.append(.paragraph(heading: match.1.count, quote: false, spans: spans)) }
                i += 1
                continue
            }
            if isRule(text) { blocks.append(.rule); i += 1; continue }
            if text.hasPrefix(">") {
                var inner: [String] = []
                while i < lines.endIndex, trimmed(i).hasPrefix(">") {
                    inner.append(String(trimmed(i).dropFirst().drop { $0 == " " }))
                    i += 1
                }
                if let first = inner.first, first.wholeMatch(of: #/\[![A-Za-z]+\]/#) != nil { inner.removeFirst() }
                for block in parse(inner[...], link: link) {
                    if case let .paragraph(heading, _, spans) = block { blocks.append(.paragraph(heading: heading, quote: true, spans: spans)) }
                    else { blocks.append(block) }
                }
                continue
            }
            if text.contains("|"), i + 1 < lines.endIndex, isTableSeparator(trimmed(i + 1)) {
                var rows = [cells(text, link: link)]
                i += 2
                while i < lines.endIndex, !trimmed(i).isEmpty, trimmed(i).contains("|") { rows.append(cells(trimmed(i), link: link)); i += 1 }
                blocks.append(.table(rows))
                continue
            }
            if listItem(line) != nil {
                var stack: [Int] = []
                var items: [(level: Int, ordered: Bool, task: Bool, text: String)] = []
                while i < lines.endIndex {
                    if let item = listItem(lines[i]) {
                        while let last = stack.last, last >= item.indent { stack.removeLast() }
                        items.append((stack.count, item.ordered, item.task, item.text))
                        stack.append(item.indent)
                        i += 1
                    } else if trimmed(i).isEmpty {
                        var next = i
                        while next < lines.endIndex, trimmed(next).isEmpty { next += 1 }
                        guard next < lines.endIndex, listItem(lines[next]) != nil || indent(lines[next]) >= 2 else { break }
                        i = next
                    } else if indent(lines[i]) >= 2 || !startsBlock(trimmed(i)), !items.isEmpty, displayMath(lines, at: i) == nil {
                        items[items.count - 1].text += " " + trimmed(i)
                        i += 1
                    } else { break }
                }
                for item in items {
                    let spans = normalize(pieces(item.text, link: link).compactMap(\.span))
                    blocks.append(.item(level: item.level, ordered: item.ordered, task: item.task, spans: spans))
                }
                continue
            }
            var paragraph = ""
            while i < lines.endIndex, !trimmed(i).isEmpty {
                if !paragraph.isEmpty, startsBlock(trimmed(i)) || displayMath(lines, at: i) != nil { break }
                var piece = lines[i]
                let hardBreak = piece.hasSuffix("\\") || piece.hasSuffix("  ")
                if piece.hasSuffix("\\") { piece.removeLast() }
                piece = piece.trimmingCharacters(in: .whitespaces)
                paragraph += piece + (hardBreak ? "\u{0b}" : " ")
                i += 1
            }
            var spans: [DocSpan] = []
            func flush() {
                let normalized = normalize(spans)
                if !normalized.isEmpty { blocks.append(.paragraph(heading: 0, quote: false, spans: normalized)) }
                spans = []
            }
            for piece in pieces(paragraph, link: link) {
                switch piece {
                case let .span(span): spans.append(span)
                case let .image(source): flush(); blocks.append(.image(source))
                }
            }
            flush()
        }
        return blocks
    }

    private static func displayMath(_ lines: ArraySlice<String>, at index: Int) -> (text: String, end: Int)? {
        let mathFence = #/ {0,3}\$\$[ \t]*/#
        let line = lines[index]
        if let match = line.wholeMatch(of: #/ {0,3}\$\$([^$].*?)\$\$[ \t]*/#) {
            return (String(match.1).trimmingCharacters(in: .whitespaces), index + 1)
        }
        guard line.wholeMatch(of: mathFence) != nil,
              let end = lines[(index + 1)...].firstIndex(where: { $0.wholeMatch(of: mathFence) != nil }) else { return nil }
        return (lines[(index + 1)..<end].joined(separator: "\u{0b}"), end + 1)
    }

    static func fence(_ text: String) -> String? {
        guard let marker = text.first, marker == "`" || marker == "~" else { return nil }
        let run = text.prefix { $0 == marker }
        guard run.count >= 3, marker != "`" || !text[run.endIndex...].contains("`") else { return nil }
        return String(run)
    }

    static func closesFence(_ text: String, _ fence: String) -> Bool {
        text.hasPrefix(fence) && text.allSatisfy { $0 == fence.first }
    }

    private static func isRule(_ text: String) -> Bool {
        let compact = text.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func isTableSeparator(_ text: String) -> Bool {
        text.contains("-") && text.wholeMatch(of: #/\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?/#) != nil
    }

    private static func startsBlock(_ text: String) -> Bool {
        fence(text) != nil || text.hasPrefix(">") || isRule(text) || text.wholeMatch(of: #/#{1,6}[ \t].*/#) != nil
            || listItem(text) != nil
    }

    private static func indent(_ line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    private static func listItem(_ line: String) -> (indent: Int, ordered: Bool, task: Bool, text: String)? {
        guard let match = line.wholeMatch(of: #/([ \t]*)([-*+]|\d{1,9}[.)])[ \t]+(.*)/#) else { return nil }
        var text = String(match.3), task = false
        if let box = text.wholeMatch(of: #/\[[ xX]\][ \t]+(.*)/#) { task = true; text = String(box.1) }
        return (indent(line), match.2.last == "." || match.2.last == ")", task, text)
    }

    private static func cells(_ row: String, link: (String) -> String?) -> [[DocSpan]] {
        var cells: [String] = [], current = "", escaped = false
        for character in row {
            if escaped { current.append(character == "|" ? "|" : "\\\(character)"); escaped = false }
            else if character == "\\" { escaped = true }
            else if character == "|" { cells.append(current); current = "" }
            else { current.append(character) }
        }
        cells.append(current)
        if cells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeFirst() }
        if cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
        return cells.map { normalize(pieces($0.trimmingCharacters(in: .whitespaces), inTable: true, link: link).compactMap(\.span)) }
    }

    enum Piece {
        case span(DocSpan), image(String)
        var span: DocSpan? { if case let .span(span) = self { span } else { nil } }
    }

    static func pieces(_ text: String, inTable: Bool = false, link: (String) -> String?) -> [Piece] {
        let chars = Array(text)
        var previousMathWeight: Bool?
        return inline(chars, chars.startIndex, chars.endIndex, DocSpan(""), inTable: inTable, link: link).map { piece in
            guard case var .span(span) = piece, span.math else {
                previousMathWeight = nil
                return piece
            }
            span.alternateMathWeight = previousMathWeight == false
            previousMathWeight = span.alternateMathWeight
            return .span(span)
        }
    }

    private static let namedEntities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}"]

    private static func entity(_ chars: [Character], at start: Int, to end: Int) -> (String, Int)? {
        var i = start + 1
        while i < end, i - start <= 8, chars[i].isASCII, chars[i].isLetter || chars[i].isNumber || chars[i] == "#" { i += 1 }
        guard i < end, chars[i] == ";" else { return nil }
        let name = String(chars[(start + 1)..<i])
        if let value = namedEntities[name] { return (value, i + 1) }
        guard name.first == "#" else { return nil }
        let digits = name.dropFirst(), hex = digits.first == "x" || digits.first == "X"
        guard let value = UInt32(hex ? digits.dropFirst() : digits, radix: hex ? 16 : 10) else { return nil }
        if value == 10 || value == 13 { return ("\u{0b}", i + 1) }
        if value < 32, value != 9, value != 11 { return ("\u{fffd}", i + 1) }
        return (UnicodeScalar(value).map(String.init) ?? "\u{fffd}", i + 1)
    }

    private static let latexEntities = ["&amp;": "&", "&#36;": "$", "&#96;": "`"]

    private static func startsNumericLatex(_ text: String) -> Bool {
        text.firstMatch(of: #/^(?:\\relax )*\.?[0-9]/#) != nil
    }

    static func encodeInlineMath(_ text: String, inTable: Bool) -> String {
        var encoded = text.replacing(#/\\.|[&$`]/#) { match in
            switch match.0 {
            case "&": "&amp;"
            case "$": "&#36;"
            case "`": "&#96;"
            default: String(match.0)
            }
        }
        if inTable {
            encoded = encoded.replacing(#/(\\*)\|/#) { match in
                let slashes = String(match.1)
                return slashes + slashes + "\\|"
            }
        }
        return startsNumericLatex(text) ? "\\relax " + encoded : encoded
    }

    private static func inlineMath(_ chars: [Character], at start: Int, to end: Int) -> (String, Int)? {
        guard start + 1 < end, !chars[start + 1].isWhitespace else { return nil }
        func startsNumber(at index: Int) -> Bool {
            guard index < end else { return false }
            let digit = chars[index] == "." ? index + 1 : index
            return digit < end && chars[digit].isASCII && chars[digit].isNumber
        }
        var i = start + 1
        while i < end, !chars[i].isNewline {
            switch chars[i] {
            case "$":
                guard i > start + 1, !chars[i - 1].isWhitespace,
                      !startsNumber(at: start + 1) || !startsNumber(at: i + 1) else { return nil }
                let text = String(chars[(start + 1)..<i])
                let source = text.hasPrefix("\\relax ") && startsNumericLatex(text) ? String(text.dropFirst(7)) : text
                return (source.replacing(#/\\.|&(?:amp|#36|#96);/#) { latexEntities[String($0.0)] ?? String($0.0) }, i + 1)
            case "`": return nil
            case "\\":
                guard i + 1 < end, !chars[i + 1].isNewline else { return nil }
                i += 2
            default: i += 1
            }
        }
        return nil
    }

    private static func inline(_ c: [Character], _ from: Int, _ to: Int, _ style: DocSpan,
                               inTable: Bool, link: (String) -> String?) -> [Piece] {
        var result: [Piece] = []
        var literal = ""
        func emit() {
            guard !literal.isEmpty else { return }
            var span = style
            span.text = literal
            result.append(.span(span))
            literal = ""
        }
        func starts(_ token: String, _ at: Int) -> Bool {
            let token = Array(token)
            return at + token.count <= to && Array(c[at..<at + token.count]) == token
        }
        func closing(_ token: String, after start: Int) -> Int? {
            var j = start
            while j < to {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "`" { j += 1; continue }
                if starts(token, j), j > start {
                    var end = j + token.count
                    while end < to, c[end] == token.first! { end += 1 }
                    return end - token.count
                }
                j += 1
            }
            return nil
        }
        func bracket(_ open: Int) -> Int? {
            var depth = 0, j = open
            while j < to {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "[" { depth += 1 }
                if c[j] == "]" { depth -= 1; if depth == 0 { return j } }
                j += 1
            }
            return nil
        }
        func destination(_ open: Int) -> (url: String, end: Int)? {
            guard open < to, c[open] == "(" else { return nil }
            var depth = 0, j = open
            while j < to {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "(" { depth += 1 }
                if c[j] == ")" { depth -= 1; if depth == 0 { break } }
                j += 1
            }
            guard j < to else { return nil }
            var url = String(c[(open + 1)..<j]).trimmingCharacters(in: .whitespaces)
            if let space = url.firstIndex(of: " ") { url = String(url[..<space]) }
            if url.hasPrefix("<"), url.hasSuffix(">") { url = String(url.dropFirst().dropLast()) }
            return (url, j + 1)
        }
        var i = from
        while i < to {
            let ch = c[i]
            if ch == "\\", i + 1 < to {
                if c[i + 1].isPunctuation || c[i + 1].isSymbol { literal.append(c[i + 1]); i += 2; continue }
            }
            if ch == "&", let (value, end) = entity(c, at: i, to: to) {
                literal += value
                i = end
                continue
            }
            if ch == "$" {
                if let (formula, end) = inlineMath(c, at: i, to: to) {
                    emit()
                    var span = style
                    span.text = inTable ? formula.replacing(#/(\\*)\|/#) {
                        String(repeating: "\\", count: $0.1.count / 2) + "|"
                    } : formula
                    span.math = true
                    result.append(.span(span))
                    i = end
                    continue
                }
                repeat { literal.append("$"); i += 1 } while i < to && c[i] == "$"
                continue
            }
            if ch == "`" {
                var n = 0
                while i + n < to, c[i + n] == "`" { n += 1 }
                var j = i + n, found: Int?
                while j < to {
                    if c[j] == "`" {
                        var m = 0
                        while j + m < to, c[j + m] == "`" { m += 1 }
                        if m == n { found = j; break }
                        j += m
                    } else { j += 1 }
                }
                if let found {
                    emit()
                    var code = String(c[(i + n)..<found])
                    if code.count > 1, code.hasPrefix(" "), code.hasSuffix(" ") { code = String(code.dropFirst().dropLast()) }
                    var span = style
                    span.text = code
                    span.code = true
                    result.append(.span(span))
                    i = found + n
                    continue
                }
                literal += String(repeating: "`", count: n)
                i += n
                continue
            }
            if ch == "!", i + 1 < to, c[i + 1] == "[", let close = bracket(i + 1), let target = destination(close + 1) {
                emit()
                result.append(.image(target.url))
                i = target.end
                continue
            }
            if ch == "[", let close = bracket(i), let target = destination(close + 1) {
                emit()
                var inner = style
                inner.link = link(target.url)
                result += inline(c, i + 1, close, inner, inTable: inTable, link: link)
                i = target.end
                continue
            }
            if ch == "<", let close = c[i..<to].firstIndex(of: ">") {
                let tag = String(c[(i + 1)..<close])
                if tag.hasPrefix("!-- ernest:"), String(c[i...close]).wholeMatch(of: alignmentMetadata) != nil {
                    i = close + 1
                    continue
                }
                if tag.hasPrefix("http://") || tag.hasPrefix("https://") || tag.hasPrefix("mailto:") {
                    emit()
                    var span = style
                    span.text = tag
                    span.link = link(tag)
                    result.append(.span(span))
                    i = close + 1
                    continue
                }
                if tag.wholeMatch(of: #/\/?[A-Za-z][A-Za-z0-9-]*(\s[^>]*)?\/?/#) != nil {
                    if tag.lowercased().hasPrefix("br") { literal.append("\u{0b}") }
                    i = close + 1
                    continue
                }
            }
            var matched = false
            for (token, apply) in [("**", { (s: inout DocSpan) in s.bold = true }), ("__", { $0.bold = true }),
                                   ("~~", { $0.strike = true }), ("*", { $0.italic = true }), ("_", { $0.italic = true })] {
                guard starts(token, i), i + token.count < to, c[i + token.count] != " ",
                      let end = closing(token, after: i + token.count) else { continue }
                if token == "_", i > from, c[i - 1].isLetter || c[i - 1].isNumber { continue }
                emit()
                var inner = style
                apply(&inner)
                result += inline(c, i + token.count, end, inner, inTable: inTable, link: link)
                i = end + token.count
                matched = true
                break
            }
            if matched { continue }
            literal.append(ch)
            i += 1
        }
        emit()
        return result
    }

    // MARK: Google Docs

    static let mathFont = "STIX Two Text"
    static let alternateMathWeight = 500

    static func isMath(_ style: [String: Any]) -> Bool {
        (style["weightedFontFamily"] as? [String: Any])?["fontFamily"] as? String == mathFont
    }

    static func hasAlternateMathWeight(_ style: [String: Any]) -> Bool {
        (style["weightedFontFamily"] as? [String: Any])?["weight"] as? Int == alternateMathWeight
    }

    static func displayMath(in paragraph: [String: Any]) -> String? {
        let style = paragraph["paragraphStyle"] as? [String: Any] ?? [:]
        guard style["alignment"] as? String == "CENTER", paragraph["bullet"] == nil, GoogleDocs.headingLevel(style) == 0 else { return nil }
        var text = ""
        for element in paragraph["elements"] as? [[String: Any]] ?? [] {
            guard let run = element["textRun"] as? [String: Any] else { return nil }
            let content = (run["content"] as? String ?? "").replacingOccurrences(of: "\n", with: "")
            guard !content.isEmpty else { continue }
            let textStyle = run["textStyle"] as? [String: Any] ?? [:]
            guard isMath(textStyle), textStyle["link"] == nil else { return nil }
            text += content
        }
        return text.isEmpty ? nil : text
    }

    /// Reads a Google Docs tab (its `documentTab`) into blocks with their index ranges.
    public static func elements(_ tab: [String: Any], link: (String) -> String? = normalizeLink) -> [DocElement] {
        let lists = tab["lists"] as? [String: Any] ?? [:]
        let objects = tab["inlineObjects"] as? [String: Any] ?? [:]
        let content = (tab["body"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        let codeGroups = GoogleDocs.codeGroups(content)
        var codeEnd = -1
        return content.enumerated().compactMap { index, element -> DocElement? in
            guard index > codeEnd else { return nil }
            let start = element["startIndex"] as? Int ?? 0, end = element["endIndex"] as? Int ?? 0
            if let group = codeGroups[index] {
                codeEnd = group.lastIndex
                let block = DocBlock.paragraph(heading: 0, quote: false, spans: [DocSpan(group.text, code: true)])
                return DocElement(block: block, start: start, end: content[codeEnd]["endIndex"] as? Int ?? 0, isTable: false)
            }
            if let paragraph = element["paragraph"] as? [String: Any] {
                return DocElement(block: block(paragraph, lists: lists, objects: objects, link: link), start: start, end: end, isTable: false)
            }
            if let table = element["table"] as? [String: Any] {
                let rows = (table["tableRows"] as? [[String: Any]] ?? []).map { row in
                    (row["tableCells"] as? [[String: Any]] ?? []).map { cell in
                        let paragraphs = (cell["content"] as? [[String: Any]] ?? []).compactMap { $0["paragraph"] as? [String: Any] }
                        var spans: [DocSpan] = []
                        for (index, paragraph) in paragraphs.enumerated() {
                            if index > 0 { spans.append(DocSpan(" ")) }
                            spans += runs(paragraph, objects: objects, link: link).spans
                        }
                        return normalize(spans)
                    }
                }
                return DocElement(block: .table(rows), start: start, end: end, isTable: true)
            }
            return nil
        }
    }

    public static func blocks(_ tab: [String: Any], link: (String) -> String? = normalizeLink) -> [DocBlock] {
        elements(tab, link: link).compactMap(\.block)
    }

    public static func matchesSyncedSignature(_ signature: String, in tab: [String: Any]) -> Bool {
        Self.signature(blocks(tab)) == signature
    }

    private static func block(_ paragraph: [String: Any], lists: [String: Any], objects: [String: Any],
                              link: (String) -> String?) -> DocBlock? {
        let elements = paragraph["elements"] as? [[String: Any]] ?? []
        if elements.contains(where: { $0["horizontalRule"] != nil }) { return .rule }
        if let text = displayMath(in: paragraph) { return .math(text) }
        let (spansRaw, image) = runs(paragraph, objects: objects, link: link)
        let spans = normalize(spansRaw)
        let style = paragraph["paragraphStyle"] as? [String: Any] ?? [:]
        if let bullet = paragraph["bullet"] as? [String: Any] {
            let listID = bullet["listId"] as? String ?? "", level = bullet["nestingLevel"] as? Int ?? 0
            return .item(level: level, ordered: GoogleDocs.isOrdered(lists, listID, level), task: false, spans: spans)
        }
        if spans.isEmpty { return image.map(DocBlock.image) }
        if spans.count == 1, !spans[0].math, spans[0].text == ruleText, !spans[0].sameStyle(DocSpan("", link: "x")) { return .rule }
        let heading = GoogleDocs.headingLevel(style)
        let indent = ((style["indentStart"] as? [String: Any])?["magnitude"] as? Double) ?? 0
        return .paragraph(heading: heading, quote: heading == 0 && indent > 0, spans: spans)
    }

    private static func runs(_ paragraph: [String: Any], objects: [String: Any], link: (String) -> String?) -> (spans: [DocSpan], image: String?) {
        var spans: [DocSpan] = [], image: String?
        for element in paragraph["elements"] as? [[String: Any]] ?? [] {
            if let run = element["textRun"] as? [String: Any] {
                let style = run["textStyle"] as? [String: Any] ?? [:]
                var span = DocSpan((run["content"] as? String ?? "").replacingOccurrences(of: "\n", with: ""))
                span.bold = style["bold"] as? Bool ?? false
                span.italic = style["italic"] as? Bool ?? false
                span.strike = style["strikethrough"] as? Bool ?? false
                span.code = GoogleDocs.isMonospace(style)
                span.math = isMath(style)
                span.alternateMathWeight = span.math && hasAlternateMathWeight(style)
                if let value = style["link"] as? [String: Any] {
                    if let url = value["url"] as? String { span.link = link(url) }
                    else if let tab = value["tabId"] as? String { span.link = "tab:" + tab }
                }
                spans.append(span)
            } else if let rich = (element["richLink"] as? [String: Any])?["richLinkProperties"] as? [String: Any],
                      let uri = rich["uri"] as? String {
                spans.append(DocSpan(rich["title"] as? String ?? uri, link: link(uri)))
            } else if let object = element["inlineObjectElement"] as? [String: Any], let id = object["inlineObjectId"] as? String {
                let embedded = ((objects[id] as? [String: Any])?["inlineObjectProperties"] as? [String: Any])?["embeddedObject"] as? [String: Any]
                image = ((embedded?["imageProperties"] as? [String: Any])?["contentUri"] as? String) ?? ""
            }
        }
        return (spans, image)
    }
}
