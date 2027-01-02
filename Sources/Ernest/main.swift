import AppKit
import ErnestCore
import WebKit
import UniformTypeIdentifiers

private final class ErnestWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
        super.willOpenMenu(menu, with: event)
    }
}

@MainActor
private final class AssetSchemeHandler: NSObject, WKURLSchemeHandler {
    let library: Library

    init(library: Library) { self.library = library }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        do {
            guard let url = task.request.url, url.host == "image", url.pathComponents.count == 2 else {
                throw ImageAssetError.invalidImage
            }
            let image = try library.image(named: url.lastPathComponent)
            task.didReceive(URLResponse(url: url, mimeType: image.type, expectedContentLength: image.data.count, textEncodingName: nil))
            task.didReceive(image.data)
            task.didFinish()
        } catch {
            task.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

@MainActor
final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private var library: Library!
    private let googleDocs = GoogleDocsClient()
    private lazy var googleSync = GoogleDocsSync(client: googleDocs, library: { [unowned self] in self.library })
    private var index: SearchIndex!
    private var window: NSWindow?
    private var quitAttempt: UUID?
    private var restartingForUpdate = false
    private var statusItem: NSStatusItem?
    private var todoPage: String?
    private var trashedPages: [UUID: (id: String, bundle: URL, pin: String?)] = [:]
    private var hints: [String: Hint] = [:]
    private var indexedAt: [String: Date] = [:]
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    private var updater = Updater()
    private var whatsNewItem: NSMenuItem?
    private var goBackItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bundle = Bundle.main
        if let iconFile = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
           let iconURL = bundle.url(forResource: iconFile, withExtension: nil),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        do {
            let root = ProcessInfo.processInfo.environment["ERNEST_LIBRARY"].map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("ernest", isDirectory: true)
            library = try Library(root: root)
            do { try library.syncAgentGuide() }
            catch { NSLog("Could not update Ernest's agent guide and page references: %@", error.localizedDescription) }
            index = try SearchIndex(at: library.root.appendingPathComponent(".search.sqlite"))
            indexedAt = index.rebuild(library)
            if library.pages().allSatisfy({ $0.id.hasPrefix("feedback/") }) {
                try library.create(title: "Untitled")
            }
        } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        installMenus()
        showWindow()
        googleSync.changed = { [weak self] status in
            guard let web = self?.window?.contentView as? WKWebView else { return }
            self?.send("googleSync", status, to: web)
        }
        googleSync.conflict = { [weak self] page in
            guard let web = self?.window?.contentView as? WKWebView else { return }
            self?.send("googleConflict", page, to: web)
        }
        googleSync.pulled = { [weak self] page in
            guard let self, let web = window?.contentView as? WKWebView else { return }
            indexedAt[page] = nil
            if todoPage == page { rebuildStatus() }
            send("remoteChange", page, to: web)
        }
        googleSync.resume()
        updater.changed = { [weak self] status in
            guard let self, let web = window?.contentView as? WKWebView else { return }
            send("updateStatus", status, to: web)
        }
        updater.readyToInstall = { [weak self] in self?.restartForUpdate() }
        updater.startChecking()
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { _ = googleDocs.handleRedirect(url) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshOpenPage()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if restartingForUpdate { return quitAttempt == nil ? .terminateNow : .terminateCancel }
        guard let web = window?.contentView as? WKWebView else { return .terminateNow }
        if quitAttempt != nil { return .terminateLater }
        flushForQuit(web) { saved in
            if saved {
                Task { @MainActor in
                    await self.googleSync.flush(within: 4)
                    sender.reply(toApplicationShouldTerminate: true)
                }
                return
            }
            if !saved {
                self.showWindow()
                let alert = NSAlert()
                alert.messageText = "Ernest didn't quit"
                alert.informativeText = "Your latest edits could not be saved yet. Keep Ernest open and try quitting again."
                if let window = self.window { alert.beginSheetModal(for: window) }
            }
            sender.reply(toApplicationShouldTerminate: saved)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        updater.cleanDownload()
    }

    private func restartForUpdate() {
        guard quitAttempt == nil, let web = window?.contentView as? WKWebView else {
            _ = updater.finishInstallation(saved: false)
            return
        }
        restartingForUpdate = true
        flushForQuit(web) { saved in
            if self.updater.finishInstallation(saved: saved) {
                NSApp.terminate(nil)
            } else {
                self.restartingForUpdate = false
            }
        }
    }

    private func flushForQuit(_ web: WKWebView, finish: @escaping @MainActor (Bool) -> Void) {
        let attempt = UUID()
        quitAttempt = attempt
        func complete(_ saved: Bool) {
            guard quitAttempt == attempt else { return }
            quitAttempt = nil
            finish(saved)
        }
        Task { @MainActor in
            let result = try? await web.callAsyncJavaScript("return await (window.ernest?.flushForQuit?.() ?? true)",
                                                           arguments: [:], in: nil, contentWorld: .page)
            complete(result as? Bool == true)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            complete(false)
        }
    }

    private func refreshOpenPage() {
        if let web = window?.contentView as? WKWebView { send("remoteChange", NSNull(), to: web) }
    }

    private func showWindow() {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            refreshOpenPage()
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(self, name: "ernest")
        configuration.setURLSchemeHandler(AssetSchemeHandler(library: library), forURLScheme: "ernest-asset")
        let web = ErnestWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        if #available(macOS 13.3, *) {
#if DEBUG
            web.isInspectable = true
#endif
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 790),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Ernest"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let toolbar = NSToolbar(identifier: "ErnestTitlebar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 560, height: 430)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = web
        window.center()
        self.window = window
        let html = Bundle.main.url(forResource: "index", withExtension: "html")
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("web-dist/index.html")
        web.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        window.makeKeyAndOrderFront(nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            openExternalURL(url)
        }
        decisionHandler(action.request.url?.isFileURL == true && action.navigationType == .other ? .allow : .cancel)
    }

    private func openExternalURL(_ url: URL) {
        guard ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let web = message.webView,
              let request = message.body as? [String: Any], let sequence = request["seq"] as? Int,
              let action = request["action"] as? String else { return }
        let params = request["params"] as? [String: Any] ?? [:]
        if action == "linkPreview" {
            let href = params["href"] as? String ?? ""
            Task { @MainActor in
                let preview = await LinkPreview.fetch(href)
                respond(web, sequence, result: encoded(preview))
            }
            return
        }
        if action == "search", let raw = params["hint"] as? String, !raw.isEmpty {
            Task { @MainActor in
                var hint = hints[raw] ?? parseHint(raw)
                if hints[raw] == nil {
                    hint.filter = await guideHint(hint.remainder)
                    if hints.count > 128 { hints.removeAll() }
                    hints[raw] = hint
                }
                respond(web, sequence, result: search(params, hint: hint))
            }
            return
        }
        if ["importGoogleDoc", "googleUpload", "googleFlush", "googleResolve"].contains(action) {
            Task { @MainActor in
                do { respond(web, sequence, result: try await google(action, params)) }
                catch { respond(web, sequence, error: error.localizedDescription) }
            }
            return
        }
        do { respond(web, sequence, result: try handle(action, params, web: web)) }
        catch { respond(web, sequence, error: error.localizedDescription) }
    }

    private func google(_ action: String, _ params: [String: Any]) async throws -> Any {
        let page = params["id"] as? String ?? ""
        switch action {
        case "googleUpload":
            let url = try await googleSync.upload(page)
            if params["open"] as? Bool ?? true, let link = URL(string: url) { NSWorkspace.shared.open(link) }
            return url
        case "googleFlush":
            await googleSync.flush(interactive: params["interactive"] as? Bool ?? false)
            return googleSync.status()
        case "googleResolve":
            try await googleSync.resolve(page, keep: params["keep"] as? String ?? "")
            return googleSync.status()
        default:
            let id = try await importGoogleDoc(params)
            googleSync.notify()
            return id
        }
    }

    private func importGoogleDoc(_ params: [String: Any]) async throws -> String {
        let client = googleDocs
        let link = params["text"] as? String ?? ""
        let bundle = try await GoogleDocsImport.fetch(link,
                                                      document: { id in try await client.document(id) },
                                                      image: { url in try await client.image(url) })
        return try GoogleDocsImport.write(bundle, parent: params["parent"] as? String,
                                         tab: GoogleDocs.tabID(in: link), to: library)
    }

    private func respond(_ web: WKWebView, _ sequence: Int, result: Any = NSNull(), error: String? = nil) {
        let payload: [String: Any] = ["seq": sequence, "result": result, "error": error as Any? ?? NSNull()]
        send("receive", payload, to: web)
    }

    private func send(_ method: String, _ result: Any, to web: WKWebView) {
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed]),
           let json = String(data: data, encoding: .utf8) {
            web.evaluateJavaScript("window.ernest?.\(method)(\(json))", completionHandler: nil)
        }
    }

    private func encoded<T: Encodable>(_ value: T) -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value), let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return NSNull() }
        return object
    }

    private func search(_ params: [String: Any], hint: Hint?) -> [String: Any] {
        let pages = library.pages()
        index.updateChangedPages(pages, library: library, indexedAt: &indexedAt)
        let hits = index.search(params["query"] as? String ?? "", hint: hint)
        return ["hits": encoded(hits), "hint": hint.map { h in
            let labels = h.filter?.kinds.map { $0.capitalized } ?? []
            return labels.isEmpty ? (h.range == nil ? h.remainder.capitalized : h.range?.field.capitalized ?? "") : labels.joined(separator: ", ")
        } ?? ""]
    }

    private func handle(_ action: String, _ params: [String: Any], web: WKWebView) throws -> Any {
        let page = params["id"] as? String ?? ""
        let text = params["text"] as? String ?? ""
        switch action {
        case "appearance":
            web.window?.appearance = switch text {
            case "light": NSAppearance(named: .aqua)
            case "dark": NSAppearance(named: .darkAqua)
            default: nil
            }
            return NSNull()
        case "updateStatus": return updater.status
        case "checkForUpdates": checkForUpdates(); return NSNull()
        case "configureUpdates":
            if let window { updater.configure(in: window) }
            return NSNull()
        case "configureUpdateCLI": updater.configureCLI(); return NSNull()
        case "installUpdate": updater.install(); return NSNull()
        case "retryUpdate": updater.retry(); return NSNull()
        case "installedUpdateNotes":
            updater.markRead()
            refreshUpdateMenu()
            return updater.installed as Any? ?? NSNull()
        case "feedbackNotes":
            return library.pages().filter { $0.id.hasPrefix("feedback/") }.compactMap { page -> [String: String]? in
                guard let document = (try? library.read(page.id))?["markdown"] as? String,
                      document.hasPrefix("---\n"), let body = document.range(of: "\n---\n") else { return nil }
                return ["id": page.id, "text": document[body.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines),
                        "date": ISO8601DateFormatter().string(from: page.created)]
            }
        case "bootstrap":
            return ["pages": encoded(library.pages()), "version": version, "sync": "offline", "google": googleSync.status(),
                    "updateHistory": updater.history,
                    "changelog": Bundle.main.url(forResource: "CHANGELOG", withExtension: "md")
                        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""]
        case "pages": return encoded(library.pages())
        case "openPage":
            Task { await googleSync.flush() }
            return try library.read(page)
        case "storeImage":
            guard let image = ImageAsset(inline: text) else { return NSNull() }
            guard image.data.count <= GoogleDocsImport.maxImageBytes else {
                throw ImageAssetError.invalidImage
            }
            return try library.storeImage(image, for: page)
        case "save":
            guard let revision = params["expectedRevision"] as? String else { throw LibraryError.conflict }
            let result = try library.save(page, markdown: text, previous: nil, sidecars: params,
                                          expectedRevision: revision)
            indexedAt[page] = nil
            if page == todoPage { rebuildStatus() }
            googleSync.edited(page)
            return result
        case "create": return try library.create(title: params["title"] as? String, parent: params["parent"] as? String)
        case "rename":
            let oldTitle = try library.title(page)
            let target: String
            if let destination = params["destination"] as? String {
                target = try library.rename(page, to: destination, title: params["text"] as? String)
            } else {
                target = try library.rename(page, title: text)
            }
            let title = try library.title(target)
            if target != page { googleSync.moved(page, to: target) }
            if title != oldTitle, library.googleLink(target)?.pendingTitle != nil { googleSync.enqueue(target) }
            if let pinned = todoPage {
                let prefix = String(page.dropLast(3)) + "/"
                if pinned == page {
                    todoPage = target
                    rebuildStatus()
                } else if target != page, pinned.hasPrefix(prefix) {
                    todoPage = String(target.dropLast(3)) + "/" + pinned.dropFirst(prefix.count)
                    rebuildStatus()
                }
            }
            indexedAt = index.rebuild(library)
            return ["id": target, "title": title]
        case "trash":
            let bundle = try library.remove(page)
            let pin = todoPage == page || todoPage?.hasPrefix(String(page.dropLast(3)) + "/") == true ? todoPage : nil
            if pin != nil { todoPage = nil; rebuildStatus() }
            index.rebuild(library)
            googleSync.notify()
            if let bundle {
                let token = UUID()
                trashedPages[token] = (page, bundle, pin)
                return token.uuidString
            }
            return NSNull()
        case "restoreTrash":
            guard let token = UUID(uuidString: text), let trash = trashedPages[token] else { throw LibraryError.invalidPage }
            try library.restore(trash.id, fromTrash: trash.bundle)
            trashedPages[token] = nil
            if let pin = trash.pin, todoPage == nil { todoPage = pin; rebuildStatus() }
            index.rebuild(library)
            googleSync.resume(restoredPage: trash.id)
            return ["id": trash.id, "pin": todoPage as Any? ?? NSNull()]
        case "todo":
            let enabled = params["enabled"] as? Bool ?? false
            let previous = try library.isTodo(page)
            let wasPinned = todoPage == page
            if previous != enabled {
                try library.setTodo(page, enabled)
                if !enabled && wasPinned { todoPage = nil; rebuildStatus() }
                if enabled && todoPage == nil && params["restorePin"] as? Bool == true { todoPage = page; rebuildStatus() }
            }
            return ["previous": previous, "wasPinned": wasPinned, "pin": todoPage as Any? ?? NSNull()]
        case "pin":
            let previous = todoPage
            let next = params["enabled"] as? Bool ?? (todoPage != page)
            if next {
                guard try library.isTodo(page) else { throw LibraryError.invalidPage }
                todoPage = page
            } else {
                todoPage = nil
            }
            rebuildStatus()
            return ["previous": previous as Any? ?? NSNull(), "pin": todoPage as Any? ?? NSNull()]
        case "rank":
            return index.rank(text, options: params["options"] as? [[String]] ?? [])
        case "search":
            return search(params, hint: nil)
        case "feedback":
            return try library.feedback(text, page: params["page"] as? String, version: version)
        case "import":
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = true
            guard panel.runModal() == .OK else { return [] }
            var imported: [String] = []
            func importFile(_ file: URL, parent: String? = nil) throws {
                if file.hasDirectoryPath {
                    let group = try library.create(title: file.lastPathComponent, parent: parent)
                    for child in try FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                        try importFile(child, parent: group)
                    }
                } else if file.pathExtension.lowercased() == "md" {
                    imported.append(try library.create(title: file.deletingPathExtension().lastPathComponent, parent: parent,
                                                      markdown: String(contentsOf: file, encoding: .utf8),
                                                      sourceDirectory: file.deletingLastPathComponent()))
                }
            }
            for url in panel.urls { try importFile(url) }
            return imported
        case "export":
            let format = params["format"] as? String ?? "md"
            let panel = NSSavePanel()
            panel.allowedContentTypes = [format == "pdf" ? .pdf : format == "txt" ? .plainText : UTType(filenameExtension: "md") ?? .plainText]
            panel.nameFieldStringValue = (params["title"] as? String ?? "Untitled") + "." + format
            if panel.runModal() == .OK, let url = panel.url {
                if format == "pdf" {
                    web.createPDF(configuration: WKPDFConfiguration()) { result in
                        do { try result.get().write(to: url, options: .atomic) }
                        catch { NSAlert(error: error).runModal() }
                    }
                } else {
                    let output = format == "md" ? library.portableMarkdown(text) : text
                    try Data(output.utf8).write(to: url, options: .atomic)
                }
            }
        case "print":
            let printInfo = NSPrintInfo.shared
            let operation = web.printOperation(with: printInfo)
            if let window = web.window { operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) }
        case "fullscreen": web.window?.toggleFullScreen(nil)
        case "titlebarDoubleClick":
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "None": break
            case "Minimize": web.window?.miniaturize(nil)
            default: web.window?.zoom(nil)
            }
        case "pasteboard": return NSPasteboard.general.string(forType: .string) ?? ""
        case "editCommand":
            switch text {
            case "cut": NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
            case "copy": NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
            case "paste": NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
            default: break
            }
        case "closeWindow": web.window?.performClose(nil)
        case "reveal": NSWorkspace.shared.open(library.root)
        case "openURL":
            if let url = URL(string: text) { openExternalURL(url) }
        default: break
        }
        return NSNull()
    }

    private func rebuildStatus() {
        guard let id = todoPage, let title = try? library.title(id), let markdown = try? library.markdown(id) else {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = statusLogo()
            item.button?.setAccessibilityLabel("Ernest")
            statusItem = item
        }
        let menu = NSMenu()
        let pageItem = menu.addItem(withTitle: title, action: #selector(openStatusPage(_:)), keyEquivalent: "")
        pageItem.target = self
        pageItem.representedObject = id
        menu.addItem(.separator())
        for (offset, line) in markdown.components(separatedBy: "\n").enumerated() {
            guard let marker = line.range(of: #"^\s*[-+*] \[ \] "#, options: .regularExpression) else { continue }
            let item = menu.addItem(withTitle: "☐  " + String(line[marker.upperBound...]), action: #selector(checkTask(_:)), keyEquivalent: "")
            item.target = self
            item.tag = offset
        }
        if menu.items.count == 2 { menu.addItem(withTitle: "No unchecked items", action: nil, keyEquivalent: "") }
        statusItem?.menu = menu
    }

    private func statusLogo() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let scale = rect.width / 356
            NSColor.black.setFill()
            for (distance, count, weight) in [(158.0, 18, 1.0), (106.0, 12, 0.9), (53.0, 6, 0.75), (0.0, 1, 0.42)] {
                for index in 0..<count {
                    let angle = -.pi / 2 + Double(index) * 2 * .pi / Double(count)
                    let y = distance * sin(angle)
                    let radius = (6 + 13 * pow((160 - y) / 320, 0.75)) * weight * scale
                    NSBezierPath(ovalIn: NSRect(x: rect.midX + distance * cos(angle) * scale - radius,
                                               y: rect.midY - y * scale - radius,
                                               width: radius * 2, height: radius * 2)).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func openStatusPage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        showWindow()
        NSApp.activate(ignoringOtherApps: true)
        if let web = window?.contentView as? WKWebView { send("openPage", id, to: web) }
    }

    @objc private func checkTask(_ sender: NSMenuItem) {
        guard let todoPage else { return }
        do {
            try library.checkTask(todoPage, line: sender.tag)
            rebuildStatus()
            if let web = window?.contentView as? WKWebView { send("remoteChange", todoPage, to: web) }
        } catch { NSAlert(error: error).runModal() }
    }

    @objc private func menuCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String,
              let web = window?.contentView as? WKWebView else { return }
        if command == "newPage" { showWindow() }
        send("command", command, to: web)
    }

    @objc private func checkForUpdates() {
        showWindow()
        updater.check(manual: true)
    }

    @objc private func goBackToPreviousBuild() {
        showWindow()
        if let window { updater.goBack(in: window) }
    }

    private func refreshUpdateMenu() {
        let releaseVersion = updater.installed?["version"] as? String ?? version
        whatsNewItem?.title = "What’s New in \(releaseVersion)" + (updater.unread ? "  •" : "")
        let previous = updater.previousVersion
        goBackItem?.title = previous.map { "Go Back to \($0)…" } ?? "Go Back to Previous…"
        goBackItem?.isHidden = previous == nil
    }

    private func installMenus() {
        let menu = NSMenu()
        NSApp.mainMenu = menu
        func section(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            menu.addItem(item)
            let submenu = NSMenu(title: name)
            item.submenu = submenu
            return submenu
        }
        typealias Modifier = NSEvent.ModifierFlags
        let cmd: Modifier = [.command], shift: Modifier = [.command, .shift], option: Modifier = [.command, .option]
        func add(_ entries: [(String, String, String, Modifier)], to submenu: NSMenu) {
            for (title, key, action, flags) in entries {
                let item = submenu.addItem(withTitle: title, action: #selector(menuCommand(_:)), keyEquivalent: key)
                item.target = self
                item.representedObject = action
                item.keyEquivalentModifierMask = flags
            }
        }
        let app = section("Ernest")
        add([("Settings…", ",", "settings", cmd)], to: app)
        add([("What’s New", "", "whatsNew", cmd)], to: app)
        whatsNewItem = app.items.last
        app.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        goBackItem = app.addItem(withTitle: "Go Back to Previous…", action: #selector(goBackToPreviousBuild), keyEquivalent: "")
        goBackItem?.target = self
        refreshUpdateMenu()
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Ernest", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add([("New Page", "n", "newPage", cmd), ("New Sub-page", "n", "newChild", shift),
             ("New Tab", "t", "newTab", cmd),
             ("Close Tab", "w", "closeTab", cmd), ("Reopen Closed Tab", "t", "reopenTab", shift),
             ("Close Window", "w", "closeWindow", shift), ("Save", "s", "save", cmd), ("Import Markdown…", "", "import", cmd),
             ("Export…", "e", "export", shift), ("Print…", "p", "print", cmd)],
            to: section("File"))
        let edit = section("Edit")
        add([("Undo", "z", "undo", cmd), ("Redo", "z", "redo", shift)], to: edit)
        for (title, selector, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        add([("Paste as Plain Text", "v", "plainPaste", shift), ("Find in Page", "f", "find", cmd),
             ("Find and Replace", "f", "replace", option), ("Next Match", "g", "findNext", cmd), ("Previous Match", "g", "findPrevious", shift),
             ("Comment on Selection", "m", "comment", shift), ("Show or Hide Comments", "\\", "comments", shift),
             ("Add Feedback", "n", "feedback", [.control, .command])], to: edit)
        let format = section("Format")
        add([("Bold", "b", "bold", cmd), ("Italic", "i", "italic", cmd), ("Underline", "u", "underline", cmd),
             ("Strikethrough", "x", "strike", shift), ("Inline Code", "e", "code", cmd), ("Highlight", "h", "highlight", shift),
             ("Clear Formatting", "\\", "clear", option), ("Hyperlink or Search", "k", "search", cmd), ("Duplicate Block", "d", "duplicate", cmd)], to: format)
        for (i, label) in ["Text", "Heading 1", "Heading 2", "Heading 3", "Checklist", "Bulleted List", "Numbered List", "Quote", "Code Block", "Callout"].enumerated() {
            add([(label, "\(i)", "block\(i)", option)], to: format)
        }
        let view = section("View")
        add([("Sidebar", "\\", "sidebar", cmd), ("Focus Mode", "f", "focus", shift), ("Typewriter Mode", "t", "typewriter", option),
             ("Full Screen", "f", "fullscreen", [.control, .command]), ("Narrower Page", "[", "narrower", option),
             ("Wider Page", "]", "wider", option), ("Larger Text", "+", "larger", cmd), ("Smaller Text", "-", "smaller", cmd),
             ("Reset Text Size", "0", "resetText", cmd), ("Light or Dark", "l", "theme", shift),
             ("Canvas Auto Layout", "l", "autoLayout", option), ("All Shortcuts", "/", "shortcuts", cmd)], to: view)
        let navigate = section("Navigate")
        add([("Back", "[", "back", cmd), ("Forward", "]", "forward", cmd),
             ("Next Tab", "]", "nextTab", shift), ("Previous Tab", "[", "previousTab", shift)], to: navigate)
        for item in navigate.items.suffix(2) {
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
        }
        add([("Next Tab", String(UnicodeScalar(NSRightArrowFunctionKey)!), "nextTab", option),
             ("Previous Tab", String(UnicodeScalar(NSLeftArrowFunctionKey)!), "previousTab", option)], to: navigate)
        for slot in 1...9 {
            add([(slot == 9 ? "Last Tab" : "Tab \(slot)", "\(slot)", "tab\(slot)", cmd)], to: navigate)
        }
    }
}

let app = NSApplication.shared
let delegate = App()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
