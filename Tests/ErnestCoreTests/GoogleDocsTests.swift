import Foundation
import Testing
@testable import ErnestCore

private let planID = "1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd"
private let researchID = "1LiNkEdDoCaBcDeFgHiJkLmNoPqRsTuVwXyZ01234"

@Test func monospaceParagraphsImportAsFencedCode() throws {
    let doc = GoogleDocs.parse(try fixture("1MonospaceCodeBlocksFixture0123456789"))
    let markdown = doc.tabs[0].markdown
    let target = "https://docs.google.com/document/d/\(researchID)/edit"
    #expect(markdown == """
    **ASCII table**

    ```
      | Name  | Score |
      | Ada   | 100   |
      | Linus |  99   |
    ```

    **JSON with soft line breaks**

    ```
    {
      "ready": true,
      "count": 2
    }
    ```

    Run `npm test` to check.

    - `first()`
    - `second()`

    ````
    ```
    [link](\(target))\u{20}\u{20}
    ````

    """)
    #expect(doc.linkedDocumentIDs.isEmpty)
    #expect(GoogleDocs.resolve(markdown) { _ in "https://example.com" } == markdown)
    #expect(DocBlocks.signature(DocBlocks.parse(markdown)) == doc.tabs[0].signature)
}

@Test func unstyledBlankParagraphSeparatesSingleMonospaceParagraphs() {
    let mono = ["weightedFontFamily": ["fontFamily": "Menlo"]]
    let body = ["content": [
        ["paragraph": ["elements": [["textRun": ["content": "first\n", "textStyle": mono]]]]],
        ["paragraph": ["elements": [["textRun": ["content": "\n"]]]]],
        ["paragraph": ["elements": [["textRun": ["content": "second\n", "textStyle": mono]]]]],
    ]]
    #expect(GoogleDocs.parse(["body": body]).tabs[0].markdown == "`first`\n\n`second`\n")
}

@Test func monospaceHeadingsAndLinksKeepTheirFormatting() {
    let mono = ["weightedFontFamily": ["fontFamily": "Menlo"]]
    let target = "https://example.com"
    var linked = mono
    linked["link"] = ["url": target]
    let paragraphs: [[String: Any]] = [
        ["paragraphStyle": ["namedStyleType": "HEADING_2"], "elements": [
            ["textRun": ["content": "Setup\n", "textStyle": mono]],
        ]],
        ["elements": [["textRun": ["content": "npm install\n", "textStyle": mono]]]],
        ["elements": [["textRun": ["content": "npm help\n", "textStyle": linked]]]],
        ["elements": [["textRun": ["content": "npm test\n", "textStyle": mono]]]],
    ]
    let tab = GoogleDocs.parse(["body": ["content": paragraphs.map { ["paragraph": $0] }]]).tabs[0]
    #expect(tab.markdown == "## `Setup`\n\n`npm install`\n\n[`npm help`](\(target))\n\n`npm test`\n")
    #expect(DocBlocks.signature(DocBlocks.parse(tab.markdown)) == tab.signature)
}

@Test func inlineMonospacePreservesLiteralBackticks() {
    let target = "https://example.com"
    let mono = ["weightedFontFamily": ["fontFamily": "Menlo"]]
    var linked = mono
    linked["link"] = ["url": target]
    let body = ["content": [
        ["paragraph": ["elements": [["textRun": ["content": "`npm`\n", "textStyle": linked]]]]],
        ["paragraph": ["elements": [["textRun": ["content": "a``b\n", "textStyle": mono]]]]],
    ]]
    let tab = GoogleDocs.parse(["body": body]).tabs[0]
    #expect(tab.markdown == "[`` `npm` ``](\(target))\n\n```a``b```\n")
    #expect(DocBlocks.signature(DocBlocks.parse(tab.markdown)) == tab.signature)
}

@Test func inlineMonospaceSoftBreakDoesNotOpenAFence() {
    let mono = ["weightedFontFamily": ["fontFamily": "Menlo"]]
    let body = ["content": [
        ["paragraph": ["elements": [
            ["textRun": ["content": "before\u{0b}a``b", "textStyle": mono]],
            ["textRun": ["content": " tail\n"]],
        ]]],
        ["paragraph": ["elements": [["textRun": ["content": "Next paragraph\n"]]]]],
    ]]
    let markdown = GoogleDocs.parse(["body": body]).tabs[0].markdown
    #expect(markdown == "`before`\\\n```a``b``` tail\n\nNext paragraph\n")
    #expect(DocBlocks.parse(markdown) == [
        .paragraph(heading: 0, quote: false, spans: [
            DocSpan("before", code: true), DocSpan("\u{0b}"), DocSpan("a``b", code: true), DocSpan(" tail"),
        ]),
        .paragraph(heading: 0, quote: false, spans: [DocSpan("Next paragraph")]),
    ])
}

private func fixture(_ id: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/google-docs/\(id).json")
    return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

@Test func googleDocLinksAreRecognized() {
    #expect(GoogleDocs.documentID(in: "https://docs.google.com/document/d/\(planID)/edit?tab=t.0") == planID)
    #expect(GoogleDocs.documentID(in: " https://docs.google.com/document/u/1/d/\(planID)/view ") == planID)
    #expect(GoogleDocs.documentID(in: "https://docs.google.com/spreadsheets/d/\(planID)/edit") == nil)
    #expect(GoogleDocs.documentID(in: "https://example.com/document/d/\(planID)") == nil)
    #expect(GoogleDocs.documentID(in: "not a link") == nil)
    #expect(GoogleDocs.tabID(in: "https://docs.google.com/document/d/\(planID)/edit?tab=t.details") == "t.details")
}

@Test func tabsKeepTheirFormattingAndNesting() throws {
    let doc = GoogleDocs.parse(try fixture(planID))
    #expect(doc.title == "Launch plan")
    #expect(doc.tabs.map(\.title) == ["Overview", "Details"])
    #expect(doc.tabs[1].children.map(\.title) == ["Appendix"])
    let overview = doc.tabs[0].markdown
    #expect(overview.hasPrefix("# Launch plan\n\n# Goals\n\n"))
    #expect(overview.contains("Ship **offline** first, *then* sync. See [the research doc](https://docs.google.com/document/d/\(researchID)/edit) and [details](ernest-gdoc-tab://\(planID)/t.details). Run `npm test`."))
    #expect(overview.contains("- First point\n  - Nested point\n- Second point\n\n1. Step one\n2. Step two"))
    #expect(overview.contains("![Roadmap](ernest-gdoc-image://kix.image1)"))
    #expect(overview.contains("| Owner | Date |\n| --- | --- |\n| Ada | May 2 |"))
    #expect(overview.contains("~~Removed~~"))
    #expect(doc.tabs[0].images["kix.image1"]?.absoluteString == "http://127.0.0.1:8737/images/roadmap.png")
    #expect(doc.tabs[1].markdown == "## Details\n\nBudget is 5 \\* 3 \\[approx\\].\n")
}

@Test func linkedDocumentsAreFoundOnceAndResolved() throws {
    let doc = GoogleDocs.parse(try fixture(planID))
    #expect(doc.linkedDocumentIDs == [researchID])
    #expect(GoogleDocs.parse(try fixture(researchID)).linkedDocumentIDs == [planID])
    let resolved = GoogleDocs.resolve(doc.tabs[0].markdown) { target in
        GoogleDocs.documentID(in: target) == researchID ? "ernest://page/Research.md" : nil
    }
    #expect(resolved.contains("[the research doc](ernest://page/Research.md)"))
    #expect(resolved.contains("](ernest-gdoc-image://kix.image1)"))
}

@Test func legacyDocumentsWithoutTabsBecomeOnePage() {
    let doc = GoogleDocs.parse(["documentId": planID, "title": "Old doc", "body": ["content": [
        ["paragraph": ["elements": [["textRun": ["content": "# not a heading\n"]]]]],
        ["paragraph": ["elements": [["textRun": ["content": "1. not a list\n"]]]]],
    ]]])
    #expect(doc.tabs.count == 1)
    #expect(doc.tabs[0].markdown == "\\# not a heading\n\n1\\. not a list\n")
}

@Test func importWritesTabsLinkedDocsAndOfflineImages() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let docs = [planID: try Data(JSONSerialization.data(withJSONObject: fixture(planID))),
                researchID: try Data(JSONSerialization.data(withJSONObject: fixture(researchID)))]
    let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    let bundle = try await GoogleDocsImport.fetch("https://docs.google.com/document/d/\(planID)/edit",
        document: { id in try #require(docs[id]) }, image: { _ in (png, nil) })
    let page = try GoogleDocsImport.write(bundle, parent: nil, to: library)
    #expect(page == "Launch plan.md")
    #expect(Set(library.pages().map(\.id)) == ["Launch plan.md", "Launch plan/Details.md", "Launch plan/Details/Appendix.md",
                                                "Launch plan/Research notes.md"])
    let overview = try String(contentsOf: library.url(page), encoding: .utf8)
    #expect(overview.hasSuffix("<!-- ernest: sidecar=\".Launch plan.md.ernest.json\" guide=\"AGENTS.md\" -->\n"))
    #expect(overview.contains("[the research doc](ernest://page/Launch%20plan/Research%20notes.md)"))
    #expect(overview.contains("[details](ernest://page/Launch%20plan/Details.md)"))
    let image = try #require(DocBlocks.parse(overview).compactMap { block -> String? in
        if case let .image(source) = block { return source }
        return nil
    }.first)
    #expect(overview.contains("![Roadmap](\(image))"))
    #expect(image.hasPrefix(".assets/"))
    #expect(try library.localImage(image)?.data == png)
    let research = try String(contentsOf: library.url("Launch plan/Research notes.md"), encoding: .utf8)
    #expect(research.hasSuffix("<!-- ernest: sidecar=\".Research notes.md.ernest.json\" guide=\"../AGENTS.md\" -->\n"))
    #expect(research.contains("[the plan](ernest://page/Launch%20plan.md)"))
    await #expect(throws: GoogleDocsError.notADocument) {
        try await GoogleDocsImport.fetch("https://example.com", document: { _ in Data() }, image: { _ in (Data(), nil) })
    }
}

@Test func inlineImagesGetTheirOwnParagraphAndHeadingLinksPointHome() {
    let doc = GoogleDocs.parse(["documentId": planID, "title": "Mixed",
        "inlineObjects": ["img": ["inlineObjectProperties": ["embeddedObject": ["title": "Chart",
            "imageProperties": ["contentUri": "https://example.com/chart.png"]]]]],
        "body": ["content": [["paragraph": ["elements": [
            ["textRun": ["content": "Before "]], ["inlineObjectElement": ["inlineObjectId": "img"]],
            ["textRun": ["content": " see ", "textStyle": [:]]],
            ["textRun": ["content": "goals\n", "textStyle": ["link": ["headingId": "h.goals"]]]],
        ]]]]]])
    #expect(doc.tabs[0].markdown == "Before\n\n![Chart](ernest-gdoc-image://img)\n\nsee [goals](https://docs.google.com/document/d/\(planID)/edit)\n")
    let heading = GoogleDocs.parse(["documentId": planID, "title": "Mixed",
        "inlineObjects": ["img": ["inlineObjectProperties": ["embeddedObject": ["imageProperties": ["contentUri": "https://example.com/a.png"]]]]],
        "body": ["content": [["paragraph": ["paragraphStyle": ["namedStyleType": "HEADING_2"], "elements": [
            ["inlineObjectElement": ["inlineObjectId": "img"]], ["textRun": ["content": "Roadmap\n"]]]]]]]])
    #expect(heading.tabs[0].markdown == "![](ernest-gdoc-image://img)\n\n## Roadmap\n")
}

@Test func importingATabLinkReturnsThatTabsPage() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let docs = [planID: try Data(JSONSerialization.data(withJSONObject: fixture(planID))),
                researchID: try Data(JSONSerialization.data(withJSONObject: fixture(researchID)))]
    let bundle = try await GoogleDocsImport.fetch("https://docs.google.com/document/d/\(planID)/edit?tab=t.appendix",
        document: { id in try #require(docs[id]) }, image: { _ in (Data(), nil) })
    #expect(try GoogleDocsImport.write(bundle, parent: nil, tab: "t.appendix", to: library) == "Launch plan/Details/Appendix.md")
}
