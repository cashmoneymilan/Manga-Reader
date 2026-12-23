import Foundation
import SwiftSoup

/// https://www.mangatown.com: one image per HTML page, so `pages()` fetches every page.
public struct MangaTownSource: MangaSource {
    public static let sourceID: SourceID = "mangatown"
    public static let defaultBaseURL = URL(string: "https://www.mangatown.com")!
    static let maxConcurrentPageFetches = 6

    public let id = MangaTownSource.sourceID
    public let name = "MangaTown"
    public let baseURL: URL
    public var imageHeaders: [String: String] { ["Referer": "https://www.mangatown.com/"] }
    private let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = MangaTownSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let url = Parsing.url(baseURL, path: "search", query: [URLQueryItem(name: "name", value: query)])
        return try Self.parseSearch(html: try await client.getString(url), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        try Self.parseSeries(html: try await client.getString(manga.url), summary: manga, baseURL: baseURL)
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        let headers = imageHeaders
        let first = try Self.parseChapterPage(html: try await client.getString(chapter.url), baseURL: baseURL)
        guard let firstImage = first.imageURL else { throw SourceError.parse("MangaTown: no image on page 1") }
        let total = max(first.totalPages, 1)
        var images: [Int: URL] = [1: firstImage]

        if total > 1 {
            let client = self.client
            let base = baseURL
            let chapterURL = chapter.url
            try await withThrowingTaskGroup(of: (Int, URL?).self) { group in
                var next = 2
                func addNext() {
                    guard next <= total else { return }
                    let k = next
                    next += 1
                    group.addTask {
                        let html = try await client.getString(Self.pageURL(chapterURL, page: k))
                        return (k, try Self.parseChapterPage(html: html, baseURL: base).imageURL)
                    }
                }
                for _ in 0..<Self.maxConcurrentPageFetches { addNext() }
                while let (k, url) = try await group.next() {
                    if let url { images[k] = url }
                    addNext()
                }
            }
        }
        return images.keys.sorted().enumerated().map { offset, key in
            Page(index: offset, imageURL: images[key]!, headers: headers)
        }
    }

    // MARK: Parsing

    public static func parseSearch(html: String, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        var results: [MangaSummary] = []
        for item in try doc.select("ul.manga_pic_list > li") {
            guard let link = try item.select("a.manga_cover").first() ?? item.select("p.title a").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL),
                  let slug = slug(from: url) else { continue }
            let rawTitle = try link.attr("title").isEmpty ? try item.select("p.title a").text() : try link.attr("title")
            guard let title = Parsing.nonEmpty(rawTitle) else { continue }
            let cover = try item.select("img").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) }
            results.append(MangaSummary(sourceID: sourceID, id: slug, title: title, coverURL: cover, url: url))
        }
        return results
    }

    public static func parseSeries(html: String, summary: MangaSummary, baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let info = try doc.select("div.detail_info").first() else {
            throw SourceError.parse("MangaTown: no detail_info on series page")
        }
        let title = Parsing.nonEmpty(try doc.select("h1.title-top").first()?.text()) ?? summary.title
        let cover = try info.select("img").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) } ?? summary.coverURL

        var altTitles: [String] = [], authors: [String] = [], genres: [String] = []
        var status: String?
        for li in try info.select("li") {
            guard let label = try li.select("b").first()?.text() else { continue }
            switch label {
            case "Alternative Name:":
                altTitles = try li.text().replacingOccurrences(of: label, with: "")
                    .split(separator: ";").compactMap { Parsing.nonEmpty(String($0)) }
            case "Genre(s):", "Demographic:":
                genres += try li.select("a").array().compactMap { Parsing.nonEmpty(try $0.text()) }
            case "Author(s):", "Artist(s):":
                for a in try li.select("a") {
                    if let name = Parsing.nonEmpty(try a.text()), !authors.contains(name) { authors.append(name) }
                }
            case "Status(s):":
                status = try li.text().replacingOccurrences(of: label, with: "")
            default: break
            }
        }
        var description: String?
        if let full = try info.select("#show").first() {
            try full.select("a").remove()
            description = try Parsing.multilineText(full)
        }

        var chapters: [Chapter] = []
        for li in try doc.select("ul.chapter_list > li") {
            guard let link = try li.select("a").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL) else { continue }
            var volume: String?, chapterTitle: String?, uploaded: Date?
            for span in try li.select("span") {
                let text = Parsing.clean(try span.text())
                if span.hasClass("time") {
                    uploaded = uploadDate(text)
                } else if text.hasPrefix("Vol ") {
                    volume = String(text.dropFirst(4))
                } else if !text.isEmpty, !span.hasClass("new") {
                    chapterTitle = text
                }
            }
            let linkText = Parsing.clean(try link.text())
            let number = Parsing.chapterNumber(inPath: url.path)
                ?? Double(linkText.split(separator: " ").last ?? "")
            let chapterID = url.path.replacingOccurrences(of: "/manga/", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            chapters.append(Chapter(sourceID: sourceID, id: chapterID, url: url, number: number, volume: volume,
                                    title: chapterTitle, uploadedAt: uploaded))
        }
        let fixed = MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url)
        return MangaDetails(summary: fixed, altTitles: altTitles, description: description, authors: authors,
                            status: PublicationStatus(parsing: status), genres: genres,
                            chapters: Parsing.sortedAscending(chapters))
    }

    public struct ChapterPage: Sendable, Hashable {
        public let imageURL: URL?
        public let totalPages: Int
    }

    public static func parseChapterPage(html: String, baseURL: URL = defaultBaseURL) throws -> ChapterPage {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        let image = try doc.select("img#image").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) }
        let total = html.firstMatch(of: /total_pages\s*=\s*(\d+)/).flatMap { Int($0.1) } ?? 1
        return ChapterPage(imageURL: image, totalPages: total)
    }

    /// Page k of a chapter whose URL is `.../c220/` is `.../c220/k.html`.
    static func pageURL(_ chapterURL: URL, page: Int) -> URL {
        var s = chapterURL.absoluteString
        if s.hasSuffix(".html"), let slash = s.lastIndex(of: "/") { s = String(s[...slash]) }
        if !s.hasSuffix("/") { s += "/" }
        return URL(string: s + "\(page).html")!
    }

    static func slug(from url: URL) -> String? {
        let parts = url.pathComponents  // ["/", "manga", "vinland_saga"]
        guard parts.count >= 3, parts[1] == "manga" else { return nil }
        return parts[2]
    }

    static func uploadDate(_ text: String) -> Date? {
        switch text.lowercased() {
        case "today": return Calendar.current.startOfDay(for: .now)
        case "yesterday": return Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: .now))
        default: return Parsing.date(text, format: "MMM dd,yyyy")
        }
    }
}
