import Foundation
import SwiftSoup

/// https://ocecomic.com: western comics, plain HTML, no Cloudflare challenge (31 Oct 2026).
/// Smaller catalogue than Read Comics Online (no Saga, for example), so it sits behind it as a backup.
/// Search is `/search/<words-joined-by-dashes>`; issue pages list every image (mostly blogspot, no Referer needed).
public struct OceComicSource: MangaSource {
    public static let sourceID: SourceID = "ocecomic"
    public static let defaultBaseURL = URL(string: "https://ocecomic.com")!

    public let id = OceComicSource.sourceID
    public let name = "OceComic"
    public let baseURL: URL
    public var imageHeaders: [String: String] { [:] }
    private let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = OceComicSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let slug = Self.searchSlug(query)
        guard !slug.isEmpty else { return [] }
        return try Self.parseSearch(html: try await client.getString(baseURL.appending(path: "search/\(slug)")), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        try Self.parseSeries(html: try await client.getString(manga.url), summary: manga, baseURL: baseURL)
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        try Self.parseIssue(html: try await client.getString(chapter.url), headers: imageHeaders)
    }

    /// The site's "Popular Comics" list (/comic/all/popular), same markup as search results.
    public func popular() async throws -> [MangaSummary] {
        try Self.parseSearch(html: try await client.getString(baseURL.appending(path: "comic/all/popular")), baseURL: baseURL)
    }

    /// The "New Comics" list (/comic), newest additions first.
    public func newest() async throws -> [MangaSummary] {
        try Self.parseSearch(html: try await client.getString(baseURL.appending(path: "comic")), baseURL: baseURL)
    }

    // MARK: Parsing

    /// "Batman: Year One" -> "batman-year-one" (what the site's own search form redirects to).
    static func searchSlug(_ query: String) -> String {
        Aggregator.normalize(query).split(separator: " ").joined(separator: "-")
    }

    public static func parseSearch(html: String, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        var out: [MangaSummary] = []
        var seen = Set<String>()
        for item in try doc.select("div.items div.item") {
            guard let link = try item.select("h2 a[href]").first() ?? item.select("figure a[href]").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL),
                  let comicID = comicID(from: url), seen.insert(comicID).inserted else { continue }
            let rawTitle = try link.attr("title").isEmpty ? try link.text() : try link.attr("title")
            guard let title = Parsing.nonEmpty(rawTitle) else { continue }
            let cover = try item.select("figure img[src]").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) }
            out.append(MangaSummary(sourceID: sourceID, id: comicID, title: title, coverURL: cover, url: url, kind: .comic))
        }
        return out
    }

    public static func parseSeries(html: String, summary: MangaSummary, baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let h1 = try doc.select("div.detail h1, main h1").first() else { throw SourceError.parse("OceComic: no title on series page") }
        let title = Parsing.nonEmpty(try h1.text()) ?? summary.title
        let cover = try doc.select("meta[property=og:image]").first()
            .flatMap { Parsing.absoluteURL(try $0.attr("content"), base: baseURL) } ?? summary.coverURL

        var authors: [String] = []
        var genres: [String] = []
        for row in try doc.select("div.detail div.info ul") {
            let label = try row.select("span").first()?.text() ?? ""
            let values = try row.select("a").array().compactMap { Parsing.nonEmpty(try $0.text()) }
            switch label {
            case "Writer", "Artist", "Author": authors += values.filter { !authors.contains($0) }
            case "Genre", "Theme": genres += values
            default: break
            }
        }
        let description = try doc.select("div.detail div.about").first().flatMap { Parsing.nonEmpty(try $0.text()) }

        var chapters: [Chapter] = []
        var seen = Set<String>()
        for link in try doc.select("a.issue-link[href]") {
            guard var comps = URLComponents(string: try link.attr("abs:href")) else { continue }
            comps.fragment = nil
            guard let url = comps.url, let issueID = url.pathComponents.last, seen.insert(issueID).inserted else { continue }
            let label = Parsing.clean(try link.text())
            let number = ComicParsing.issueNumber(label)
            chapters.append(Chapter(sourceID: sourceID, id: issueID, url: url, number: number,
                                    title: number == nil ? Parsing.nonEmpty(label) : nil))
        }
        let fixed = MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url, kind: .comic)
        return MangaDetails(summary: fixed, description: description, authors: authors, genres: genres,
                            chapters: Parsing.sortedAscending(chapters))
    }

    public static func parseIssue(html: String, headers: [String: String] = [:]) throws -> [Page] {
        let doc = try SwiftSoup.parse(html, defaultBaseURL.absoluteString)
        var seen = Set<URL>()
        return try doc.select("div.pages figure img[src]").array()
            .compactMap { Parsing.absoluteURL(try $0.attr("src"), base: defaultBaseURL) }
            .filter { seen.insert($0).inserted }
            .enumerated().map { Page(index: $0.offset, imageURL: $0.element, headers: headers) }
    }

    /// https://ocecomic.com/comic/846594/batman-eternal -> "846594"
    static func comicID(from url: URL) -> String? {
        let parts = url.pathComponents  // ["/", "comic", "846594", "batman-eternal"]
        guard parts.count >= 4, parts[1] == "comic", parts[2].allSatisfy(\.isNumber) else { return nil }
        return parts[2]
    }
}
