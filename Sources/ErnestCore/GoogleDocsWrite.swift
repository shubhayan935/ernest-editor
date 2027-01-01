import Foundation

/// The Docs `batchUpdate` requests that turn one Google Docs tab into the given blocks.
/// Only blocks that differ are rewritten (a list counts as one block), bottom up so indexes stay valid.
public struct GoogleDocsEdit {
    struct Hunk {
        let delete: Range<Int>?
        let at: Int
        let units: [[DocBlock]]
    }
    let tab: String
    let trailing: Int?
    let hunks: [Hunk]

    public var isEmpty: Bool { hunks.isEmpty }

    /// Image sources that need a public URL before they can be inserted (everything but http and https).
    public var images: [String] {
        hunks.flatMap { $0.units.flatMap { $0 } }.compactMap { block in
            guard case let .image(source) = block, !source.hasPrefix("https://"), !source.hasPrefix("http://") else { return nil }
            return source
        }
    }

    public init(tab: [String: Any], tabID: String, to blocks: [DocBlock]) {
        self.tab = tabID
        let elements = DocBlocks.elements(tab)
        let old = Self.units(elements.enumerated().compactMap { index, element in element.block.map { ($0, index) } })
        let new = Self.units(blocks.map { ($0, 0) })
        let pairs = Self.matches(old.map(\.signature), new.map(\.signature))

        var hunks: [Hunk] = [], touchesEnd = false
        var o = 0, n = 0, p = 0
        while o < old.count || n < new.count {
            if p < pairs.count, pairs[p] == (o, n) { o += 1; n += 1; p += 1; continue }
            let oldStart = o, newStart = n
            var nextO = p < pairs.count ? pairs[p].0 : old.count, nextN = p < pairs.count ? pairs[p].1 : new.count
            func insertionElement() -> Int { oldStart > 0 ? old[oldStart - 1].last + 1 : 0 }
            // Text can't go in at a table's index, so a table right after an insertion point is rewritten too.
            if nextO == oldStart, p < pairs.count, insertionElement() < elements.count, elements[insertionElement()].isTable {
                p += 1
                nextO = p < pairs.count ? pairs[p].0 : old.count
                nextN = p < pairs.count ? pairs[p].1 : new.count
            }
            let units = Array(new[newStart..<nextN]).map(\.blocks)
            if nextO > oldStart {
                let first = elements[old[oldStart].first], lastIndex = old[nextO - 1].last
                var end = elements[lastIndex].end
                if lastIndex + 1 < elements.count, elements[lastIndex + 1].isTable, !elements[lastIndex].isTable { end -= 1 }
                if lastIndex == elements.count - 1 { touchesEnd = true }
                hunks.append(Hunk(delete: first.start..<end, at: first.start, units: units))
            } else {
                let element = insertionElement()
                if element >= elements.count { touchesEnd = true }
                hunks.append(Hunk(delete: nil, at: element < elements.count ? elements[element].start : (elements.last?.end ?? 1), units: units))
            }
            o = nextO
            n = nextN
        }
        if touchesEnd, let last = elements.last, last.block != nil || last.isTable { trailing = last.end - 1 } else { trailing = nil }
        self.hunks = hunks
    }

    public func requests(images: [String: String] = [:]) -> [[String: Any]] {
        var requests: [[String: Any]] = []
        if let trailing {
            requests.append(insert("\n", at: trailing))
            requests += resetParagraphs(trailing + 1..<trailing + 2)
        }
        for hunk in hunks.reversed() {
            let at = hunk.at
            if let range = hunk.delete, !range.isEmpty { requests.append(["deleteContentRange": ["range": self.range(range)]]) }
            for unit in hunk.units.reversed() { requests += insert(unit, at: at, images: images) }
        }
        return requests
    }

    // MARK: Units

    private struct Unit { let signature: String; let blocks: [DocBlock]; let first: Int; let last: Int }

    private static func units(_ blocks: [(DocBlock, Int)]) -> [Unit] {
        var units: [Unit] = []
        var list: [(DocBlock, Int)] = []
        func flush() {
            guard let first = list.first, let last = list.last else { return }
            units.append(Unit(signature: list.map(\.0.signature).joined(separator: "\n"), blocks: list.map(\.0), first: first.1, last: last.1))
            list = []
        }
        for (block, index) in blocks {
            if case let .item(level, ordered, task, _) = block {
                if level == 0, let head = list.first?.0, case let .item(_, headOrdered, headTask, _) = head,
                   headOrdered != ordered || headTask != task { flush() }
                list.append((block, index))
                continue
            }
            flush()
            units.append(Unit(signature: block.signature, blocks: [block], first: index, last: index))
        }
        flush()
        return units
    }

    private static func matches(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = [], i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { pairs.append((i, j)); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        return pairs
    }

    // MARK: Requests

    private func range(_ range: Range<Int>) -> [String: Any] {
        var value: [String: Any] = ["startIndex": range.lowerBound, "endIndex": range.upperBound]
        if !tab.isEmpty { value["tabId"] = tab }
        return value
    }

    private func location(_ index: Int) -> [String: Any] {
        var value: [String: Any] = ["index": index]
        if !tab.isEmpty { value["tabId"] = tab }
        return value
    }

    private func insert(_ text: String, at index: Int) -> [String: Any] {
        ["insertText": ["location": location(index), "text": text]]
    }

    private func resetParagraphs(_ range: Range<Int>) -> [[String: Any]] {
        [["updateParagraphStyle": ["range": self.range(range), "paragraphStyle": ["namedStyleType": "NORMAL_TEXT"],
                                   "fields": "namedStyleType,indentStart,indentFirstLine,alignment"]],
         ["deleteParagraphBullets": ["range": self.range(range)]]]
    }

    private func insert(_ unit: [DocBlock], at at: Int, images: [String: String]) -> [[String: Any]] {
        guard let first = unit.first else { return [] }
        switch first {
        case let .table(rows):
            let columns = rows.map(\.count).max() ?? 0
            guard !rows.isEmpty, columns > 0 else { return [] }
            var requests: [[String: Any]] = [["insertTable": ["location": location(at), "rows": rows.count, "columns": columns]]]
            for (r, row) in rows.enumerated().reversed() {
                for (c, cell) in row.enumerated().reversed() {
                    let index = at + 4 + r * (1 + 2 * columns) + 2 * c
                    let text = cell.map(\.text).joined()
                    guard !text.isEmpty else { continue }
                    requests.append(insert(text, at: index))
                    requests += styles(cell, from: index)
                }
            }
            return requests
        case let .image(source):
            guard let uri = source.hasPrefix("https://") || source.hasPrefix("http://") ? source : images[source] else { return [] }
            return [insert("\n", at: at)] + resetParagraphs(at..<at + 1)
                + [["insertInlineImage": ["location": location(at), "uri": uri]]]
        default:
            var text = "", requests: [[String: Any]] = [], spans: [(Int, [DocSpan])] = []
            var paragraphs: [(Range<Int>, DocBlock)] = []
            var preset: String?
            for block in unit {
                let start = at + text.utf16.count
                switch block {
                case let .paragraph(_, _, content):
                    spans.append((start, content))
                    text += content.map(\.text).joined() + "\n"
                case let .math(equation):
                    spans.append((start, [DocSpan(equation, math: true)]))
                    text += equation + "\n"
                case let .item(level, ordered, task, content):
                    if preset == nil { preset = task ? "BULLET_CHECKBOX" : ordered ? "NUMBERED_DECIMAL_ALPHA_ROMAN" : "BULLET_DISC_CIRCLE_SQUARE" }
                    let tabs = String(repeating: "\t", count: level)
                    spans.append((start + tabs.utf16.count, content))
                    text += tabs + content.map(\.text).joined() + "\n"
                case .rule:
                    text += DocBlocks.ruleText + "\n"
                default: continue
                }
                paragraphs.append((start..<at + text.utf16.count, block))
            }
            guard !text.isEmpty else { return [] }
            let whole = at..<at + text.utf16.count
            requests.append(insert(text, at: at))
            requests.append(["updateTextStyle": ["range": range(whole), "textStyle": [String: Any](),
                                                 "fields": "bold,italic,strikethrough,underline,link,weightedFontFamily"]])
            requests += resetParagraphs(whole)
            for (range, block) in paragraphs {
                if case let .paragraph(heading, quote, _) = block, heading > 0 || quote {
                    let style: [String: Any] = heading > 0 ? ["namedStyleType": "HEADING_\(heading)"]
                        : ["indentStart": ["magnitude": 36, "unit": "PT"], "indentFirstLine": ["magnitude": 36, "unit": "PT"]]
                    requests.append(["updateParagraphStyle": ["range": self.range(range), "paragraphStyle": style,
                                                              "fields": heading > 0 ? "namedStyleType" : "indentStart,indentFirstLine"]])
                }
                switch block {
                case .rule, .math:
                    requests.append(["updateParagraphStyle": ["range": self.range(range), "paragraphStyle": ["alignment": "CENTER"], "fields": "alignment"]])
                default: break
                }
            }
            for (start, content) in spans { requests += styles(content, from: start) }
            if let preset { requests.append(["createParagraphBullets": ["range": range(whole), "bulletPreset": preset]]) }
            return requests
        }
    }

    private func styles(_ spans: [DocSpan], from start: Int) -> [[String: Any]] {
        var requests: [[String: Any]] = [], offset = start
        for span in spans {
            let length = span.text.utf16.count
            defer { offset += length }
            var style: [String: Any] = [:], fields: [String] = []
            if span.bold { style["bold"] = true; fields.append("bold") }
            if span.italic { style["italic"] = true; fields.append("italic") }
            if span.strike { style["strikethrough"] = true; fields.append("strikethrough") }
            if span.code || span.math {
                var font: [String: Any] = ["fontFamily": span.math ? DocBlocks.mathFont : "Roboto Mono"]
                if span.alternateMathWeight { font["weight"] = DocBlocks.alternateMathWeight }
                style["weightedFontFamily"] = font
                fields.append("weightedFontFamily")
            }
            if let link = span.link.flatMap(Self.docsLink) { style["link"] = link; fields.append("link") }
            guard !fields.isEmpty, length > 0 else { continue }
            requests.append(["updateTextStyle": ["range": range(offset..<offset + length), "textStyle": style, "fields": fields.joined(separator: ",")]])
        }
        return requests
    }

    static func docsLink(_ link: String) -> [String: Any]? {
        if link.hasPrefix("tab:") { return ["tabId": String(link.dropFirst(4))] }
        if link.hasPrefix("gdoc:") { return ["url": "https://docs.google.com/document/d/\(link.dropFirst(5))/edit"] }
        if ["https", "http", "mailto"].contains(URL(string: link)?.scheme?.lowercased() ?? "") { return ["url": link] }
        return nil
    }
}
