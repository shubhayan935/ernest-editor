import Foundation

public struct GoogleDocsBundle: Sendable {
    public let root: GoogleDoc
    public let linked: [GoogleDoc]
    public let images: [URL: ImageAsset]
}

public enum GoogleDocsImport {
    public static let maxImageBytes = 8 * 1024 * 1024

    /// Fetches the document, the documents it links to directly, and their images.
    public static func fetch(_ link: String,
                             document: @Sendable (String) async throws -> Data,
                             image: @Sendable (URL) async throws -> (Data, String?)) async throws -> GoogleDocsBundle {
        guard let id = GoogleDocs.documentID(in: link) else { throw GoogleDocsError.notADocument }
        let root = try parse(await document(id))
        var linked: [GoogleDoc] = []
        for linkedID in root.linkedDocumentIDs {
            if let doc = try? parse(await document(linkedID)) { linked.append(doc) }
        }
        var images: [URL: ImageAsset] = [:]
        for url in Set(([root] + linked).flatMap { $0.tabs.flatMap(allImages) }) {
            guard let (data, type) = try? await image(url), !data.isEmpty, data.count <= maxImageBytes else { continue }
            images[url] = ImageAsset(data: data, type: type)
        }
        return GoogleDocsBundle(root: root, linked: linked, images: images)
    }

    /// Writes the bundle as a page (tabs and linked documents become subpages) and returns the page id of `tab`, or the root.
    public static func write(_ bundle: GoogleDocsBundle, parent: String?, tab: String? = nil, to library: Library) throws -> String {
        var pages: [String: String] = [:]
        var bodies: [(page: String, doc: GoogleDoc, tab: GoogleDocTab)] = []
        func place(_ doc: GoogleDoc, parent: String?) throws -> String {
            guard let first = doc.tabs.first else { throw GoogleDocsError.empty }
            let page = try library.create(title: doc.title, parent: parent)
            pages[key(doc.id, nil)] = page
            func addTab(_ tab: GoogleDocTab, page: String) throws {
                pages[key(doc.id, tab.id)] = page
                bodies.append((page, doc, tab))
                for child in tab.children { try addTab(child, page: try library.create(title: child.title, parent: page)) }
            }
            try addTab(first, page: page)
            for tab in doc.tabs.dropFirst() { try addTab(tab, page: try library.create(title: tab.title, parent: page)) }
            return page
        }
        let root = try place(bundle.root, parent: parent)
        for doc in bundle.linked { _ = try place(doc, parent: root) }
        for (page, doc, tab) in bodies {
            var images: [URL: String] = [:]
            for url in Set(tab.images.values) {
                if let image = bundle.images[url] { images[url] = try library.storeImage(image, for: page) }
            }
            let markdown = markdown(tab, images: images) { pages[key($0, $1)] }
            try Data(markdown.utf8).write(to: try library.url(page), options: [.atomic])
            try library.setGoogleLink(page, GoogleLink(document: doc.id, tab: tab.id, revision: doc.revision,
                                                      synced: tab.signature, syncedTitle: tab.title))
        }
        return tab.flatMap { pages[key(bundle.root.id, $0)] } ?? root
    }

    /// The tab's Markdown with local image references and links to imported docs and tabs pointing at their pages.
    /// `page(document, tab)` finds a page; a nil tab means the document's first page.
    public static func markdown(_ tab: GoogleDocTab, images: [URL: String], page: (String, String?) -> String?) -> String {
        GoogleDocs.resolve(tab.markdown) { target in
            if target.hasPrefix(GoogleDocs.imageScheme) {
                let url = tab.images[String(target.dropFirst(GoogleDocs.imageScheme.count))]
                return url.map { images[$0] ?? $0.absoluteString } ?? ""
            }
            if target.hasPrefix(GoogleDocs.tabScheme) {
                let parts = target.dropFirst(GoogleDocs.tabScheme.count).split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return nil }
                return (page(parts[0], parts[1]) ?? page(parts[0], nil)).map(pageLink)
                    ?? "https://docs.google.com/document/d/\(parts[0])/edit?tab=\(parts[1])"
            }
            guard let doc = GoogleDocs.documentID(in: target) else { return nil }
            let tab = GoogleDocs.tabID(in: target)
            return (tab.flatMap { page(doc, $0) } ?? page(doc, nil)).map(pageLink)
        }
    }

    /// Normalizes links in a local page the way `DocBlocks` reads them from Google Docs:
    /// a link to a page synced with `document` becomes its tab, to a page synced elsewhere its doc.
    public static func linkResolver(_ links: [String: GoogleLink], document: String) -> (String) -> String? {
        { url in
            guard url.hasPrefix("ernest://page/") else { return DocBlocks.normalizeLink(url) }
            let page = String(url.dropFirst("ernest://page/".count)).removingPercentEncoding ?? ""
            guard let link = links[page] else { return nil }
            return link.document == document && !link.tab.isEmpty ? "tab:" + link.tab : "gdoc:" + link.document
        }
    }

    public static func pageLink(_ page: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()")
        return "ernest://page/" + (page.addingPercentEncoding(withAllowedCharacters: allowed) ?? page)
    }

    private static func key(_ doc: String, _ tab: String?) -> String { doc + "#" + (tab ?? "") }

    private static func allImages(_ tab: GoogleDocTab) -> [URL] {
        Array(tab.images.values) + tab.children.flatMap(allImages)
    }

    private static func parse(_ data: Data) throws -> GoogleDoc {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GoogleDocsError.unreadable }
        let doc = GoogleDocs.parse(json)
        guard !doc.id.isEmpty else { throw GoogleDocsError.unreadable }
        return doc
    }

}

public enum GoogleDocsError: LocalizedError, Equatable {
    case notADocument, unreadable, empty

    public var errorDescription: String? {
        switch self {
        case .notADocument: "That isn’t a Google Docs link."
        case .unreadable: "Ernest couldn’t read that Google Doc."
        case .empty: "That Google Doc is empty."
        }
    }
}
