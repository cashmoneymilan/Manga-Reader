import Foundation
import SwiftSoup

/// https://readnovelfull.com: light and web novels (NovelFull layout). The whole chapter list comes
/// from one `ajax/chapter-archive?novelId=` call; the id sits on the series page.
public struct ReadNovelFullSource: MangaSource {
    public static let sourceID: SourceID = "readnovelfull"
    public static let defaultBaseURL = URL(string: "https://readnovelfull.com")!

    public let id = ReadNovelFullSource.sourceID
    public let name = "ReadNovelFull"
    public let baseURL: URL
    public var imageHeaders: [String: String] { ["Referer": "https://readnovelfull.com/"] }
    private let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = ReadNovelFullSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let url = Parsing.url(baseURL, path: "novel-list/search", query: [URLQueryItem(name: "keyword", value: query)])
        return try Self.parseSearch(html: try await client.getString(url), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        let html = try await client.getString(manga.url)
        var details = try Self.parseSeries(html: html, summary: manga, baseURL: baseURL)
        guard let novelID = try Self.novelID(html: html) else { throw SourceError.parse("ReadNovelFull: no novel id") }
        let list = Parsing.url(baseURL, path: "ajax/chapter-archive", query: [URLQueryItem(name: "novelId", value: novelID)])
        details.chapters = try Self.parseChapterList(html: try await client.getString(list), baseURL: baseURL)
        return details
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        let text = try Self.parseChapter(html: try await client.getString(chapter.url))
        return text.isEmpty ? [] : [Page(index: 0, imageURL: chapter.url, text: text)]
    }

    // MARK: Parsing

    public static func parseSearch(html: String, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        var out: [MangaSummary] = []
        var seen = Set<String>()
        for row in try doc.select(".list-novel .row") {
            guard let link = try row.select("h3.novel-title a[href]").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL), seen.insert(url.path).inserted,
                  let title = try Parsing.nonEmpty(link.text()) ?? Parsing.nonEmpty(link.attr("title")) else { continue }
            // Search thumbnails are 200x89 crops; the series page uses 300x439 for the same file.
            let cover = try row.select("img.cover").first().flatMap { img -> URL? in
                Parsing.absoluteURL(try img.attr("src").replacingOccurrences(of: "/t-200x89/", with: "/t-300x439/"), base: baseURL)
            }
            out.append(MangaSummary(sourceID: sourceID, id: url.lastPathComponent, title: title, coverURL: cover, url: url, kind: .novel))
        }
        return out
    }

    public static func parseSeries(html: String, summary: MangaSummary, baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        let title = Parsing.nonEmpty(try doc.select("h3.title").first()?.text()) ?? summary.title
        let cover = try doc.select(".book img").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) } ?? summary.coverURL
        var authors: [String] = [], genres: [String] = [], alt: [String] = []
        var status: String?
        for li in try doc.select("ul.info-meta li") {
            let label = try li.select("h3").text().lowercased()
            let links = try li.select("a").array().compactMap { Parsing.nonEmpty(try $0.text()) }
            if label.hasPrefix("author") { authors = links }
            else if label.hasPrefix("genre") { genres = links }
            else if label.hasPrefix("status") { status = links.first ?? li.ownText() }
            else if label.hasPrefix("alternative") {
                alt = li.ownText().split(separator: ",").map { Parsing.clean(String($0)) }.filter { !$0.isEmpty }
            }
        }
        let description = try doc.select(".desc-text").first().map { try NovelText.paragraphs(in: $0).map(NovelText.plain).joined(separator: "\n\n") }
        return MangaDetails(summary: MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url, kind: .novel),
                            altTitles: alt, description: description, authors: authors,
                            status: PublicationStatus(parsing: status), genres: genres)
    }

    static func novelID(html: String) throws -> String? {
        let doc = try SwiftSoup.parse(html)
        let id = try doc.select("[data-novel-id]").first()?.attr("data-novel-id")
        return id.flatMap(Parsing.nonEmpty)
    }

    /// The archive is in reading order; chapters are numbered by position (titles restart per volume in light novels).
    public static func parseChapterList(html: String, baseURL: URL = defaultBaseURL) throws -> [Chapter] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        var out: [Chapter] = []
        var seen = Set<String>()
        for link in try doc.select("ul.list-chapter li a[href]") {
            guard let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL), seen.insert(url.path).inserted else { continue }
            let name = try Parsing.nonEmpty(link.attr("title")) ?? Parsing.clean(link.text())
            out.append(Chapter(sourceID: sourceID, id: url.lastPathComponent, url: url, number: Double(out.count + 1),
                               title: NovelText.chapterTitle(name)))
        }
        return out
    }

    public static func parseChapter(html: String) throws -> [String] {
        let doc = try SwiftSoup.parse(html)
        guard let content = try doc.select("#chr-content").first() else { return [] }
        try content.select("h1, h2, h3, h4").remove()
        return try NovelText.paragraphs(in: content)
    }
}
