import Foundation
import SwiftSoup

/// https://readcomicsonline.ru: western comics (DC, Marvel, Image, ...), one chapter per issue.
/// Behind a Cloudflare challenge on every request (31 Oct 2026), so the apps route it through
/// `CloudflareAwareClient`. Search is a JSON suggestion endpoint; series and issue pages are plain HTML.
/// Images are on cdn.readcomicsonline.ru: fine with no Referer (or with the clearance cookies),
/// but a Referer without the cookies gets the challenge page, so pages carry no Referer.
public struct ReadComicsOnlineSource: MangaSource {
    public static let sourceID: SourceID = "readcomicsonline"
    public static let defaultBaseURL = URL(string: "https://readcomicsonline.ru")!

    public let id = ReadComicsOnlineSource.sourceID
    public let name = "Read Comics Online"
    public var timeoutMultiplier: Int { 3 }
    public let baseURL: URL
    public var imageHeaders: [String: String] { [:] }
    private let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = ReadComicsOnlineSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let url = Parsing.url(baseURL, path: "search", query: [URLQueryItem(name: "query", value: query)])
        return try Self.parseSearch(json: try await client.get(url, headers: ["Accept": "application/json"]), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        try Self.parseSeries(html: try await client.getString(manga.url), summary: manga, baseURL: baseURL)
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        try Self.parseIssue(html: try await client.getString(chapter.url), headers: imageHeaders)
    }

    // MARK: Parsing

    private struct SearchDTO: Decodable {
        struct Item: Decodable { let value: String; let data: String; let cover: String?; let url: String? }
        let suggestions: [Item]
    }

    public static func parseSearch(json: Data, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let dto: SearchDTO
        do { dto = try JSONDecoder().decode(SearchDTO.self, from: json) } catch {
            throw SourceError.parse("Read Comics Online: \(error)")
        }
        return dto.suggestions.compactMap { item in
            let url = item.url.flatMap { Parsing.absoluteURL($0, base: baseURL) } ?? baseURL.appending(path: "comic/\(item.data)")
            guard let title = Parsing.nonEmpty(item.value) else { return nil }
            return MangaSummary(sourceID: sourceID, id: item.data, title: title,
                                coverURL: item.cover.flatMap { Parsing.absoluteURL($0, base: baseURL) },
                                url: url, kind: .comic)
        }
    }

    public static func parseSeries(html: String, summary: MangaSummary, baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let h1 = try doc.select("main h1").first() else { throw SourceError.parse("Read Comics Online: no title on series page") }
        let title = Parsing.nonEmpty(try h1.text()) ?? summary.title
        let cover = try doc.select("main img[src*=/cover/]").first()
            .flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) } ?? summary.coverURL
        let authors = try doc.select("main a[href*=/comic-list/author/]").array().compactMap { Parsing.nonEmpty(try $0.text()) }
        let genres = try doc.select("main a[href*=/comic-list/category/]").array().compactMap { Parsing.nonEmpty(try $0.text()) }
        let chips = try doc.select("main span.rounded-full").array().map { try $0.text() }.joined(separator: " ")
        var description: String?
        for heading in try doc.select("main h3") where try heading.text() == "Synopsis" {
            description = try heading.parent()?.parent()?.select("p").first().flatMap { Parsing.nonEmpty(try $0.text()) }
        }

        // Issue rows: <a href=".../comic/<slug>/72"><span>Saga (2012-) <span>#72</span></span><span>20 Mar 2025</span></a>
        let prefix = summary.url.absoluteString.hasSuffix("/") ? summary.url.absoluteString : summary.url.absoluteString + "/"
        var chapters: [Chapter] = []
        var seen = Set<String>()
        for link in try doc.select("main section a[href]") {
            let href = try link.attr("abs:href")
            guard href.hasPrefix(prefix), let url = URL(string: href) else { continue }
            let issueID = String(href.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !issueID.isEmpty, !issueID.contains("/"), seen.insert(issueID).inserted else { continue }
            let label = try link.select("span.text-brand-400").first().map { Parsing.clean(try $0.text()) } ?? ""
            let number = ComicParsing.issueNumber(label) ?? ComicParsing.issueNumber("#" + issueID)
            let date = try link.select("span.text-xs").first().flatMap { Parsing.date(try $0.text(), format: "dd MMM yyyy") }
            let extra = number == nil ? Parsing.nonEmpty(label.isEmpty ? issueID : label) : nil
            chapters.append(Chapter(sourceID: sourceID, id: issueID, url: url, number: number, title: extra, uploadedAt: date))
        }
        let fixed = MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url, kind: .comic)
        return MangaDetails(summary: fixed, altTitles: [], description: description, authors: authors,
                            status: PublicationStatus(parsing: chips), genres: genres,
                            chapters: Parsing.sortedAscending(chapters))
    }

    /// Every page of an issue is in `#reader-all` (the single-page reader shows one at a time).
    public static func parseIssue(html: String, headers: [String: String] = [:]) throws -> [Page] {
        let doc = try SwiftSoup.parse(html, defaultBaseURL.absoluteString)
        var images = try doc.select("#reader-all img[src]").array()
        if images.isEmpty { images = try doc.select("img[src*=/chapters/]").array() }
        var seen = Set<URL>()
        return try images.compactMap { Parsing.absoluteURL(try $0.attr("src"), base: defaultBaseURL) }
            .filter { seen.insert($0).inserted }
            .enumerated().map { Page(index: $0.offset, imageURL: $0.element, headers: headers) }
    }
}

/// Shared bits for the comic sources.
enum ComicParsing {
    /// "#72", "Issue #12", "Issue 3.5" -> the number; nil for "Annual" and other unnumbered issues.
    static func issueNumber(_ text: String) -> Double? {
        guard let m = text.firstMatch(of: /(?i)(?:issue\s*)?#\s*(\d+(?:\.\d+)?)\b/) ?? text.firstMatch(of: /(?i)^\s*issue\s+(\d+(?:\.\d+)?)\b/) else { return nil }
        return Double(m.1)
    }
}
