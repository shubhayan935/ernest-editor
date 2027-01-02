import Foundation
import Darwin
import CryptoKit

public struct Page: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let edited: Date
    public let created: Date
    public let todo: Bool
}

/// Where a page lives in Google Docs and what it looked like when it last synced.
public struct GoogleLink: Equatable, Sendable {
    public var document: String
    public var tab: String
    public var revision: String
    public var synced: String
    public var bodyDirty: Bool
    public var pendingTitle: String?
    public var syncedTitle: String?
    public var dirty: Bool { bodyDirty || pendingTitle != nil }

    public init(document: String, tab: String, revision: String, synced: String, dirty: Bool = false, syncedTitle: String? = nil) {
        self.document = document
        self.tab = tab
        self.revision = revision
        self.synced = synced
        self.bodyDirty = dirty
        self.syncedTitle = syncedTitle
    }

    init?(_ value: Any?) {
        guard let value = value as? [String: Any], let document = value["document"] as? String else { return nil }
        self.init(document: document, tab: value["tab"] as? String ?? "", revision: value["revision"] as? String ?? "",
                  synced: value["synced"] as? String ?? "", dirty: value["dirty"] as? Bool ?? false,
                  syncedTitle: value["syncedTitle"] as? String)
        pendingTitle = value["pendingTitle"] as? String
        bodyDirty = value["bodyDirty"] as? Bool ?? (dirty && pendingTitle == nil)
    }

    var json: [String: Any] {
        var value: [String: Any] = ["document": document, "tab": tab, "revision": revision, "synced": synced, "dirty": dirty]
        value["bodyDirty"] = bodyDirty
        value["pendingTitle"] = pendingTitle
        value["syncedTitle"] = syncedTitle
        return value
    }

    public func needsBodyPush(signature: String, overwrite: Bool) -> Bool {
        (bodyDirty && signature != synced) || (overwrite && (bodyDirty || pendingTitle == nil))
    }

    public func hasTitleConflict(remoteTitle: String, revision remoteRevision: String) -> Bool {
        guard let pendingTitle, remoteTitle != pendingTitle else { return false }
        return syncedTitle.map { remoteTitle != $0 } ?? (remoteRevision != revision)
    }

    public mutating func recordPull(from tab: GoogleDocTab, revision: String, preservingLocalTitle: Bool = false) -> String? {
        let adoptTitle = !preservingLocalTitle && (pendingTitle != nil || syncedTitle.map { $0 != tab.title } == true)
        self.revision = revision
        synced = tab.signature
        syncedTitle = tab.title
        if !preservingLocalTitle { pendingTitle = nil }
        bodyDirty = false
        return adoptTitle ? tab.title : nil
    }
}

public enum LibraryError: LocalizedError {
    case invalidPage, conflict, occupiedPage
    public var errorDescription: String? {
        switch self {
        case .invalidPage: "This page is no longer available."
        case .conflict: "The page changed on disk. Reopen it before saving."
        case .occupiedPage: "A page already uses that location. Move it before undoing this change."
        }
    }
}

public struct Library {
    public let root: URL
    private let fm = FileManager.default
    private static let guideName = "AGENTS.md"
    private static let agentGuide = """
    # Ernest library

    - Pages are standard Markdown (`.md`). Subpages of `Page.md` live in the neighboring `Page/` directory.
    - Page metadata lives in `.<filename>.ernest.json` (e.g. `.Page.md.ernest.json`), if present.
      It may contain `title`, `todo`, `comments`, `marks`, `outline`, `canvasIDs`, and `googleDoc`.
    - Canvas data lives next to its page in `.<filename>.canvas-<uuid>.json`. Use the page's
      `canvasIDs` to identify active canvases.
    - Images live in `.assets/<hash>.<ext>` at the library root. Keep their relative Markdown image paths intact.
    - Each page ends with an Ernest HTML comment linking to its sidecar, any canvases, and this guide.
      Edit the Markdown above it and leave the comment at the end; Ernest keeps it up to date.

    Prefer editing the Markdown over changing Ernest's JSON files. Do not edit `.search.sqlite`
    or this `AGENTS.md`; Ernest manages both. The `feedback/` folder holds app feedback, not pages.

    """
    private static let agentReference = try! NSRegularExpression(
        pattern: #"(?:(?:\r?\n){1,2}|\A)<!-- ernest: sidecar="[^"\r\n]*"(?: canvases="[^"\r\n]*")? guide="[^"\r\n]*" -->[ \t\r\n]*\z"#)

    public init(root: URL) throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard let canonical = realpath(root.path, nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(canonical) }
        self.root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
    }

    public func url(_ id: String) throws -> URL {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        guard !isAgentGuide(id), id.lowercased().hasSuffix(".md"), !id.contains("\0"), parts.allSatisfy({ part in
            !part.isEmpty && !part.hasPrefix(".")
        }) else { throw LibraryError.invalidPage }
        let path = root.appendingPathComponent(id)
        var current = path
        while current.path != root.path {
            if let resolved = realpath(current.path, nil) {
                defer { free(resolved) }
                guard String(cString: resolved).hasPrefix(root.path + "/") else { throw LibraryError.invalidPage }
                break
            }
            current.deleteLastPathComponent()
        }
        return path
    }

    private func isAgentGuide(_ id: String) -> Bool {
        id.caseInsensitiveCompare(Self.guideName) == .orderedSame
    }

    private func pageID(_ file: URL) -> String {
        String(file.path.dropFirst(root.path.count + 1))
    }

    private func usesAgentReference(_ id: String) -> Bool {
        !isAgentGuide(id) && !id.hasPrefix("feedback/")
    }

    private func withoutAgentReference(_ markdown: String) -> String {
        guard let match = Self.agentReference.firstMatch(in: markdown, range: NSRange(markdown.startIndex..., in: markdown)),
              let range = Range(match.range, in: markdown) else { return markdown }
        return String(markdown[..<range.lowerBound])
    }

    private func withAgentReference(_ markdown: String, for file: URL) -> String {
        let id = pageID(file)
        guard usesAgentReference(id) else { return markdown }
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\r", with: "&#13;")
                .replacingOccurrences(of: "\n", with: "&#10;")
        }
        let canvases = (metadata(file)["canvasIDs"] as? [String] ?? []).sorted()
            .filter { UUID(uuidString: $0) != nil }
            .map { canvasFile(file, $0) }
            .filter { fm.fileExists(atPath: $0.path) }
            .map { escape($0.lastPathComponent).replacingOccurrences(of: ",", with: "&#44;") }
        let canvasReference = canvases.isEmpty ? "" : " canvases=\"\(canvases.joined(separator: ","))\""
        let guide = String(repeating: "../", count: id.count { $0 == "/" }) + Self.guideName
        let separator = markdown.isEmpty ? "" : markdown.hasSuffix("\r") ? "\r\n\r\n" : "\n\n"
        return markdown + separator
            + "<!-- ernest: sidecar=\"\(escape(sidecar(file).lastPathComponent))\"\(canvasReference) guide=\"\(guide)\" -->\n"
    }

    private func refreshAgentReference(at file: URL) throws {
        guard usesAgentReference(pageID(file)) else { return }
        let original = try Data(contentsOf: file)
        guard let markdown = String(data: original, encoding: .utf8) else { return }
        let updated = Data(withAgentReference(withoutAgentReference(markdown), for: file).utf8)
        guard updated != original else { return }
        var before = stat()
        guard stat(file.path, &before) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let created = try file.resourceValues(forKeys: [.creationDateKey]).creationDate
        try updated.write(to: file, options: .atomic)
        if let created { try fm.setAttributes([.creationDate: created], ofItemAtPath: file.path) }
        guard utimensat(AT_FDCWD, file.path, [before.st_atimespec, before.st_mtimespec], 0) == 0
        else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    public func syncAgentGuide() throws {
        let guide = root.appendingPathComponent(Self.guideName)
        let contents = Data(Self.agentGuide.utf8)
        var existing = fm.fileExists(atPath: guide.path) ? try Data(contentsOf: guide) : nil
        if let data = existing,
           !data.starts(with: "# Ernest library\n".utf8)
            || fm.fileExists(atPath: sidecar(guide).path)
            || fm.fileExists(atPath: guide.deletingPathExtension().path) {
            try move(guide, to: availableFile(in: root, title: "AGENTS"))
            existing = nil
        }
        if existing != contents {
            try contents.write(to: guide, options: .atomic)
        }
        var failure: Error?
        for page in pages() where usesAgentReference(page.id) {
            do { try refreshAgentReference(at: url(page.id)) }
            catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    private func sidecar(_ file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).ernest.json")
    }

    private func canvasFile(_ file: URL, _ key: String) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).canvas-\(key).json")
    }

    private func metadata(_ file: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: sidecar(file)),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return value
    }

    private func saveMetadata(_ data: [String: Any], _ file: URL) throws {
        try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]).write(to: sidecar(file), options: .atomic)
    }

    private func displayTitle(_ file: URL, metadata: [String: Any]) -> String {
        metadata["title"] as? String ?? file.deletingPathExtension().lastPathComponent
    }

    public func title(_ id: String) throws -> String {
        let file = try url(id)
        guard fm.fileExists(atPath: file.path) else { throw LibraryError.invalidPage }
        return displayTitle(file, metadata: metadata(file))
    }

    private func setTitle(_ title: String, for file: URL, pendingGoogleTitle: Bool = false) throws {
        var value = metadata(file)
        let override = title == file.deletingPathExtension().lastPathComponent ? nil : title
        if pendingGoogleTitle, var link = GoogleLink(value["googleDoc"]), !link.tab.isEmpty {
            link.pendingTitle = title
            value["googleDoc"] = link.json
        } else if (value["title"] as? String) == override { return }
        value["title"] = override
        try saveMetadata(value, file)
    }

    public func pages() -> [Page] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey, .contentModificationDateKey]
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        else { return [] }
        return files.compactMap { item -> Page? in
            guard let file = item as? URL, file.pathExtension.lowercased() == "md",
                  !isAgentGuide(pageID(file)),
                  let properties = try? file.resourceValues(forKeys: Set(keys)),
                  properties.isRegularFile == true else { return nil }
            let value = metadata(file)
            return Page(id: pageID(file),
                        title: displayTitle(file, metadata: value),
                        edited: properties.contentModificationDate ?? .distantPast,
                        created: properties.creationDate ?? .distantPast,
                        todo: value["todo"] as? Bool ?? false)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    @discardableResult
    public func create(title: String? = nil, parent: String? = nil, markdown: String = "",
                       sourceDirectory: URL? = nil) throws -> String {
        let directory = try parent.map { try url($0).deletingPathExtension() } ?? root
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = availableFile(in: directory, title: clean(title ?? "Untitled"))
        let id = pageID(file)
        let markdown = usesAgentReference(id) ? withoutAgentReference(markdown) : markdown
        let imported = try sourceDirectory.map { try importImages(in: markdown, from: $0, page: id) } ?? markdown
        let body = try prepareImages(in: imported, page: id)
        try Data(withAgentReference(body, for: file).utf8).write(to: file, options: [.atomic])
        do { if let title { try setTitle(title, for: file) } }
        catch {
            try? fm.removeItem(at: file)
            throw error
        }
        return id
    }

    private var assets: URL { root.appendingPathComponent(".assets", isDirectory: true) }

    public func storeImage(_ image: ImageAsset, for page: String) throws -> String {
        _ = try url(page)
        guard !image.data.isEmpty else { throw ImageAssetError.invalidImage }
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        guard isCanonical(assets) else { throw ImageAssetError.invalidImage }
        let file = assets.appendingPathComponent(image.name)
        if fm.fileExists(atPath: file.path) {
            guard isCanonical(file) else { throw ImageAssetError.invalidImage }
        } else {
            try image.data.write(to: file, options: .atomic)
        }
        return assetReference(file.lastPathComponent, page: page)
    }

    private func isCanonical(_ file: URL) -> Bool {
        guard let resolved = realpath(file.path, nil) else { return false }
        defer { free(resolved) }
        return String(cString: resolved) == file.path
    }

    public func image(named name: String) throws -> ImageAsset {
        guard let type = ImageAsset.type(for: name) else { throw ImageAssetError.invalidImage }
        let file = assets.appendingPathComponent(name)
        guard isCanonical(file),
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ImageAssetError.invalidImage
        }
        return ImageAsset(data: try Data(contentsOf: file), type: type)
    }

    public func localImage(_ source: String) throws -> ImageAsset? {
        if let match = ImageAsset.markdownReferences(in: source).first, match.range == source.startIndex..<source.endIndex {
            return try image(named: match.name)
        }
        return ImageAsset(inline: source)
    }

    private func assetReference(_ name: String, page: String) -> String {
        String(repeating: "../", count: page.filter { $0 == "/" }.count) + ".assets/" + name
    }

    private func importImages(in markdown: String, from directory: URL, page: String) throws -> String {
        var result = markdown
        for match in ImageAsset.markdownReferences(in: markdown).reversed() {
            let source = directory.appendingPathComponent(String(markdown[match.range])).standardizedFileURL
            let folder = source.deletingLastPathComponent()
            guard let type = ImageAsset.type(for: match.name),
                  let folderInfo = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]),
                  folderInfo.isSymbolicLink == false,
                  let info = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false,
                  let data = try? Data(contentsOf: source), !data.isEmpty else { continue }
            let reference = try storeImage(ImageAsset(data: data, type: type), for: page)
            result.replaceSubrange(match.range, with: reference)
        }
        return result
    }

    public func prepareImages(in markdown: String, page: String) throws -> String {
        var result = markdown
        for match in ImageAsset.markdownReferences(in: markdown).reversed() {
            let reference = assetReference(match.name, page: page)
            if reference != markdown[match.range] { result.replaceSubrange(match.range, with: reference) }
        }
        let inline = result
        var references: [String: String] = [:]
        for range in ImageAsset.inlineReferences(in: inline).reversed() {
            let source = String(inline[range])
            let reference: String
            if let cached = references[source] {
                reference = cached
            } else {
                guard let image = ImageAsset(inline: source) else { continue }
                reference = try storeImage(image, for: page)
                references[source] = reference
            }
            result.replaceSubrange(range, with: reference)
        }
        return result
    }

    private func compactHistory(_ value: [String: Any], page: String) throws -> [String: Any] {
        var result = value
        var remaining = 256 * 1024
        for key in ["undo", "redo"] {
            guard let snapshots = value[key] as? [[String: Any]] else { continue }
            var kept: [[String: Any]] = []
            var previous: Data?
            for var snapshot in snapshots.suffix(12).reversed() {
                guard let text = snapshot["text"] as? String else { continue }
                snapshot["text"] = try prepareImages(in: text, page: page)
                let bytes = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
                guard bytes != previous else { continue }
                guard bytes.count <= remaining else { break }
                previous = bytes
                remaining -= bytes.count
                kept.append(snapshot)
            }
            result[key] = Array(kept.reversed())
        }
        return result
    }

    func indexDocument(_ id: String) throws -> [String: Any] {
        try document(at: url(id))
    }

    public func markdown(_ id: String) throws -> String {
        try pageMarkdown(at: url(id))
    }

    public func portableMarkdown(_ markdown: String) -> String {
        let markdown = withoutAgentReference(markdown)
        var result = markdown
        for match in ImageAsset.markdownReferences(in: markdown).reversed() {
            guard let image = try? image(named: match.name) else { continue }
            result.replaceSubrange(match.range, with: "data:\(image.type);base64,\(image.data.base64EncodedString())")
        }
        return result
    }

    private func pageMarkdown(at file: URL) throws -> String {
        let markdown = try String(contentsOf: file, encoding: .utf8)
        return usesAgentReference(pageID(file)) ? withoutAgentReference(markdown) : markdown
    }

    private func document(at file: URL) throws -> [String: Any] {
        var result = metadata(file)
        var canvases = [String: Any]()
        for key in result["canvasIDs"] as? [String] ?? [] where UUID(uuidString: key) != nil {
            if let bytes = try? Data(contentsOf: canvasFile(file, key)),
               let data = try? JSONSerialization.jsonObject(with: bytes) { canvases[key] = data }
        }
        result["markdown"] = try pageMarkdown(at: file)
        result["canvases"] = canvases
        return result
    }

    private func revision(of document: [String: Any]) throws -> String {
        let keys = ["markdown", "comments", "marks", "outline", "canvases", "undo", "redo", "historyVersion"]
        let data = try JSONSerialization.data(withJSONObject: document.filter { keys.contains($0.key) }, options: [.sortedKeys])
        return SHA256.hash(data: data).description
    }

    public func read(_ id: String) throws -> [String: Any] {
        let file = try url(id)
        let original = try document(at: file)
        let markdown = original["markdown"] as? String ?? ""
        let prepared = try prepareImages(in: markdown, page: id)
        var result = try compactHistory(original, page: id)
        if prepared != markdown || ["undo", "redo"].contains(where: { key in
            !NSDictionary(dictionary: [key: original[key] ?? NSNull()]).isEqual(to: [key: result[key] ?? NSNull()])
        }) {
            result = try write(result, markdown: prepared, metadata: original, to: file, writeBody: prepared != markdown)
        }
        result["revision"] = try revision(of: result)
        result["id"] = id
        result["title"] = displayTitle(file, metadata: result)
        return result
    }

    @discardableResult
    public func save(_ id: String, markdown: String, previous: String?, sidecars: [String: Any],
                     expectedRevision: String? = nil) throws -> [String: Any] {
        let file = try url(id)
        let markdown = usesAgentReference(id) ? withoutAgentReference(markdown) : markdown
        let disk: [String: Any]
        do {
            disk = try document(at: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && expectedRevision != nil {
            let folder = file.deletingLastPathComponent()
            let directory = fm.fileExists(atPath: folder.path) ? folder : root
            let title = String(file.deletingPathExtension().lastPathComponent.prefix(48)) + " (recovered)"
            let recovered = availableFile(in: directory, title: title)
            let recoveredID = String(recovered.path.dropFirst(root.path.count + 1))
            let saved = try write(compactHistory(sidecars, page: recoveredID), markdown: prepareImages(in: markdown, page: recoveredID),
                                  metadata: [:], to: recovered, writeBody: true)
            return ["revision": try revision(of: saved), "recoveredPage": recoveredID]
        }
        let onDisk = disk["markdown"] as? String
        var conflictCopy: String?
        if let expectedRevision {
            if try revision(of: disk) != expectedRevision {
                let folder = file.deletingLastPathComponent()
                let title = String(file.deletingPathExtension().lastPathComponent.prefix(43)) + " (disk conflict)"
                let copy = availableFile(in: folder, title: title)
                var backup = disk
                backup.removeValue(forKey: "googleDoc")
                if let title = disk["title"] as? String { backup["title"] = title + " (disk conflict)" }
                try write(disk, markdown: onDisk ?? "", metadata: backup, to: copy, writeBody: true)
                conflictCopy = String(copy.path.dropFirst(root.path.count + 1))
            }
        } else if let previous, (usesAgentReference(id) ? withoutAgentReference(previous) : previous) != onDisk,
                  markdown != onDisk { throw LibraryError.conflict }
        let prepared = try prepareImages(in: markdown, page: id)
        let saved = try write(compactHistory(sidecars, page: id), markdown: prepared, metadata: disk,
                              to: file, writeBody: prepared != onDisk)
        var result: [String: Any] = ["revision": try revision(of: saved)]
        result["conflictCopy"] = conflictCopy
        return result
    }

    @discardableResult
    private func write(_ sidecars: [String: Any], markdown: String, metadata: [String: Any], to file: URL, writeBody: Bool) throws -> [String: Any] {
        var value = metadata
        value.removeValue(forKey: "markdown")
        value.removeValue(forKey: "canvases")
        for key in ["comments", "marks", "outline", "undo", "redo", "historyVersion"] where sidecars[key] != nil {
            value[key] = sidecars[key]
        }
        var savedCanvases = metadata["canvases"] as? [String: Any] ?? [:]
        if let canvases = sidecars["canvases"] as? [String: Any] {
            let keys = canvases.keys.filter { UUID(uuidString: $0) != nil }.sorted()
            for key in keys {
                let file = canvasFile(file, key)
                if !fm.fileExists(atPath: file.path) || !NSDictionary(dictionary: [key: canvases[key] as Any]).isEqual(to: [key: savedCanvases[key] ?? NSNull()]) {
                    try JSONSerialization.data(withJSONObject: canvases[key] as Any).write(to: file, options: .atomic)
                }
            }
            savedCanvases = canvases.filter { keys.contains($0.key) }
            value["canvasIDs"] = keys
        }
        let original = metadata.filter { !["markdown", "canvases"].contains($0.key) }
        if !NSDictionary(dictionary: value).isEqual(to: original) || !fm.fileExists(atPath: sidecar(file).path) {
            try saveMetadata(value, file)
        }
        if writeBody {
            try Data(withAgentReference(markdown, for: file).utf8).write(to: file, options: .atomic)
        } else {
            try refreshAgentReference(at: file)
        }
        value["markdown"] = markdown
        value["canvases"] = savedCanvases
        return value
    }

    public func setTodo(_ id: String, _ todo: Bool) throws {
        let file = try url(id)
        guard fm.fileExists(atPath: file.path) else { throw LibraryError.invalidPage }
        var value = metadata(file)
        value["todo"] = todo
        try saveMetadata(value, file)
    }

    public func isTodo(_ id: String) throws -> Bool {
        let file = try url(id)
        guard fm.fileExists(atPath: file.path) else { throw LibraryError.invalidPage }
        return metadata(file)["todo"] as? Bool ?? false
    }

    public func googleLink(_ id: String) -> GoogleLink? {
        (try? url(id)).flatMap { GoogleLink(metadata($0)["googleDoc"]) }
    }

    public func setGoogleLink(_ id: String, _ link: GoogleLink?, adoptingTitle title: String? = nil) throws {
        let file = try url(id)
        guard fm.fileExists(atPath: file.path) else { throw LibraryError.invalidPage }
        var value = metadata(file)
        value["googleDoc"] = link?.json
        if let title {
            value["title"] = title == file.deletingPathExtension().lastPathComponent ? nil : title
        }
        try saveMetadata(value, file)
    }

    public func googleLinks() -> [String: GoogleLink] {
        var links: [String: GoogleLink] = [:]
        for page in pages() { if let link = googleLink(page.id) { links[page.id] = link } }
        return links
    }

    public func checkTask(_ id: String, line: Int) throws {
        let file = try url(id)
        var lines = try pageMarkdown(at: file).components(separatedBy: "\n")
        guard lines.indices.contains(line),
              let range = lines[line].range(of: #"^\s*[-+*] \[ \]"#, options: .regularExpression),
              let checkbox = lines[line].range(of: "[ ]", range: range) else { return }
        lines[line].replaceSubrange(checkbox, with: "[x]")
        try Data(withAgentReference(lines.joined(separator: "\n"), for: file).utf8).write(to: file, options: .atomic)
    }

    public func rename(_ id: String, title: String) throws -> String {
        let file = try url(id)
        guard fm.fileExists(atPath: file.path) else { throw LibraryError.invalidPage }
        let current = displayTitle(file, metadata: metadata(file))
        if current == title {
            try refreshAgentReference(at: file)
            return id
        }
        let safe = clean(title)
        let sameLocation = file.deletingPathExtension().lastPathComponent == safe || clean(current) == safe
        let target = sameLocation ? file : availableFile(in: file.deletingLastPathComponent(), title: safe)
        return try rename(file, to: target, title: title)
    }

    public func rename(_ id: String, to destination: String, title: String? = nil) throws -> String {
        let file = try url(id)
        let target = try url(destination)
        guard fm.fileExists(atPath: file.path),
              file.deletingLastPathComponent() == target.deletingLastPathComponent() else { throw LibraryError.invalidPage }
        if id != destination {
            guard pageFiles(for: target).allSatisfy({ !fm.fileExists(atPath: $0.path) }) else { throw LibraryError.occupiedPage }
        }
        return try rename(file, to: target, title: title)
    }

    private func rename(_ file: URL, to target: URL, title: String?) throws -> String {
        let changedTitle = title.map { $0 != displayTitle(file, metadata: metadata(file)) } ?? false
        if file != target { try move(file, to: target) }
        do {
            try refreshAgentReference(at: target)
            if let title { try setTitle(title, for: target, pendingGoogleTitle: changedTitle) }
        } catch {
            if file != target {
                try? move(target, to: file)
                try? refreshAgentReference(at: file)
            }
            throw error
        }
        return String(target.path.dropFirst(root.path.count + 1))
    }

    public func restore(_ id: String, fromTrash bundle: URL) throws {
        let file = try url(id)
        let directory = file.deletingLastPathComponent()
        let contents = try fm.contentsOfDirectory(at: bundle, includingPropertiesForKeys: nil)
        let trashedFile = bundle.appendingPathComponent(file.lastPathComponent)
        let items = pageFiles(for: trashedFile).filter { fm.fileExists(atPath: $0.path) }
        guard fm.fileExists(atPath: trashedFile.path), Set(contents.map(\.path)) == Set(items.map(\.path))
        else { throw LibraryError.invalidPage }
        let targets = items.map { directory.appendingPathComponent($0.lastPathComponent) }
        guard (targets + pageFiles(for: file)).allSatisfy({ !fm.fileExists(atPath: $0.path) })
        else { throw LibraryError.occupiedPage }
        try moveItems(Array(zip(items, targets)))
        _ = rmdir(bundle.path)
    }

    @discardableResult
    public func remove(_ id: String) throws -> URL? {
        let file = try url(id)
        guard fm.fileExists(atPath: file.path) else { throw LibraryError.invalidPage }
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: file, create: true)
        let bundle = staging.appendingPathComponent(file.deletingPathExtension().lastPathComponent, isDirectory: true)
        var retainStaging = false
        defer { if !retainStaging { try? fm.removeItem(at: staging) } }
        try fm.createDirectory(at: bundle, withIntermediateDirectories: false)
        var completed: [(from: URL, to: URL)] = []
        do {
            for item in pageFiles(for: file) where fm.fileExists(atPath: item.path) {
                let destination = bundle.appendingPathComponent(item.lastPathComponent)
                try fm.moveItem(at: item, to: destination)
                completed.append((item, destination))
            }
            var destination: NSURL?
            try fm.trashItem(at: bundle, resultingItemURL: &destination)
            return destination as URL?
        } catch {
            for (from, to) in completed.reversed() {
                do { try fm.moveItem(at: to, to: from) }
                catch { retainStaging = true }
            }
            throw error
        }
    }

    public func feedback(_ note: String, page: String?, version: String) throws -> String {
        let folder = root.appendingPathComponent("feedback", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let content = "---\ncreated: \(ISO8601DateFormatter().string(from: .now))\nversion: \(version)\npage: \(page ?? "")\nstatus: open\n---\n\n\(note)\n"
        try Data(content.utf8).write(to: folder.appendingPathComponent(id + ".md"), options: .atomic)
        return id
    }

    private func clean(_ title: String) -> String {
        let safe = title.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\") )).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return safe.isEmpty ? "Untitled" : String(safe.prefix(60))
    }

    private func availableFile(in directory: URL, title: String) -> URL {
        var file = directory.appendingPathComponent(title + ".md")
        var index = 2
        while isAgentGuide(pageID(file)) || fm.fileExists(atPath: file.path)
            || fm.fileExists(atPath: file.deletingPathExtension().path) {
            file = directory.appendingPathComponent("\(title) \(index).md")
            index += 1
        }
        return file
    }

    private func move(_ file: URL, to target: URL) throws {
        let canvases = canvasFiles(for: file).map { canvas in
            let suffix = canvas.lastPathComponent.dropFirst(file.lastPathComponent.count + 1)
            return (canvas, target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent)\(suffix)"))
        }
        let files = [(file, target), (sidecar(file), sidecar(target)), (file.deletingPathExtension(), target.deletingPathExtension())]
            + canvases
        try moveItems(files.filter { fm.fileExists(atPath: $0.0.path) })
    }

    private func moveItems(_ items: [(URL, URL)]) throws {
        var completed: [(from: URL, to: URL)] = []
        do {
            for (from, to) in items {
                try fm.moveItem(at: from, to: to)
                completed.append((from, to))
            }
        } catch {
            for (from, to) in completed.reversed() { try? fm.moveItem(at: to, to: from) }
            throw error
        }
    }

    private func pageFiles(for file: URL) -> [URL] {
        [file, sidecar(file), file.deletingPathExtension()] + canvasFiles(for: file)
    }

    private func canvasFiles(for file: URL) -> [URL] {
        let prefix = ".\(file.lastPathComponent).canvas-"
        let directory = file.deletingLastPathComponent()
        let caseSensitive = (try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames != false
        return ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []).filter { item in
            let name = item.lastPathComponent
            let matches = caseSensitive ? name.hasPrefix(prefix) : name.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
            return matches && name.hasSuffix(".json")
                && UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(5))) != nil
        }
    }
}
