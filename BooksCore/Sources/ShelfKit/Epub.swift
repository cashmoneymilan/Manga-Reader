import Foundation
import ZIPFoundation
import ShelfCore

/// An unzipped EPUB: spine (reading order), table of contents and metadata. Unzips once into
/// Caches/Shelf/epub/<key>/ and reuses the folder afterwards.
public struct EpubBook: Sendable {
    public struct TOCEntry: Sendable, Hashable, Identifiable {
        public var id: String { "\(spineIndex)-\(fragment ?? "")-\(title)" }
        public var title: String
        public var spineIndex: Int
        public var fragment: String?
        public var depth: Int
    }

    public var root: URL            // unzipped folder (read access for the web view)
    public var spine: [URL]         // chapter files in reading order
    public var spineWeights: [Double]  // share of the book per chapter (by file size), sums to 1
    public var toc: [TOCEntry]
    public var title: String?
    public var authors: [String]
    public var language: String?
    public var coverImage: URL?

    public static func cacheRoot() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Shelf/epub", isDirectory: true)
    }

    /// Opens (and if needed unzips) `file`. `key` names the cache folder.
    public static func open(_ file: URL, key: String) throws -> EpubBook {
        let dir = cacheRoot().appendingPathComponent(LibraryStore.safe(key), isDirectory: true)
        let marker = dir.appendingPathComponent(".unzipped")
        let fm = FileManager.default
        if !fm.fileExists(atPath: marker.path) {
            try? fm.removeItem(at: dir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.unzipItem(at: file, to: dir)
            fm.createFile(atPath: marker.path, contents: Data())
        }
        return try parse(dir)
    }

    public static func parse(_ dir: URL) throws -> EpubBook {
        let container = try XNode.parse(try Data(contentsOf: dir.appendingPathComponent("META-INF/container.xml")))
        guard let opfPath = container.descendants("rootfile").first?["full-path"] else { throw SourceError.parse("container.xml") }
        let opfURL = dir.appendingPathComponent(opfPath)
        let base = opfURL.deletingLastPathComponent()
        let opf = try XNode.parse(try Data(contentsOf: opfURL))

        let meta = opf.child("metadata")
        let title = meta?.child("title")?.trimmed
        let authors = meta?.all("creator").map(\.trimmed).filter { !$0.isEmpty } ?? []
        let language = meta?.child("language")?.trimmed

        struct Item { let href: String; let type: String; let props: String }
        var manifest: [String: Item] = [:]
        for i in opf.child("manifest")?.all("item") ?? [] {
            if let id = i["id"], let href = i["href"] { manifest[id] = Item(href: href.removingPercentEncoding ?? href, type: i["media-type"] ?? "", props: i["properties"] ?? "") }
        }
        let spineNode = opf.child("spine")
        let spine: [URL] = (spineNode?.all("itemref") ?? []).filter { $0["linear"] != "no" }.compactMap { ref in
            guard let id = ref["idref"], let item = manifest[id] else { return nil }
            return base.appendingPathComponent(item.href).standardizedFileURL
        }
        guard !spine.isEmpty else { throw SourceError.parse("empty spine") }
        let sizes = spine.map { Double((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1000) }
        let totalSize = max(sizes.reduce(0, +), 1)

        // Cover: EPUB3 properties="cover-image", else EPUB2 <meta name="cover" content="id">.
        var cover: URL?
        if let item = manifest.values.first(where: { $0.props.contains("cover-image") }) { cover = base.appendingPathComponent(item.href) }
        else if let id = meta?.all("meta").first(where: { $0["name"] == "cover" })?["content"], let item = manifest[id], item.type.hasPrefix("image") {
            cover = base.appendingPathComponent(item.href)
        }

        func spineIndex(_ href: String, relativeTo docBase: URL) -> (Int, String?)? {
            let parts = href.split(separator: "#", maxSplits: 1).map(String.init)
            let path = parts[0].removingPercentEncoding ?? parts[0]
            let target = docBase.appendingPathComponent(path).standardizedFileURL
            guard let idx = spine.firstIndex(where: { $0.path == target.path }) else { return nil }
            return (idx, parts.count > 1 ? parts[1] : nil)
        }

        var toc: [TOCEntry] = []
        // EPUB3 nav document.
        if let nav = manifest.values.first(where: { $0.props.split(separator: " ").contains("nav") }) {
            let navURL = base.appendingPathComponent(nav.href)
            if let data = try? Data(contentsOf: navURL), let doc = try? XNode.parse(Self.xmlSafe(data)) {
                let navs = doc.descendants("nav")
                let tocNav = navs.first { ($0["epub:type"] ?? $0["type"] ?? "").contains("toc") } ?? navs.first
                func walk(_ ol: XNode, depth: Int) {
                    for li in ol.all("li") {
                        if let a = li.child("a") ?? li.child("span"), let href = a["href"], let (idx, frag) = spineIndex(href, relativeTo: navURL.deletingLastPathComponent()) {
                            let t = a.trimmed.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                            if !t.isEmpty { toc.append(TOCEntry(title: t, spineIndex: idx, fragment: frag, depth: depth)) }
                        }
                        if let sub = li.child("ol") { walk(sub, depth: depth + 1) }
                    }
                }
                if let ol = tocNav?.descendants("ol").first { walk(ol, depth: 0) }
            }
        }
        // EPUB2 NCX.
        if toc.isEmpty, let ncxID = spineNode?["toc"], let ncx = manifest[ncxID] {
            let ncxURL = base.appendingPathComponent(ncx.href)
            if let doc = try? XNode.parse(try Data(contentsOf: ncxURL)) {
                func walk(_ node: XNode, depth: Int) {
                    for p in node.all("navPoint") {
                        if let src = p.child("content")?["src"], let (idx, frag) = spineIndex(src, relativeTo: ncxURL.deletingLastPathComponent()) {
                            let t = p.child("navLabel")?.child("text")?.trimmed ?? ""
                            if !t.isEmpty { toc.append(TOCEntry(title: t, spineIndex: idx, fragment: frag, depth: depth)) }
                        }
                        walk(p, depth: depth + 1)
                    }
                }
                if let map = doc.child("navMap") { walk(map, depth: 0) }
            }
        }
        if toc.isEmpty { toc = spine.indices.map { TOCEntry(title: "Section \($0 + 1)", spineIndex: $0, fragment: nil, depth: 0) } }

        return EpubBook(root: dir, spine: spine, spineWeights: sizes.map { $0 / totalSize }, toc: toc, title: title,
                        authors: authors, language: language, coverImage: cover)
    }

    /// XHTML nav files sometimes use HTML entities XMLParser doesn't know.
    static func xmlSafe(_ data: Data) -> Data {
        var s = String(decoding: data, as: UTF8.self)
        for (k, v) in ["&nbsp;": "&#160;", "&mdash;": "&#8212;", "&ndash;": "&#8211;", "&rsquo;": "&#8217;", "&lsquo;": "&#8216;",
                       "&ldquo;": "&#8220;", "&rdquo;": "&#8221;", "&hellip;": "&#8230;", "&copy;": "&#169;"] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return Data(s.utf8)
    }

    /// A match of an in-book search: chapter, which occurrence inside it, and a snippet around it.
    public struct SearchHit: Sendable, Hashable, Identifiable {
        public var chapter: Int
        public var occurrence: Int
        public var snippet: String
        public var chapterTitle: String?
        public var id: String { "\(chapter)-\(occurrence)" }
    }

    /// Case-insensitive search through every chapter's text (tags stripped). Runs off the main thread.
    public func search(_ query: String, limit: Int = 200) async -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        let book = self
        return await Task.detached(priority: .userInitiated) {
            var hits: [SearchHit] = []
            for (ci, url) in book.spine.enumerated() {
                guard let data = try? Data(contentsOf: url) else { continue }
                var html = String(decoding: data, as: UTF8.self)
                if let b = html.range(of: "<body", options: .caseInsensitive) { html = String(html[b.lowerBound...]) }
                let text = BookText.stripHTML(html)
                var from = text.startIndex, n = 0
                while let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                    let lo = text.index(r.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
                    let hi = text.index(r.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
                    let snip = (lo > text.startIndex ? "…" : "") + text[lo..<hi] + (hi < text.endIndex ? "…" : "")
                    hits.append(SearchHit(chapter: ci, occurrence: n, snippet: snip, chapterTitle: book.chapterTitle(ci)))
                    n += 1; from = r.upperBound
                    if hits.count >= limit { return hits }
                }
            }
            return hits
        }.value
    }

    /// Opens off the main thread (unzipping a big EPUB can take a second).
    public static func openAsync(_ file: URL, key: String) async throws -> EpubBook {
        try await Task.detached(priority: .userInitiated) { try open(file, key: key) }.value
    }

    /// Whole-book progress for a spot in a chapter.
    public func total(chapter: Int, progression: Double) -> Double {
        guard spineWeights.indices.contains(chapter) else { return 0 }
        let before = spineWeights[..<chapter].reduce(0, +)
        return min(1, before + spineWeights[chapter] * max(0, min(1, progression)))
    }

    /// Title of the TOC entry covering a chapter.
    public func chapterTitle(_ chapter: Int) -> String? {
        toc.last { $0.spineIndex <= chapter }?.title
    }
}
