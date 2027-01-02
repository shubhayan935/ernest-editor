import Foundation
import Testing
@testable import ErnestCore

@Test func docsDoesNotExportEditorAlignmentMetadataAsText() {
    let plain = "# Title\n\nParagraph\n\n![Chart](https://example.com/chart.png)"
    let aligned = """
    # Title<!-- ernest:align center -->

    Paragraph<!-- ernest:align right -->

    ![Chart](https://example.com/chart.png)<!-- ernest:image justify 320 -->
    """
    #expect(DocBlocks.parse(aligned) == DocBlocks.parse(plain))
}

private let sample = """
# Plan

Ship **offline** first, *then* ~~maybe~~ sync. Run `npm test` and see [the site](https://example.com).

- One
  - Nested *item*
- Two

1. First
2. Second

- [ ] Write the spec

| Name | Notes |
| --- | --- |
| **Ada** | Wrote \\| things |

![chart](https://example.com/chart.png)

> [!NOTE]
> Quoted words

```swift
let x = 1
print(x)
```

---

Last line
"""

@Test func markdownBecomesDocBlocks() {
    let blocks = DocBlocks.parse(sample)
    #expect(blocks.count == 14)
    #expect(blocks[0] == .paragraph(heading: 1, quote: false, spans: [DocSpan("Plan")]))
    #expect(blocks[1] == .paragraph(heading: 0, quote: false, spans: [
        DocSpan("Ship "), DocSpan("offline", bold: true), DocSpan(" first, "), DocSpan("then", italic: true), DocSpan(" "),
        DocSpan("maybe", strike: true), DocSpan(" sync. Run "), DocSpan("npm test", code: true), DocSpan(" and see "),
        DocSpan("the site", link: "https://example.com"), DocSpan("."),
    ]))
    #expect(blocks[2] == .item(level: 0, ordered: false, task: false, spans: [DocSpan("One")]))
    #expect(blocks[3] == .item(level: 1, ordered: false, task: false, spans: [DocSpan("Nested "), DocSpan("item", italic: true)]))
    #expect(blocks[5] == .item(level: 0, ordered: true, task: false, spans: [DocSpan("First")]))
    #expect(blocks[7] == .item(level: 0, ordered: false, task: true, spans: [DocSpan("Write the spec")]))
    #expect(blocks[8] == .table([[[DocSpan("Name")], [DocSpan("Notes")]], [[DocSpan("Ada", bold: true)], [DocSpan("Wrote | things")]]]))
    #expect(blocks[9] == .image("https://example.com/chart.png"))
    #expect(blocks[10] == .paragraph(heading: 0, quote: true, spans: [DocSpan("Quoted words")]))
    #expect(blocks[11] == .paragraph(heading: 0, quote: false, spans: [DocSpan("let x = 1\u{0b}print(x)", code: true)]))
    #expect(blocks[12] == .rule)
    #expect(blocks[13] == .paragraph(heading: 0, quote: false, spans: [DocSpan("Last line")]))
}

@Test func boldItalicAndInlineImagesSplitCleanly() {
    #expect(DocBlocks.parse("***both*** and text ![x](https://a.b/c.png) after") == [
        .paragraph(heading: 0, quote: false, spans: [DocSpan("both", bold: true, italic: true), DocSpan(" and text")]),
        .image("https://a.b/c.png"),
        .paragraph(heading: 0, quote: false, spans: [DocSpan("after")]),
    ])
}

@Test func uploadDecodesEntitiesAndDistinguishesMathFromLiteralText() {
    let markdown = #"""
    # R&amp;D &lt;tag&gt; &quot;A&#39;s&quot; &apos;B&apos;&nbsp;&#x1F680;

    **&lt;3** costs $5 to $10. Keep \$literal, `$x$ &amp;`, &amp;lt;, and &unknown;.
    Inline $x_1^2$ and $\relax 2 &amp; &#36; &#96;$.
    $$
    \begin{aligned}
    x &< y \\
    z &= 2
    \end{aligned}
    $$
    After

    $$a^2+b^2=c^2$$
    """#
    let blocks = DocBlocks.parse(markdown)
    #expect(blocks == [
        .paragraph(heading: 1, quote: false, spans: [DocSpan("R&D <tag> \"A's\" 'B'\u{a0}🚀")]),
        .paragraph(heading: 0, quote: false, spans: [
            DocSpan("<3", bold: true), DocSpan(" costs $5 to $10. Keep $literal, "), DocSpan("$x$ &amp;", code: true),
            DocSpan(", &lt;, and &unknown;. Inline "), DocSpan("x_1^2", math: true), DocSpan(" and "),
            DocSpan("2 & $ `", math: true), DocSpan("."),
        ]),
        .math(#"\begin{aligned}"# + "\u{0b}" + #"x &< y \\"# + "\u{0b}z &= 2\u{0b}" + #"\end{aligned}"#),
        .paragraph(heading: 0, quote: false, spans: [DocSpan("After")]),
        .math("a^2+b^2=c^2"),
    ])
    #expect(DocBlocks.parse("Unclosed $x\n\n$$\nopen") == [
        .paragraph(heading: 0, quote: false, spans: [DocSpan("Unclosed $x")]),
        .paragraph(heading: 0, quote: false, spans: [DocSpan("$$ open")]),
    ])
}

@Test func previouslyUploadedLiteralEntitiesAndMathKeepTheirSyncBaseline() {
    let text = "R&amp;D and $x^2$"
    let oldSignature = DocBlocks.signature([.paragraph(heading: 0, quote: false, spans: [DocSpan(text)])])
    let remote = documentTab([paragraph(text, 1)])
    #expect(DocBlocks.matchesSyncedSignature(oldSignature, in: remote))
    #expect(!DocBlocks.matchesSyncedSignature(oldSignature, in: documentTab([paragraph(text + "!", 1)])))
    #expect(!GoogleDocsEdit(tab: remote, tabID: "t.0", to: DocBlocks.parse(text)).isEmpty)
}

@Test func pageLinksPointAtTheirTabOrDoc() {
    let links = ["Plan.md": GoogleLink(document: "doc1", tab: "t.0", revision: "", synced: ""),
                 "Plan/Notes.md": GoogleLink(document: "doc1", tab: "t.9", revision: "", synced: ""),
                 "Other.md": GoogleLink(document: "doc2", tab: "t.0", revision: "", synced: "")]
    let resolve = GoogleDocsImport.linkResolver(links, document: "doc1")
    #expect(resolve("ernest://page/Plan/Notes.md") == "tab:t.9")
    #expect(resolve("ernest://page/Other.md") == "gdoc:doc2")
    #expect(resolve("ernest://page/Local%20only.md") == nil)
    #expect(resolve("https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd/edit?tab=t.1") == "gdoc:1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd")
    #expect(GoogleDocsEdit.docsLink("tab:t.9")?["tabId"] as? String == "t.9")
    #expect(GoogleDocsEdit.docsLink("javascript:alert(1)") == nil)
}

@Test func importRecordsTheLinkForEveryTab() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/google-docs")
    let bundle = try await GoogleDocsImport.fetch("https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd/edit",
                                                  document: { try Data(contentsOf: fixtures.appendingPathComponent("\($0).json")) },
                                                  image: { _ in (Data([0x89, 0x50, 0x4E, 0x47]), "image/png") })
    let page = try GoogleDocsImport.write(bundle, parent: nil, to: library)
    let link = try #require(library.googleLink(page))
    #expect(link.document == "1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd" && link.tab == "t.0" && !link.synced.isEmpty && !link.dirty)
    #expect(link.syncedTitle == bundle.root.tabs.first?.title)
    #expect(library.googleLinks().count == library.pages().count)
    try library.setGoogleLink(page, nil)
    #expect(library.googleLink(page) == nil)
}

@Test func unchangedPagesNeedNoRequests() {
    let tab = documentTab([paragraph("Hello", 1), paragraph("World", 7)])
    #expect(GoogleDocsEdit(tab: tab, tabID: "t.0", to: DocBlocks.parse("Hello\n\nWorld")).isEmpty)
    let edit = GoogleDocsEdit(tab: tab, tabID: "t.0", to: DocBlocks.parse("Hello\n\nWorld!"))
    let requests = edit.requests()
    let deletes = requests.compactMap { ($0["deleteContentRange"] as? [String: Any])?["range"] as? [String: Any] }
    #expect(deletes.count == 1 && deletes[0]["startIndex"] as? Int == 7 && deletes[0]["endIndex"] as? Int == 13)
}

@Test func aTitleOnlyRenameDoesNotPushAnImportedBodyThatCannotRoundTrip() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    var indented = paragraph("Indented", 1)
    var contents = try #require(indented["paragraph"] as? [String: Any])
    contents["paragraphStyle"] = ["indentStart": ["magnitude": 36.0, "unit": "PT"] as [String: Any]]
    indented["paragraph"] = contents
    let tab = GoogleDocs.convert(documentTab([indented]), tabID: "t.0", title: "Original", document: "doc", children: [])
    let doc = GoogleDoc(id: "doc", title: "Original", tabs: [tab])
    let page = try GoogleDocsImport.write(GoogleDocsBundle(root: doc, linked: [], images: [:]), parent: nil, to: library)
    let renamed = try library.rename(page, title: "New/Title")
    let link = try #require(library.googleLink(renamed))
    let localSignature = DocBlocks.signature(DocBlocks.parse(try library.markdown(renamed)))
    #expect(localSignature != link.synced)
    #expect(link.dirty)
    #expect(link.pendingTitle == "New/Title")
    #expect(!link.needsBodyPush(signature: localSignature, overwrite: false))
    #expect(!link.needsBodyPush(signature: localSignature, overwrite: true))

    var bodyEdited = link
    bodyEdited.bodyDirty = true
    try library.setGoogleLink(renamed, bodyEdited)
    #expect(try #require(library.googleLink(renamed)).needsBodyPush(signature: localSignature, overwrite: false))
}

private func paragraph(_ text: String, _ start: Int) -> [String: Any] {
    let end = start + text.utf16.count + 1
    return ["startIndex": start, "endIndex": end, "paragraph": ["elements": [
        ["startIndex": start, "endIndex": end, "textRun": ["content": text + "\n", "textStyle": [String: Any]()]],
    ], "paragraphStyle": ["namedStyleType": "NORMAL_TEXT"]]]
}

private func documentTab(_ content: [[String: Any]]) -> [String: Any] {
    let last = content.last?["endIndex"] as? Int ?? 1
    let trailing: [String: Any] = ["startIndex": last, "endIndex": last + 1, "paragraph": ["elements": [
        ["startIndex": last, "endIndex": last + 1, "textRun": ["content": "\n", "textStyle": [String: Any]()]],
    ], "paragraphStyle": ["namedStyleType": "NORMAL_TEXT"]]]
    return ["body": ["content": [["startIndex": 0, "endIndex": 1, "sectionBreak": [String: Any]()]] + content + [trailing]]]
}

// MARK: Against the mock Docs API

@Test func googleUploadAndTabRenameKeepDisplayPunctuation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let original = #"Plan/2026: A\B"#
    let page = try library.create(title: original)
    let mock = try await MockGoogle()
    let id = try #require(try await mock.call("/v1/documents", ["title": library.title(page)]).1["documentId"] as? String)
    let initial = GoogleDocs.parse(try await mock.document(id))
    #expect(initial.title == original)
    try library.setGoogleLink(page, GoogleLink(document: id, tab: "t.0", revision: initial.revision, synced: ""))
    let title = #"Plan:2026: A/B"#
    #expect(try library.rename(page, title: title) == page)
    let pending = try #require(library.googleLink(page))
    #expect(pending.dirty)
    #expect(pending.pendingTitle == title)
    let request = GoogleDocs.tabTitleRequest(tab: pending.tab, title: try #require(pending.pendingTitle))
    let (status, _) = try await mock.call("/v1/documents/\(id):batchUpdate", ["requests": [request]])
    #expect(status == 200)
    #expect(GoogleDocs.parse(try await mock.document(id)).tabs.first?.title == title)
}

@Test func aRemoteTabRenameConflictsEvenWhenTheBodyIsUnchanged() async throws {
    let mock = try await MockGoogle()
    let id = try #require(try await mock.call("/v1/documents", ["title": "Document"]).1["documentId"] as? String)
    let before = GoogleDocs.parse(try await mock.document(id))
    let tab = try #require(before.tabs.first)
    var link = GoogleLink(document: id, tab: tab.id, revision: before.revision, synced: tab.signature, syncedTitle: tab.title)
    link.pendingTitle = "Local/Rename"
    #expect(!link.hasTitleConflict(remoteTitle: tab.title, revision: before.revision))
    #expect(!link.hasTitleConflict(remoteTitle: tab.title, revision: "unrelated edit in another tab"))

    let request = GoogleDocs.tabTitleRequest(tab: tab.id, title: "Remote:Rename")
    let (status, _) = try await mock.call("/v1/documents/\(id):batchUpdate", ["requests": [request]])
    #expect(status == 200)
    let after = GoogleDocs.parse(try await mock.document(id))
    let remote = try #require(after.tabs.first)
    #expect(remote.signature == tab.signature)
    #expect(link.hasTitleConflict(remoteTitle: remote.title, revision: after.revision))
    link.syncedTitle = nil
    #expect(link.hasTitleConflict(remoteTitle: remote.title, revision: after.revision))
    link.pendingTitle = remote.title
    #expect(!link.hasTitleConflict(remoteTitle: remote.title, revision: after.revision))
}

@Test func applyingTheRemoteVersionClearsQueuedBodyAndTitleEdits() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Original")
    try library.save(id, markdown: "Local edit\n", previous: nil, sidecars: [:])
    let body = documentTab([paragraph("Hello", 1)])
    let remote = GoogleDocs.convert(body, tabID: "t.0", title: "Remote/Title", document: "doc", children: [])
    try library.setGoogleLink(id, GoogleLink(document: "doc", tab: remote.id, revision: "v1",
                                             synced: remote.signature, dirty: true, syncedTitle: "Original"))
    let renamed = try library.rename(id, title: "Local/Title")

    var link = try #require(library.googleLink(renamed))
    #expect(link.bodyDirty)
    #expect(link.hasTitleConflict(remoteTitle: remote.title, revision: "v2"))
    try library.save(renamed, markdown: remote.markdown, previous: "Local edit\n", sidecars: [:])
    let adoptedTitle = link.recordPull(from: remote, revision: "v2")
    try library.setGoogleLink(renamed, link, adoptingTitle: adoptedTitle)

    let after = try library.read(renamed)
    #expect(after["title"] as? String == remote.title)
    #expect(after["markdown"] as? String == remote.markdown)
    let stored = try #require(library.googleLink(renamed))
    #expect(!stored.dirty)
    #expect(stored.pendingTitle == nil)
    #expect(stored.syncedTitle == remote.title)
    #expect(stored.revision == "v2")
}

@Test func googlePullPreservesTheDocumentTitleWhenTheTabTitleIsUnchanged() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Project/Notes")
    let remote = GoogleDocs.convert(documentTab([paragraph("Remote body", 1)]),
                                    tabID: "t.0", title: "Tab 1", document: "doc", children: [])
    var link = GoogleLink(document: "doc", tab: remote.id, revision: "v1", synced: "old body", dirty: true,
                          syncedTitle: remote.title)
    let adoptedTitle = link.recordPull(from: remote, revision: "v2")
    #expect(adoptedTitle == nil)
    try library.setGoogleLink(id, link, adoptingTitle: adoptedTitle)
    #expect(try library.title(id) == "Project/Notes")
}

@Test func googlePullPreservesARenameQueuedWhileFetchingTheRemoteVersion() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Local/Title")
    let remote = GoogleDocs.convert(documentTab([paragraph("Remote body", 1)]),
                                    tabID: "t.0", title: "Remote/Title", document: "doc", children: [])
    try library.setGoogleLink(id, GoogleLink(document: "doc", tab: remote.id, revision: "v1", synced: "old body",
                                             dirty: true, syncedTitle: "Original"))
    let titleBefore = try library.title(id)
    let pendingTitleBefore = library.googleLink(id)?.pendingTitle
    #expect(try library.rename(id, title: "Local:Title") == id)
    var link = try #require(library.googleLink(id))
    let titleNow = try library.title(id)
    let adoptedTitle = link.recordPull(from: remote, revision: "v2",
                                       preservingLocalTitle: titleNow != titleBefore || link.pendingTitle != pendingTitleBefore)
    #expect(adoptedTitle == nil)
    try library.setGoogleLink(id, link, adoptingTitle: adoptedTitle)
    #expect(try library.title(id) == "Local:Title")
    #expect(library.googleLink(id)?.pendingTitle == "Local:Title")
    #expect(library.googleLink(id)?.syncedTitle == "Remote/Title")
    #expect(library.googleLink(id)?.bodyDirty == false)
}

@Test func googlePullRestoresTheUnchangedRemoteTitleWhenALocalRenameWasQueued() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Remote/Title")
    let originalBody = DocBlocks.signature(DocBlocks.parse("Original body"))
    let remote = GoogleDocs.convert(documentTab([paragraph("Remote edit", 1)]),
                                    tabID: "t.0", title: "Remote/Title", document: "doc", children: [])
    try library.setGoogleLink(id, GoogleLink(document: "doc", tab: remote.id, revision: "v1", synced: originalBody,
                                             syncedTitle: remote.title))
    let renamed = try library.rename(id, title: "Local/Title")
    var link = try #require(library.googleLink(renamed))
    #expect(link.pendingTitle == "Local/Title")
    #expect(link.synced != remote.signature)
    #expect(!link.hasTitleConflict(remoteTitle: remote.title, revision: "v2"))
    let adoptedTitle = link.recordPull(from: remote, revision: "v2")
    try library.setGoogleLink(renamed, link, adoptingTitle: adoptedTitle)
    #expect(try library.title(renamed) == remote.title)
    #expect(library.googleLink(renamed)?.dirty == false)
}

private final class MockGoogle: @unchecked Sendable {
    let process = Process()
    let base: String

    init() async throws {
        let port = Int.random(in: 20000..<40000)
        base = "http://127.0.0.1:\(port)"
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/mock-google-docs.py")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path, "\(port)"]
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        for _ in 0..<100 {
            if (try? await URLSession.shared.data(from: URL(string: base + "/mock/log")!)) != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let scope = "https://www.googleapis.com/auth/documents https://www.googleapis.com/auth/drive.file"
        var auth = URLComponents(string: base + "/auth")!
        auth.queryItems = [URLQueryItem(name: "scope", value: scope), URLQueryItem(name: "code_challenge", value: "x"),
                           URLQueryItem(name: "code_challenge_method", value: "S256"),
                           URLQueryItem(name: "redirect_uri", value: "com.googleusercontent.apps.test:/oauth2redirect")]
        _ = try await URLSession.shared.data(from: auth.url!)
        var token = URLRequest(url: URL(string: base + "/token")!)
        token.httpMethod = "POST"
        token.httpBody = Data("grant_type=authorization_code&code=mock-code&code_verifier=v&client_id=c&redirect_uri=com.googleusercontent.apps.test%3A%2Foauth2redirect".utf8)
        _ = try await URLSession.shared.data(for: token)
    }

    deinit { process.terminate() }

    func call(_ path: String, _ body: [String: Any]? = nil) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: URL(string: base + path)!)
        request.setValue("Bearer mock-access-token", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    func document(_ id: String) async throws -> [String: Any] {
        try await call("/v1/documents/\(id)?includeTabsContent=true").1
    }

    /// Syncs `markdown` into the doc's tab and returns the number of requests it took.
    @discardableResult
    func sync(_ id: String, tab: String, _ markdown: String) async throws -> Int {
        let json = try await document(id)
        let body = try #require(GoogleDocs.tabJSON(json, id: tab)?["documentTab"] as? [String: Any])
        let blocks = DocBlocks.parse(markdown)
        let requests = GoogleDocsEdit(tab: body, tabID: tab, to: blocks).requests()
        if !requests.isEmpty {
            let (status, reply) = try await call("/v1/documents/\(id):batchUpdate",
                                                 ["requests": requests, "writeControl": ["requiredRevisionId": json["revisionId"] as Any]])
            #expect(status == 200, "\(reply)")
        }
        let after = try #require(GoogleDocs.tabJSON(try await document(id), id: tab)?["documentTab"] as? [String: Any])
        let got = DocBlocks.blocks(after).map(\.signature), want = blocks.map(\.signature)
        #expect(got == want, "\(got.difference(from: want))")
        return requests.count
    }
}

@Test func editsRoundTripThroughTheDocsAPI() async throws {
    let mock = try await MockGoogle()
    let id = try #require(try await mock.call("/v1/documents", ["title": "Plan"]).1["documentId"] as? String)
    try await mock.sync(id, tab: "t.0", sample)
    #expect(try await mock.sync(id, tab: "t.0", sample) == 0)

    let small = try await mock.sync(id, tab: "t.0", sample.replacingOccurrences(of: "Last line", with: "Last **bold** line"))
    #expect(small < 8)
    try await mock.sync(id, tab: "t.0", sample.replacingOccurrences(of: "- Two\n", with: "- Two\n- Three\n    - Deep\n"))
    try await mock.sync(id, tab: "t.0", "Intro\n\n" + sample.replacingOccurrences(of: "# Plan\n", with: "| a |\n| - |\n| b |\n"))
    try await mock.sync(id, tab: "t.0", "Only this\n\nand **that**")
    try await mock.sync(id, tab: "t.0", "| x | y |\n| - | - |\n| 1 | 2 |\n\nAfter")
    try await mock.sync(id, tab: "t.0", "Before\n\n| x | y |\n| - | - |\n| 1 | 2 |\n\nAfter")
    try await mock.sync(id, tab: "t.0", "")
}

@Test func importedCodeGroupsRoundTripThroughTheDocsAPI() async throws {
    let mock = try await MockGoogle()
    let id = "1MonospaceCodeBlocksFixture0123456789"
    let tab = "t.0"
    let doc = GoogleDocs.parse(try await mock.document(id))
    let markdown = try #require(doc.tabs.first?.markdown)
    #expect(try await mock.sync(id, tab: tab, markdown) == 0)
    let edited = markdown.replacingOccurrences(of: "  | Ada   | 100   |", with: "  | Ada   | 101   |")
    #expect(try await mock.sync(id, tab: tab, edited) > 0)
    #expect(GoogleDocs.parse(try await mock.document(id)).tabs.first?.markdown == edited)
}

@Test func entitiesAndMathRoundTripThroughTheDocsAPI() async throws {
    let mock = try await MockGoogle()
    let id = try #require(try await mock.call("/v1/documents", ["title": "Math"]).1["documentId"] as? String)
    let markdown = #"""
    # R&amp;D &lt;Review&gt; &#x1F680;

    🚀 Inline $x_1^2$ and $\relax 2 &amp; 3$. A literal \$x\$ and &amp;lt;.

    $$
    x &= 1
    y &= 2
    $$

    Normal text
    """#
    try await mock.sync(id, tab: "t.0", markdown)
    let doc = try await mock.document(id)
    let body = try #require(GoogleDocs.tabJSON(doc, id: "t.0")?["documentTab"] as? [String: Any])
    let paragraphs = ((body["body"] as? [String: Any])?["content"] as? [[String: Any]] ?? [])
        .compactMap { $0["paragraph"] as? [String: Any] }
    let centered = paragraphs.filter { ($0["paragraphStyle"] as? [String: Any])?["alignment"] as? String == "CENTER" }
    #expect(centered.count == 1)
    let equation = try #require(centered.first)
    let runs = try #require(equation["elements"] as? [[String: Any]])
    let run = try #require(runs.first?["textRun"] as? [String: Any])
    #expect(run["content"] as? String == "x &= 1\u{0b}y &= 2")
    let font = (run["textStyle"] as? [String: Any])?["weightedFontFamily"] as? [String: Any]
    #expect(font?["fontFamily"] as? String == DocBlocks.mathFont)

    let imported = try #require(GoogleDocs.parse(doc).tabs.first)
    #expect(imported.signature == DocBlocks.signature(DocBlocks.parse(markdown)))
    #expect(imported.markdown.contains("$x_1^2$"))
    #expect(imported.markdown.contains("$$\nx &= 1\ny &= 2\n$$"))
    #expect(try await mock.sync(id, tab: "t.0", imported.markdown) == 0)
}

@Test func tableMathPipesRoundTripThroughTheDocsAPI() async throws {
    let mock = try await MockGoogle()
    let id = try #require(try await mock.call("/v1/documents", ["title": "Table equations"]).1["documentId"] as? String)
    let markdown = #"""
    | Formula | Notes |
    | --- | --- |
    | $a\|b$ and $\left\\\|x\right\\\|$ | next cell |
    """#
    let expected = DocBlock.table([
        [[DocSpan("Formula")], [DocSpan("Notes")]],
        [[DocSpan("a|b", math: true), DocSpan(" and "), DocSpan(#"\left\|x\right\|"#, math: true)], [DocSpan("next cell")]],
    ])
    #expect(DocBlocks.parse(markdown) == [expected])
    try await mock.sync(id, tab: "t.0", markdown)
    let imported = try #require(GoogleDocs.parse(try await mock.document(id)).tabs.first)
    #expect(imported.markdown.contains(#"| $a\|b$ and $\left\\\|x\right\\\|$ | next cell |"#))
    #expect(DocBlocks.parse(imported.markdown) == [expected])
}

@Test func touchingInlineEquationsRoundTripThroughTheDocsAPI() async throws {
    let mock = try await MockGoogle()
    let id = try #require(try await mock.call("/v1/documents", ["title": "Touching equations"]).1["documentId"] as? String)
    let markdown = "Before $x$$y$$z$ after"
    let blocks = DocBlocks.parse(markdown)
    guard case let .paragraph(_, _, spans) = blocks.first else { Issue.record("Expected a paragraph"); return }
    #expect(spans.filter(\.math).map(\.text) == ["x", "y", "z"])
    try await mock.sync(id, tab: "t.0", markdown)
    let imported = try #require(GoogleDocs.parse(try await mock.document(id)).tabs.first)
    #expect(imported.markdown == markdown + "\n")
    #expect(try await mock.sync(id, tab: "t.0", imported.markdown) == 0)
}

@Test func linkAddedToDisplayEquationChangesTheSyncSignature() {
    func tab(linked: Bool) -> [String: Any] {
        var style: [String: Any] = ["weightedFontFamily": ["fontFamily": DocBlocks.mathFont]]
        if linked { style["link"] = ["url": "https://example.com/equation"] }
        let elements = [["textRun": ["content": "x^2\n", "textStyle": style]]]
        return ["body": ["content": [["paragraph": ["elements": elements, "paragraphStyle": ["alignment": "CENTER"]]]]]]
    }
    let synced = DocBlocks.signature(DocBlocks.parse("$$\nx^2\n$$"))
    #expect(DocBlocks.matchesSyncedSignature(synced, in: tab(linked: false)))
    #expect(!DocBlocks.matchesSyncedSignature(synced, in: tab(linked: true)))
}

@Test func touchingBoldEquationsRoundTripThroughTheDocsAPI() async throws {
    let mock = try await MockGoogle()
    let id = try #require(try await mock.call("/v1/documents", ["title": "Bold equations"]).1["documentId"] as? String)
    let markdown = "Before **$x$$y$** after"
    let blocks = DocBlocks.parse(markdown)
    guard case let .paragraph(_, _, spans) = blocks.first else { Issue.record("Expected a paragraph"); return }
    #expect(spans.filter { $0.math && $0.bold }.map(\.text) == ["x", "y"])
    try await mock.sync(id, tab: "t.0", markdown)
    let imported = try #require(GoogleDocs.parse(try await mock.document(id)).tabs.first)
    #expect(imported.markdown == markdown + "\n")
    #expect(try await mock.sync(id, tab: "t.0", imported.markdown) == 0)
}

@Test func remoteCodeIndentationChangesTheSyncSignature() {
    func tab(indent: String) -> [String: Any] {
        let style = ["weightedFontFamily": ["fontFamily": "Roboto Mono"]]
        let body = ["content": [["paragraph": ["elements": [
            ["textRun": ["content": indent + "if ready:\u{0b}    run()\n", "textStyle": style]],
        ]]]]]
        return ["body": body]
    }

    let synced = DocBlocks.signature(DocBlocks.parse("```\nif ready:\n    run()\n```"))
    #expect(DocBlocks.matchesSyncedSignature(synced, in: tab(indent: "")))
    #expect(!DocBlocks.matchesSyncedSignature(synced, in: tab(indent: "  ")))
}

@Test func staleRevisionsAreRejected() async throws {
    let mock = try await MockGoogle()
    let id = try #require(try await mock.call("/v1/documents", ["title": "Plan"]).1["documentId"] as? String)
    let revision = try await mock.document(id)["revisionId"] as Any
    try await mock.sync(id, tab: "t.0", "Hello")
    let insert: [String: Any] = ["insertText": ["location": ["index": 1, "tabId": "t.0"], "text": "x"]]
    let (status, _) = try await mock.call("/v1/documents/\(id):batchUpdate", ["requests": [insert], "writeControl": ["requiredRevisionId": revision]])
    #expect(status == 400)
}
