import ErnestCore
import Foundation

/// Uploads pages to Google Docs and pushes later edits to their linked Doc.
/// A push waits for a 4s pause in typing, goes out at most every 5s, and never overwrites a Doc that changed in Google
/// since the last sync: it pauses and asks first.
@MainActor
final class GoogleDocsSync {
    enum State: String { case syncing, synced, paused, offline, signedOut }

    static let quiet: TimeInterval = 4
    static let interval: TimeInterval = 5

    private let client: GoogleDocsClient
    private let library: () -> Library
    /// Sends the sync state of every linked page to the page UI.
    var changed: ([String: Any]) -> Void = { _ in }
    var conflict: (String) -> Void = { _ in }
    var pulled: (String) -> Void = { _ in }

    private var states: [String: State] = [:]
    private var messages: [String: String] = [:]
    private var pending: Set<String> = []
    private var firstEdit: [String: Date] = [:]
    private var lastEdit: [String: Date] = [:]
    private var lastPush: [String: Date] = [:]
    private var backoff: [String: TimeInterval] = [:]
    private var timers: [String: Task<Void, Never>] = [:]
    private var pushes: [String: Task<Void, Never>] = [:]
    /// New paths of pages renamed while a push for them was in flight, so the push records its result there.
    private var renames: [String: String] = [:]

    init(client: GoogleDocsClient, library: @escaping () -> Library) {
        self.client = client
        self.library = library
    }

    /// Picks up unsynced pages on launch or after a page and its subpages are restored.
    func resume(restoredPage: String? = nil) {
        let prefix = restoredPage.map { String($0.dropLast(3)) + "/" }
        for (page, link) in library().googleLinks() where link.dirty {
            if let prefix, page != restoredPage, !page.hasPrefix(prefix) { continue }
            pending.insert(page)
            if states[page] != .paused { schedule(page, after: 0) }
        }
        notify()
    }

    func status() -> [String: Any] {
        var result: [String: Any] = [:]
        for (page, link) in library().googleLinks() {
            let state = states[page] ?? (pending.contains(page) || link.dirty ? .syncing : .synced)
            result[page] = ["url": client.editorURL(link.document, tab: link.tab), "state": state.rawValue,
                            "message": messages[page] ?? ""]
        }
        return result
    }

    func edited(_ page: String) {
        guard var link = library().googleLink(page) else { return }
        if !link.bodyDirty {
            link.bodyDirty = true
            try? library().setGoogleLink(page, link)
        }
        enqueue(page)
    }

    func enqueue(_ page: String) {
        let now = Date()
        lastEdit[page] = now
        if firstEdit[page] == nil { firstEdit[page] = now }
        pending.insert(page)
        if states[page] != .paused { schedule(page) }
    }

    /// Pushes every page with unsynced edits now; `interactive` may open Google sign-in.
    func flush(interactive: Bool = false) async {
        for page in pending.sorted() where states[page] != .paused { await push(page, interactive: interactive) }
    }

    /// Flushes for quitting, giving up after `seconds`: unsynced pages stay marked and sync on the next launch.
    func flush(within seconds: TimeInterval) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.flush() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Moves queued sync state along with a renamed page and its subpages.
    func moved(_ old: String, to new: String) {
        let prefix = String(old.dropLast(3)) + "/", target = String(new.dropLast(3)) + "/"
        func map(_ id: String) -> String? { id == old ? new : id.hasPrefix(prefix) ? target + id.dropFirst(prefix.count) : nil }
        func move<Value>(_ values: inout [String: Value], _ from: String, _ to: String) {
            if let value = values.removeValue(forKey: from) { values[to] = value }
        }
        for (id, path) in renames { if let to = map(path) { renames[id] = to == id ? nil : to } }
        for id in Set(states.keys).union(pending) {
            guard let to = map(id) else { continue }
            timers.removeValue(forKey: id)?.cancel()
            if pushes[id] != nil { renames[id] = to }
            move(&states, id, to); move(&messages, id, to); move(&firstEdit, id, to)
            move(&lastEdit, id, to); move(&lastPush, id, to); move(&backoff, id, to)
            if pending.remove(id) != nil {
                pending.insert(to)
                if states[to] != .paused { schedule(to) }
            }
        }
        notify()
    }

    func resolve(_ page: String, keep choice: String) async throws {
        if choice == "google" { try await pull(page) }
        else { await push(page, interactive: true, overwrite: true) }
        if states[page] == .paused, let message = messages[page] { throw GoogleDocsSyncError.failed(message) }
    }

    // MARK: Upload

    func upload(_ page: String) async throws -> String {
        let library = library()
        if let link = library.googleLink(page) { return client.editorURL(link.document, tab: link.tab) }
        let prefix = String(page.dropLast(3)) + "/"
        let linked = library.googleLinks().keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropLast(3)) + "/" }
        let tree = [page] + library.pages().map(\.id).filter { id in
            id.hasPrefix(prefix) && library.googleLink(id) == nil && !linked.contains { id.hasPrefix($0) }
        }
        let title = try library.title(page)
        let parent = { (id: String) in ((id as NSString).deletingLastPathComponent) + ".md" }

        let document = try await client.create(title: title)
        var json = try await client.documentJSON(document)
        guard let first = ((json["tabs"] as? [[String: Any]])?.first?["tabProperties"] as? [String: Any])?["tabId"] as? String else {
            throw GoogleDocsClientError.failed
        }
        var tabs = [page: first]
        var requests = [GoogleDocs.tabTitleRequest(tab: first, title: title)]
        var depth = page.split(separator: "/").count + 1
        while true {
            let level = tree.filter { $0.split(separator: "/").count == depth }
            if level.isEmpty && requests.isEmpty { break }
            var siblings: [String: Int] = [:]
            for id in level {
                let parentTab = tabs[parent(id)] ?? first
                var properties: [String: Any] = ["title": try library.title(id), "index": siblings[parentTab, default: 0]]
                properties["parentTabId"] = parentTab
                siblings[parentTab, default: 0] += 1
                requests.append(["addDocumentTab": ["tabProperties": properties]])
            }
            if !requests.isEmpty {
                let replies = try await client.batchUpdate(document, requests, revision: nil).replies
                let added = replies.compactMap { (($0["addDocumentTab"] as? [String: Any])?["tabProperties"] as? [String: Any])?["tabId"] as? String }
                guard added.count == level.count else { throw GoogleDocsClientError.failed }
                for (id, tab) in zip(level, added) { tabs[id] = tab }
            }
            requests = []
            if level.isEmpty { break }
            depth += 1
        }

        json = try await client.documentJSON(document)
        var links = library.googleLinks()
        for (id, tab) in tabs { links[id] = GoogleLink(document: document, tab: tab, revision: "", synced: "") }
        let resolver = GoogleDocsImport.linkResolver(links, document: document)
        var edits: [(String, GoogleDocsEdit, String)] = []
        for id in tree {
            guard let tab = tabs[id], let body = GoogleDocs.tabJSON(json, id: tab)?["documentTab"] as? [String: Any] else { continue }
            let blocks = DocBlocks.parse(try library.read(id)["markdown"] as? String ?? "", link: resolver)
            edits.append((id, GoogleDocsEdit(tab: body, tabID: tab, to: blocks), DocBlocks.signature(blocks)))
        }
        let (images, uploaded) = try await uploadImages(Set(edits.flatMap { $0.1.images }))
        defer { Task { for id in uploaded { await self.discard(id) } } }
        let changes = edits.flatMap { $0.1.requests(images: images) }
        let revision = changes.isEmpty ? json["revisionId"] as? String ?? ""
            : try await client.batchUpdate(document, changes, revision: json["revisionId"] as? String).revision
        for (id, _, signature) in edits {
            let tab = tabs[id] ?? ""
            let tabTitle = (GoogleDocs.tabJSON(json, id: tab)?["tabProperties"] as? [String: Any])?["title"] as? String
            try library.setGoogleLink(id, GoogleLink(document: document, tab: tab, revision: revision,
                                                   synced: signature, syncedTitle: tabTitle))
            states[id] = .synced
            let now = DocBlocks.parse(try library.read(id)["markdown"] as? String ?? "", link: resolver)
            if DocBlocks.signature(now) != signature { edited(id) }
        }
        notify()
        return client.editorURL(document)
    }

    // MARK: Push

    private func schedule(_ page: String, after delay: TimeInterval? = nil) {
        let now = Date()
        var due = min((lastEdit[page] ?? now) + Self.quiet, (firstEdit[page] ?? now) + Self.interval)
        if let last = lastPush[page] { due = max(due, last + Self.interval) }
        let wait = delay ?? max(0, due.timeIntervalSince(now))
        timers[page]?.cancel()
        timers[page] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await self?.push(page)
        }
        if states[page] != .syncing, states[page] != .offline { states[page] = .syncing; notify() }
    }

    private func push(_ page: String, interactive: Bool = false, overwrite: Bool = false) async {
        while let running = pushes[page] { await running.value }
        timers[page]?.cancel()
        timers[page] = nil
        guard pending.contains(page) || overwrite, states[page] != .paused || overwrite else { return }
        let task = Task { @MainActor in
            await self.perform(page, interactive: interactive, overwrite: overwrite)
            self.pushes[page] = nil
        }
        pushes[page] = task
        await task.value
    }

    private func perform(_ page: String, interactive: Bool, overwrite: Bool) async {
        let started = Date()
        firstEdit[page] = nil
        let library = library()
        guard var link = library.googleLink(page) else { pending.remove(page); return }
        guard interactive || overwrite || client.isSignedIn else { set(page, .signedOut, "Sign in to Google to sync"); return }
        set(page, .syncing)
        var uploaded: [String] = []
        do {
            let markdown = try library.read(page)["markdown"] as? String ?? ""
            let blocks = DocBlocks.parse(markdown, link: GoogleDocsImport.linkResolver(library.googleLinks(), document: link.document))
            let signature = DocBlocks.signature(blocks)
            let pendingTitle = link.pendingTitle
            let syncBody = link.needsBodyPush(signature: signature, overwrite: overwrite)
            var revision = link.revision
            var syncedTitle = link.syncedTitle
            var bodyChangedRemotely = false
            if syncBody || pendingTitle != nil {
                let json = try await client.documentJSON(link.document)
                guard let tab = GoogleDocs.tabJSON(json, id: link.tab), let body = tab["documentTab"] as? [String: Any] else {
                    throw GoogleDocsClientError.noAccess
                }
                revision = json["revisionId"] as? String ?? ""
                if let remoteTitle = (tab["tabProperties"] as? [String: Any])?["title"] as? String {
                    if !overwrite, link.hasTitleConflict(remoteTitle: remoteTitle, revision: revision) {
                        throw GoogleDocsClientError.conflict
                    }
                    syncedTitle = remoteTitle
                }
                bodyChangedRemotely = revision != link.revision && !DocBlocks.matchesSyncedSignature(link.synced, in: body)
                if !overwrite, bodyChangedRemotely { throw GoogleDocsClientError.conflict }
                var requests: [[String: Any]] = []
                if syncBody {
                    let edit = GoogleDocsEdit(tab: body, tabID: link.tab, to: blocks)
                    let images: [String: String]
                    (images, uploaded) = try await uploadImages(Set(edit.images))
                    requests = edit.requests(images: images)
                }
                if let pendingTitle { requests.append(GoogleDocs.tabTitleRequest(tab: link.tab, title: pendingTitle)) }
                if !requests.isEmpty {
                    revision = try await client.batchUpdate(link.document, requests, revision: revision).revision
                }
            }
            let page = renamed(page)
            link = library.googleLink(page) ?? link
            if syncBody || !bodyChangedRemotely { link.revision = revision }
            link.syncedTitle = pendingTitle ?? syncedTitle
            if syncBody { link.synced = signature }
            if link.pendingTitle == pendingTitle { link.pendingTitle = nil }
            if (lastEdit[page] ?? .distantPast) <= started { link.bodyDirty = false }
            try library.setGoogleLink(page, link)
            lastPush[page] = Date()
            backoff[page] = nil
            if link.dirty { schedule(page) } else { pending.remove(page); set(page, .synced) }
        } catch GoogleDocsClientError.conflict {
            let page = renamed(page)
            set(page, .paused, "Changed in Google Docs since the last sync")
            conflict(page)
        } catch GoogleDocsClientError.noAccess {
            set(page, .paused, "Ernest can’t edit this Google Doc anymore")
        } catch {
            let wait = min((backoff[page] ?? 0.5) * 2, 300)
            backoff[page] = wait
            set(page, .offline, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            schedule(page, after: wait)
        }
        renames[page] = nil
        for id in uploaded { await discard(id) }
    }

    private func pull(_ page: String) async throws {
        let library = library()
        guard var link = library.googleLink(page) else { return }
        set(page, .syncing)
        do {
            let before = try library.markdown(page)
            let json = try await client.documentJSON(link.document)
            let doc = GoogleDocs.parse(json)
            func find(_ tabs: [GoogleDocTab]) -> GoogleDocTab? {
                for tab in tabs { if tab.id == link.tab { return tab }; if let found = find(tab.children) { return found } }
                return nil
            }
            guard let tab = find(doc.tabs) ?? (link.tab.isEmpty ? doc.tabs.first : nil) else { throw GoogleDocsClientError.noAccess }
            let changes = link.changesToPull(from: tab, revision: doc.revision)
            let pendingTitle = link.pendingTitle
            if changes.body {
                var images: [URL: String] = [:]
                for url in Set(tab.images.values) {
                    if let (data, type) = try? await client.image(url), !data.isEmpty, data.count <= GoogleDocsImport.maxImageBytes {
                        images[url] = try library.storeImage(ImageAsset(data: data, type: type), for: page)
                    }
                }
                let links = library.googleLinks()
                let markdown = GoogleDocsImport.markdown(tab, images: images) { document, tab in
                    links.filter { $0.value.document == document && (tab == nil || $0.value.tab == tab) }.keys.min { $0.count < $1.count }
                }
                _ = try library.save(page, markdown: markdown, previous: before, sidecars: [:])
            }
            link = library.googleLink(page) ?? link
            link.revision = doc.revision
            link.synced = tab.signature
            link.syncedTitle = tab.title
            let adoptTitle = changes.title && link.pendingTitle == pendingTitle
            if adoptTitle { link.pendingTitle = nil }
            if changes.body { link.bodyDirty = false }
            try library.setGoogleLink(page, link, adoptingTitle: adoptTitle ? tab.title : nil)
            pending.remove(page)
            set(page, .synced)
            if link.dirty { enqueue(page) }
            pulled(page)
        } catch {
            set(page, .paused, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            throw error
        }
    }

    private func uploadImages(_ sources: Set<String>) async throws -> (images: [String: String], uploaded: [String]) {
        var images: [String: String] = [:], uploaded: [String] = []
        do {
            let library = library()
            for source in sources {
                guard let image = try library.localImage(source) else { continue }
                let file = try await client.uploadImage(image.data, type: image.type)
                images[source] = file.url
                uploaded.append(file.id)
            }
        } catch {
            for id in uploaded { await discard(id) }
            throw error
        }
        return (images, uploaded)
    }

    /// Deletes an image Ernest shared for Docs to fetch, retrying so the public copy doesn't outlive the insert.
    private func discard(_ file: String) async {
        for attempt in 0..<4 {
            if await client.deleteFile(file) { return }
            try? await Task.sleep(for: .seconds(Double(2 << attempt)))
        }
    }

    private func renamed(_ page: String) -> String {
        var current = page
        while let next = renames.removeValue(forKey: current) { current = next }
        return current
    }

    private func set(_ page: String, _ state: State, _ message: String? = nil) {
        states[page] = state
        messages[page] = message
        notify()
    }

    func notify() { changed(status()) }
}

enum GoogleDocsSyncError: LocalizedError {
    case failed(String)
    var errorDescription: String? { if case let .failed(message) = self { message } else { nil } }
}
