import Foundation
import Testing
@testable import ErnestCore

@Test func imageExamplesAreNotMigratedInsideMarkdownCode() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let source = "data:image/png;base64,AA=="
    let malformed = "data:image/png;base64,A"
    let examples = "Example: ``![inline](\(source))``\n\n~~~markdown\n![fenced](\(source))\n~~~~\n\n![broken](\(malformed))\n\n"
    let page = try library.create(markdown: examples + "![actual](\(source))")
    let body = try library.markdown(page)
    #expect(body.hasPrefix(examples))
    #expect(body.hasSuffix(".png)"))
}

@Test func importingMarkdownCopiesAssetsAndExportsWithMissingAssets() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = try Library(root: root.appendingPathComponent("source"))
    let destination = try Library(root: root.appendingPathComponent("destination"))
    let parent = try source.create(title: "Parent")
    let sourcePage = try source.create(title: "Draft", parent: parent)
    let png = Data([0x89, 0x50, 0x4E, 0x47])
    let reference = try source.storeImage(ImageAsset(data: png, type: "image/png"), for: sourcePage)
    let missing = ".assets/" + String(repeating: "f", count: 64) + ".png"
    let sourceFile = try source.url(sourcePage)
    try Data("![present](\(reference))\n![missing](../\(missing))".utf8).write(to: sourceFile)

    let page = try destination.create(title: "Draft", markdown: String(contentsOf: sourceFile, encoding: .utf8),
                                      sourceDirectory: sourceFile.deletingLastPathComponent())
    let imported = try destination.markdown(page)
    let local = String(reference.dropFirst(3))
    #expect(imported == "![present](\(local))\n![missing](\(missing))")
    #expect(try destination.localImage(local)?.data == png)
    #expect(destination.portableMarkdown(imported) ==
        "![present](data:image/png;base64,\(png.base64EncodedString()))\n![missing](\(missing))")
}

@Test func legacyPageAndHistoryMigrateTogether() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let parent = try library.create(title: "Parent")
    let id = try library.create(title: "Draft", parent: parent)
    let file = try library.url(id)
    let sidecar = file.deletingLastPathComponent().appendingPathComponent(".Draft.md.ernest.json")
    let bytes = Data(repeating: 0x89, count: 400_000)
    let source = "data:image/png;base64," + bytes.base64EncodedString()
    let body = "Draft\n\n![diagram](\(source))\n"
    try Data(body.utf8).write(to: file)
    let prior = ["text": "Prior\n\n![diagram](\(source))\n"]
    try JSONSerialization.data(withJSONObject: ["undo": Array(repeating: prior, count: 13), "historyVersion": 1, "todo": true]).write(to: sidecar)

    let migrated = try library.read(id)
    let markdown = try #require(migrated["markdown"] as? String)
    let reference = try markdown[#require(ImageAsset.markdownReferences(in: markdown).first).range]
    #expect(reference.hasPrefix("../.assets/"))
    #expect(try library.localImage(String(reference))?.data == bytes)
    #expect(library.portableMarkdown(markdown) == body)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".assets").path).count == 1)
    #expect(try Data(contentsOf: sidecar).count < 1_024)
    #expect((migrated["undo"] as? [[String: String]])?.first?["text"] == "Prior\n\n![diagram](\(reference))\n")
    #expect((migrated["undo"] as? [[String: String]])?.count == 1)
    #expect(migrated["todo"] as? Bool == true)
    #expect(try library.read(id)["revision"] as? String == migrated["revision"] as? String)
    let revision = try #require(migrated["revision"] as? String)
    let saved = try library.save(id, markdown: markdown + "\nAn edit", previous: nil, sidecars: [:], expectedRevision: revision)
    #expect(saved["conflictCopy"] == nil)
    #expect(try library.read(id)["revision"] as? String == saved["revision"] as? String)
}

@Test func searchIndexesImageLabelsButNotTargets() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Search Test")
    let file = try library.url(id)
    let slug = String(repeating: "zzzzqv", count: 70_000)
    try Data("""
    ![Needle caption](data:image/jpeg;base64,\(slug))
    ![Second needle](https://example.com/file(image).png "hosted")
    # Needle heading data:text/plain;base64,\(slug)
    - [ ] Needle task data:image/png;base64,\(slug)
    """.utf8).write(to: file)
    let db = root.appendingPathComponent(".search.sqlite")
    let index = try SearchIndex(at: db)
    index.rebuild(library)
    let results = index.search("needle", hint: nil)
    #expect(Set(results.map(\.passage)) == ["Needle caption", "Second needle", "Needle heading", "Needle task"])
    #expect(try Data(contentsOf: db).count < 100_000)
    #expect(try Data(contentsOf: file).count > 1_000_000)
}

@Test func searchOmitsEditorAlignmentMetadata() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try Library(root: root)
    let id = try library.create(title: "Search Test")
    let markdown = """
    # Needle title<!-- ernest:align right -->
    ![Needle caption](https://example.com/chart.png)<!-- ernest:image center 200 -->
    """
    try Data(markdown.utf8).write(to: try library.url(id))
    let index = try SearchIndex(at: root.appendingPathComponent(".search.sqlite"))
    index.rebuild(library)
    #expect(Set(index.search("needle", hint: nil).map(\.passage)) == ["Needle title", "Needle caption"])
}
