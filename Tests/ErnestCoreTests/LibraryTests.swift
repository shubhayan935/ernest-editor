import Darwin
import Foundation
import Testing
@testable import ErnestCore

@Test func displayTitlesUseSidecarsAndKeepFilePathsUnique() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let title = #"A/B: C\D"#
    let page = try library.create(title: title, markdown: "Original")
    let collision = try library.create(title: "A B  C D")
    #expect(page == "A B  C D.md")
    #expect(collision == "A B  C D 2.md")
    let sidecar = try library.url(page).deletingLastPathComponent().appendingPathComponent(".A B  C D.md.ernest.json")
    let metadata = try JSONSerialization.jsonObject(with: Data(contentsOf: sidecar)) as? [String: String]
    #expect(metadata?["title"] == title)
    try library.save(page, markdown: "Updated", previous: "Original", sidecars: [:])
    let reopened = try Library(root: root)
    #expect(try reopened.read(page)["title"] as? String == title)
    #expect(try reopened.title(collision) == "A B  C D")
    #expect(reopened.pages().first { $0.id == page }?.title == title)

    let legacy = try reopened.url("Legacy.md")
    try Data().write(to: legacy)
    #expect(try reopened.read("Legacy.md")["title"] as? String == "Legacy")
    #expect(reopened.pages().first { $0.id == "Legacy.md" }?.title == "Legacy")
    _ = try reopened.create()
    #expect(try reopened.title(reopened.create()) == "Untitled 2")
}

@Test func titleHistoryRestoresBothDisplayNamesAndPaths() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let page = try library.create(title: "A/B")
    let child = try library.create(title: "C/D", parent: page)
    try library.setTodo(page, true)
    #expect(try library.rename(page, title: "A:B") == page)
    #expect(try library.title(page) == "A:B")
    #expect(try library.rename(page, to: page, title: "A/B") == page)
    #expect(try library.title(page) == "A/B")
    #expect(try library.rename(page, to: page, title: "A:B") == page)
    #expect(try library.title(page) == "A:B")
    let moved = try library.rename(page, title: #"X\Y"#)
    #expect(moved == "X Y.md")
    #expect(try library.title(moved) == #"X\Y"#)
    #expect(try library.title("X Y/C D.md") == "C/D")
    #expect(try library.rename(moved, to: page, title: "A:B") == page)
    #expect(try library.title(page) == "A:B")
    #expect(try library.title(child) == "C/D")
    #expect(try library.isTodo(page))
}

@Test func searchIndexesTheDisplayTitleAfterAnInPlaceRename() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let page = try library.create(title: "Orchard/Pear")
    let index = try SearchIndex(at: root.appendingPathComponent("search.sqlite"))
    index.rebuild(library)
    #expect(index.search("Orchard", hint: nil).contains { $0.page == page && $0.title == "Orchard/Pear" })
    #expect(try library.rename(page, title: "Orchard:Pear") == page)
    index.rebuild(library)
    #expect(index.search("Orchard", hint: nil).contains { $0.page == page && $0.title == "Orchard:Pear" })
}

@Test func historyOnlyCollapsesAdjacentDuplicatesWithinEachStack() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let page = try library.create(markdown: "B")
    let a = ["text": "A"]
    let b = ["text": "B"]
    try library.save(page, markdown: "B", previous: nil,
                     sidecars: ["undo": [a, b, b, a], "redo": [a, a]])
    let reopened = try library.read(page)
    #expect(reopened["undo"] as? [[String: String]] == [a, b, a])
    #expect(reopened["redo"] as? [[String: String]] == [a])
}

@Test func editsToAnExternallyMovedPageAreRecovered() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Draft", markdown: "Original")
    let revision = try #require(try library.read(id)["revision"] as? String)
    let moved = try library.rename(id, title: "Moved")
    let comments = [["text": "Local comment"]]
    let result = try library.save(id, markdown: "Unsaved text", previous: nil,
                                  sidecars: ["comments": comments], expectedRevision: revision)
    let recovered = try #require(result["recoveredPage"] as? String)
    #expect(try library.read(recovered)["markdown"] as? String == "Unsaved text")
    #expect(try library.read(recovered)["comments"] as? [[String: String]] == comments)
    #expect(try library.read(moved)["markdown"] as? String == "Original")
}

@Test func aSidecarOnlyConflictKeepsBothVersions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(markdown: "Draft")
    let before = try #require(try library.read(id)["revision"] as? String)
    let comments = [["text": "Restored from disk"]]
    let marks = [["from": 1, "to": 3]]
    let canvas = UUID().uuidString
    try library.save(id, markdown: "Draft", previous: "Draft", sidecars: [
        "comments": comments, "marks": marks, "canvases": [canvas: ["nodes": [], "edges": []]],
    ])
    try library.setGoogleLink(id, GoogleLink(document: "doc", tab: "t.0", revision: "rev-1", synced: "", dirty: true))
    let result = try library.save(id, markdown: "My draft", previous: nil, sidecars: [
        "comments": [], "marks": [], "canvases": [:],
    ], expectedRevision: before)
    let copy = try #require(result["conflictCopy"] as? String)
    #expect(library.googleLink(copy) == nil)
    #expect(library.googleLink(id)?.document == "doc")
    let disk = try library.read(copy)
    #expect(disk["markdown"] as? String == "Draft")
    #expect(disk["comments"] as? [[String: String]] == comments)
    #expect(disk["marks"] as? [[String: Int]] == marks)
    #expect((disk["canvases"] as? [String: Any])?[canvas] != nil)
    let saved = try library.read(id)
    #expect(saved["markdown"] as? String == "My draft")
    #expect(saved["revision"] as? String == result["revision"] as? String)
    let next = try library.save(id, markdown: "My draft continues", previous: nil, sidecars: [:],
                                expectedRevision: result["revision"] as? String)
    #expect(next["conflictCopy"] == nil)
}

@Test func aMarkdownConflictPreservesTheDiskCopyAndAcceptsFurtherEdits() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(markdown: "Draft")
    let before = try #require(try library.read(id)["revision"] as? String)
    try Data("External version".utf8).write(to: library.url(id), options: .atomic)
    let result = try library.save(id, markdown: "My edit", previous: nil, sidecars: [:], expectedRevision: before)
    let copy = try #require(result["conflictCopy"] as? String)
    #expect(try library.read(copy)["markdown"] as? String == "External version")
    #expect(try library.read(id)["markdown"] as? String == "My edit")
    let refreshed = try #require(try library.read(id)["revision"] as? String)
    let next = try library.save(id, markdown: "My next edit", previous: nil, sidecars: [:], expectedRevision: refreshed)
    #expect(next["conflictCopy"] == nil)
    #expect(try library.read(id)["markdown"] as? String == "My next edit")
}

@Test func savesPreserveOmittedAnnotationsAndPersistExplicitChanges() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(markdown: "Draft")
    let comments = [["id": "new-thread", "text": "Keep this"]]
    let marks: [[String: Any]] = [["type": "comment", "from": 1, "to": 6]]
    try library.save(id, markdown: "Draft", previous: "Draft", sidecars: [
        "comments": comments, "marks": marks,
    ])
    try library.save(id, markdown: "Draft continued", previous: "Draft", sidecars: [:])
    #expect(try library.read(id)["comments"] as? [[String: String]] == comments)
    #expect((try library.read(id)["marks"] as? [[String: Any]])?.first?["from"] as? Int == 1)
    #expect(try library.read(id)["markdown"] as? String == "Draft continued")
    try library.save(id, markdown: "Draft saved again", previous: "Draft continued", sidecars: [
        "comments": [], "marks": [],
    ])
    #expect((try library.read(id)["comments"] as? [[String: String]])?.isEmpty == true)
    #expect((try library.read(id)["marks"] as? [[String: Any]])?.isEmpty == true)
    #expect(try library.read(id)["markdown"] as? String == "Draft saved again")
}

@Test func outlineRoundTripsInPageSidecarAndChangesRevision() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(markdown: "Draft")
    let initial = try library.read(id)
    #expect(initial["outline"] == nil)
    let outline = [["id": UUID().uuidString, "text": "Open with an example"]]
    let saved = try library.save(id, markdown: "Draft", previous: "Draft", sidecars: ["outline": outline])
    #expect(saved["revision"] as? String != initial["revision"] as? String)
    let reopened = try Library(root: root).read(id)
    #expect(reopened["outline"] as? [[String: String]] == outline)
    #expect(reopened["revision"] as? String == saved["revision"] as? String)
    try library.save(id, markdown: "Draft", previous: "Draft", sidecars: ["outline": []])
    #expect((try library.read(id)["outline"] as? [[String: String]])?.isEmpty == true)
}

@Test func pagesStayMarkdownAndMoveWithSidecars() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Draft")
    let child = try library.create(title: "Child", parent: id, markdown: "Nested")
    let canvas = UUID().uuidString
    let original = "- [ ] Edit draft\n\n**My words**"
    try library.save(id, markdown: original, previous: "", sidecars: [
        "comments": [["text": "Revise this"]],
        "canvases": [canvas: ["nodes": []]],
        "undo": [["text": ""]],
    ])
    #expect(try String(contentsOf: library.url(id), encoding: .utf8) == original
            + "\n\n<!-- ernest: sidecar=\".Draft.md.ernest.json\" canvases=\".Draft.md.canvas-\(canvas).json\" guide=\"AGENTS.md\" -->\n")
    let renamed = try library.rename(id, title: "Essay")
    #expect(try String(contentsOf: library.url(renamed), encoding: .utf8) == original
            + "\n\n<!-- ernest: sidecar=\".Essay.md.ernest.json\" canvases=\".Essay.md.canvas-\(canvas).json\" guide=\"AGENTS.md\" -->\n")
    #expect(!library.pages().contains { $0.id == child })
    #expect(library.pages().contains { $0.id == "Essay/Child.md" })
    let deleted = try #require(try library.remove(renamed))
    let originalPaths = ["Essay.md", ".Essay.md.ernest.json", "Essay", ".Essay.md.canvas-\(canvas).json"]
    defer { try? FileManager.default.removeItem(at: deleted) }
    #expect(deleted.lastPathComponent.hasPrefix("Essay"))
    #expect(!deleted.path.hasPrefix(library.root.path + "/"))
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: deleted.path)) == Set(originalPaths))
    #expect(library.pages().isEmpty)
    for path in originalPaths {
        try FileManager.default.moveItem(at: deleted.appendingPathComponent(path), to: library.root.appendingPathComponent(path))
    }
    let restored = renamed
    #expect(try library.read("Essay/Child.md")["markdown"] as? String == "Nested")
    let document = try library.read(restored)
    #expect(document["markdown"] as? String == original)
    #expect((document["canvases"] as? [String: Any])?[canvas] != nil)
    #expect((document["comments"] as? [[String: String]])?.first?["text"] == "Revise this")
    try library.checkTask(restored, line: 0)
    #expect((try library.read(restored)["markdown"] as? String)?.hasPrefix("- [x]") == true)
    #expect(throws: LibraryError.conflict) {
        try library.save(restored, markdown: "Conflicting copy", previous: original, sidecars: [:])
    }
}

@Test func pageHistoryRestoresExactPathsWithoutReplacingExistingPages() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let page = try library.create(title: "Draft", markdown: "Text")
    try library.setTodo(page, true)
    _ = try library.create(title: "Child", parent: page, markdown: "Nested")
    let renamed = try library.rename(page, title: "Essay")
    let collision = try library.create(title: "Draft", markdown: "New draft")
    #expect(throws: LibraryError.occupiedPage) { try library.rename(renamed, to: page) }
    _ = try library.rename(collision, title: "Other draft")
    #expect(try library.rename(renamed, to: page) == page)
    let trashed = try #require(try library.remove(page))
    defer { try? FileManager.default.removeItem(at: trashed) }
    let replacement = try library.create(title: "Draft", markdown: "Replacement")
    #expect(throws: LibraryError.occupiedPage) { try library.restore(page, fromTrash: trashed) }
    #expect(try library.markdown(replacement) == "Replacement")
    _ = try library.rename(replacement, title: "Replacement")
    try library.restore(page, fromTrash: trashed)
    #expect(try library.markdown(page) == "Text")
    #expect(try library.markdown("Draft/Child.md") == "Nested")
    #expect(try library.isTodo(page))
    #expect(!FileManager.default.fileExists(atPath: trashed.path))
}

@Test func renameCanBeUndoneAfterCanvasRemoval() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let page = try library.create(title: "Draft")
    let canvas = UUID().uuidString
    let markdown = "<!-- ernest:canvas \(canvas) -->"
    try library.save(page, markdown: markdown, previous: "", sidecars: ["canvases": [canvas: ["nodes": []]]])
    try library.save(page, markdown: "", previous: markdown, sidecars: ["canvases": [:]])
    #expect(try String(contentsOf: library.url(page), encoding: .utf8)
            == "<!-- ernest: sidecar=\".Draft.md.ernest.json\" guide=\"AGENTS.md\" -->\n")
    let renamed = try library.rename(page, title: "Essay")
    #expect(try library.rename(renamed, to: page) == page)
    #expect(try library.markdown(page).isEmpty)
}

@Test func agentGuideIsManagedAndNeverAUserPage() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let library = try Library(root: root)
    let guide = library.root.appendingPathComponent("AGENTS.md")

    let page = try library.create(title: "AGENTS")
    #expect(page == "AGENTS 2.md")
    try library.syncAgentGuide()
    let contents = try String(contentsOf: guide, encoding: .utf8)
    #expect(contents.contains("canvasIDs"))
    #expect(contents.contains(".assets/<hash>.<ext>"))
    #expect(contents.contains(".search.sqlite"))
    #expect(throws: LibraryError.invalidPage) { try library.url("AGENTS.md") }
    #expect(throws: LibraryError.invalidPage) { try library.rename(page, to: "agents.MD") }
    #expect(library.pages().map(\.id) == [page])
    let index = try SearchIndex(at: library.root.appendingPathComponent(".search.sqlite"))
    #expect(Set(index.rebuild(library).keys) == [page])

    let child = try library.create(title: "AGENTS", parent: page)
    #expect(child == "AGENTS 2/AGENTS.md")
    #expect(library.pages().contains { $0.id == child })
    try Data("# Ernest library\nPrevious guide".utf8).write(to: guide)
    try library.syncAgentGuide()
    #expect(try String(contentsOf: guide, encoding: .utf8) == contents)
    #expect(Set(library.pages().map(\.id)) == [page, child])
}

@Test(arguments: [false, true])
func agentGuideBackfillPreservesAnExistingUserPage(withSidecars: Bool) throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let library = try Library(root: root)
    let guide = library.root.appendingPathComponent("AGENTS.md")
    let subpages = guide.deletingPathExtension()
    let body = withSidecars ? "# Ernest library\nMy own notes" : "# My own notes"
    let canvas = UUID().uuidString
    try Data(body.utf8).write(to: guide)
    if withSidecars {
        let metadata: [String: Any] = ["title": "My notes", "canvasIDs": [canvas]]
        try JSONSerialization.data(withJSONObject: metadata)
            .write(to: library.root.appendingPathComponent(".AGENTS.md.ernest.json"))
        try Data(#"{"nodes":[]}"#.utf8)
            .write(to: library.root.appendingPathComponent(".AGENTS.md.canvas-\(canvas).json"))
        try fm.createDirectory(at: subpages, withIntermediateDirectories: false)
        try Data("Child notes".utf8).write(to: subpages.appendingPathComponent("Child.md"))
    }

    try library.syncAgentGuide()
    try library.syncAgentGuide()
    let page = "AGENTS 2.md"
    #expect(try String(contentsOf: guide, encoding: .utf8).contains("Ernest manages both"))
    #expect(try library.markdown(page) == body)
    let canvases = withSidecars ? " canvases=\".AGENTS 2.md.canvas-\(canvas).json\"" : ""
    #expect(try String(contentsOf: library.url(page), encoding: .utf8) == body
            + "\n\n<!-- ernest: sidecar=\".AGENTS 2.md.ernest.json\"\(canvases) guide=\"AGENTS.md\" -->\n")
    if withSidecars {
        let document = try library.read(page)
        #expect(document["title"] as? String == "My notes")
        #expect((document["canvases"] as? [String: Any])?[canvas] != nil)
        #expect(try library.markdown("AGENTS 2/Child.md") == "Child notes")
        #expect(try String(contentsOf: library.url("AGENTS 2/Child.md"), encoding: .utf8)
                .hasSuffix("<!-- ernest: sidecar=\".Child.md.ernest.json\" guide=\"../AGENTS.md\" -->\n"))
        #expect(!fm.fileExists(atPath: subpages.path))
    }
}

@Test func referencesStayOnDiskWithoutChangingEditorMarkdownOrRevisions() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let library = try Library(root: root)
    let parent = try library.create(title: "Parent")
    let child = try library.create(title: "Child", parent: parent)
    let body = "<!-- My note -->\n\n- [ ] A task\n"
    let page = try library.create(title: "Grandchild", parent: child, markdown: body)
    let file = try library.url(page)
    let footer = "<!-- ernest: sidecar=\".Grandchild.md.ernest.json\" guide=\"../../AGENTS.md\" -->\n"
    #expect(try String(contentsOf: file, encoding: .utf8) == body + "\n\n" + footer)
    let document = try library.read(page)
    #expect(document["markdown"] as? String == body)
    #expect(try library.indexDocument(page)["markdown"] as? String == body)
    #expect(try library.markdown(page) == body)
    #expect(library.portableMarkdown(body + "\n\n" + footer) == body)

    let next = body + "\nFurther text"
    let saved = try library.save(page, markdown: next, previous: body, sidecars: [:])
    let revision = try #require(saved["revision"] as? String)
    #expect(try library.read(page)["revision"] as? String == revision)
    let canvas = UUID().uuidString
    let canvasFooter = "<!-- ernest: sidecar=\".Grandchild.md.ernest.json\" "
        + "canvases=\".Grandchild.md.canvas-\(canvas).json\" guide=\"../../AGENTS.md\" -->\n"
    let withCanvas = try library.save(page, markdown: next, previous: nil,
                                      sidecars: ["canvases": [canvas: ["nodes": []]]], expectedRevision: revision)
    #expect(withCanvas["conflictCopy"] == nil)
    #expect(try library.read(page)["revision"] as? String == withCanvas["revision"] as? String)
    #expect(try String(contentsOf: file, encoding: .utf8) == next + "\n\n" + canvasFooter)
    try library.checkTask(page, line: 2)
    #expect(try String(contentsOf: file, encoding: .utf8)
            == next.replacingOccurrences(of: "[ ]", with: "[x]") + "\n\n" + canvasFooter)
}

@Test func agentReferenceBackfillPreservesMarkdownRevisionsAndModificationDates() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let library = try Library(root: root)
    let parent = try library.create(title: "Parent")
    let child = try library.create(title: "Child", parent: parent)
    let feedback = try library.feedback("A note", page: parent, version: "test")
    let feedbackFile = try library.url("feedback/\(feedback).md")
    let malformed = try library.url("Bad encoding.md")
    let parentFile = try library.url(parent)
    let childFile = try library.url(child)
    let parentBody = "# Legacy\r\n\r\nLast line\r"
    let childBody = "<!-- Keep me -->"
    try Data(parentBody.utf8).write(to: parentFile)
    try Data((childBody + "\n\n<!-- ernest: sidecar=\".Old.md.ernest.json\" guide=\"AGENTS.md\" -->\n").utf8)
        .write(to: childFile)
    let badBytes = Data([0xFF, 0xFE])
    try badBytes.write(to: malformed)
    let note = try Data(contentsOf: feedbackFile)
    let timestamp = timespec(tv_sec: 1_600_000_000, tv_nsec: 123_456_789)
    for file in [parentFile, childFile, feedbackFile, malformed] {
        try #require(utimensat(AT_FDCWD, file.path, [timestamp, timestamp], 0) == 0)
    }
    let parentRevision = try library.read(parent)["revision"] as? String
    let childRevision = try library.read(child)["revision"] as? String

    try library.syncAgentGuide()
    #expect(try library.markdown(parent) == parentBody)
    #expect(try library.read(parent)["revision"] as? String == parentRevision)
    #expect(try library.read(child)["revision"] as? String == childRevision)
    #expect(try String(contentsOf: childFile, encoding: .utf8) == childBody
            + "\n\n<!-- ernest: sidecar=\".Child.md.ernest.json\" guide=\"../AGENTS.md\" -->\n")
    let parentWithReference = try Data(contentsOf: parentFile)
    #expect(String(decoding: parentWithReference, as: UTF8.self).hasSuffix(
        "<!-- ernest: sidecar=\".Parent.md.ernest.json\" guide=\"AGENTS.md\" -->\n"))
    #expect(try Data(contentsOf: feedbackFile) == note)
    #expect(try Data(contentsOf: malformed) == badBytes)
    let guide = library.root.appendingPathComponent("AGENTS.md")
    try #require(utimensat(AT_FDCWD, guide.path, [timestamp, timestamp], 0) == 0)
    try library.syncAgentGuide()
    #expect(try Data(contentsOf: parentFile) == parentWithReference)
    for file in [parentFile, childFile, feedbackFile, malformed, guide] {
        var after = stat()
        try #require(stat(file.path, &after) == 0)
        #expect(after.st_mtimespec.tv_sec == timestamp.tv_sec)
        #expect(after.st_mtimespec.tv_nsec == timestamp.tv_nsec)
    }
}

@Test func renameMovesCanvasFilesAfterAnExternalCaseOnlyRename() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let library = try Library(root: root)
    guard try library.root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == false
    else { return }
    let page = try library.create(title: "Draft")
    let canvas = UUID().uuidString
    let markdown = "<!-- ernest:canvas \(canvas) -->"
    try library.save(page, markdown: markdown, previous: "", sidecars: ["canvases": [canvas: ["nodes": []]]])
    let temporary = root.appendingPathComponent("temporary")
    try fm.moveItem(at: library.url(page), to: temporary)
    try fm.moveItem(at: temporary, to: library.url("draft.md"))
    let displayed = try #require(library.pages().first?.id)
    #expect(displayed == "draft.md")
    #expect((try library.read(displayed)["canvases"] as? [String: Any])?[canvas] != nil)
    let renamed = try library.rename(displayed, title: "Essay")
    #expect((try library.read(renamed)["canvases"] as? [String: Any])?[canvas] != nil)
    #expect(try library.rename(renamed, to: displayed) == displayed)
}

@Test func searchReindexesARestoredPageWithAnUnchangedModificationDate() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Orchard", markdown: "Apple and pear")
    let index = try SearchIndex(at: root.appendingPathComponent(".search.sqlite"))
    var indexedAt: [String: Date] = [:]
    index.updateChangedPages(library.pages(), library: library, indexedAt: &indexedAt)
    let originalDate = try #require(indexedAt[id])
    let deleted = try #require(try library.remove(id))
    defer { try? FileManager.default.removeItem(at: deleted) }
    index.rebuild(library)
    #expect(index.search("", hint: nil).isEmpty)
    try FileManager.default.moveItem(at: deleted.appendingPathComponent(id), to: library.url(id))
    #expect(library.pages().first?.edited == originalDate)
    index.updateChangedPages(library.pages(), library: library, indexedAt: &indexedAt)
    #expect(index.search("", hint: nil).map(\.page) == [id])
}

@Test func hintsPrioritizeWithoutFilteringLexicalResults() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    _ = try library.create(title: "Orchard", markdown: "Apple and pear")
    let id = try library.create(title: "Draft")
    try library.save(id, markdown: "Chapter text", previous: "", sidecars: ["comments": [["text": "Add an apple"]]])
    let index = try SearchIndex(at: root.appendingPathComponent(".search.sqlite"))
    index.rebuild(library)
    var hint = parseHint("discussion")
    hint.filter = HintFilter(kinds: ["comment"], author: "none", todo_state: "any")
    let results = index.search("apple", hint: hint)
    #expect(results.first?.kind == "comment")
    #expect(results.contains { $0.title == "Orchard" && $0.kind == "passage" })
}

@Test func datesAreParsedBeforeContentHints() throws {
    let format = ISO8601DateFormatter()
    let date = try #require(format.date(from: "2026-12-09T22:00:00Z"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    let hint = parseHint("comments created last week", now: date, calendar: calendar)
    #expect(hint.remainder == "comments")
    #expect(hint.range?.field == "created")
    #expect(hint.range?.start == format.date(from: "2026-11-30T00:00:00Z"))
    #expect(hint.range?.end == format.date(from: "2026-12-07T00:00:00Z"))
}

@Test func passageIndexOmitsEmptyMarkdownBlocksAndDecodesEntities() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    try library.create(title: "Draft", markdown: "&nbsp;\n&#160;\n&#xA0;\n---\nTea &amp; toast")
    let index = try SearchIndex(at: root.appendingPathComponent(".search.sqlite"))
    index.rebuild(library)
    let hits = index.search("", hint: parseHint("last week"))
    #expect(hits.filter { $0.kind == "passage" }.map(\.passage) == ["Tea & toast"])
}

@Test func searchIndexesMultilineHeadingsAsReadablePassages() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    try library.create(title: "Draft", markdown: "## **First line**<br>Second line<br><!-- ernest:align center -->")
    let index = try SearchIndex(at: root.appendingPathComponent(".search.sqlite"))
    index.rebuild(library)
    let headings = index.search("Second", hint: nil).filter { $0.kind == "heading" }
    #expect(headings.map(\.passage) == ["First line Second line"])
}
