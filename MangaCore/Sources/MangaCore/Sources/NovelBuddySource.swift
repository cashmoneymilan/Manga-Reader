import Foundation
import SwiftSoup

/// https://novelbuddy.me: light and web novels. Search and chapter lists come from its JSON API
/// (api.novelbuddy.me); series details and chapter text from the `__NEXT_DATA__` JSON in the pages.
public struct NovelBuddySource: MangaSource {
    public static let sourceID: SourceID = "novelbuddy"
    public static let defaultBaseURL = URL(string: "https://novelbuddy.me")!
    public static let apiURL = URL(string: "https://api.novelbuddy.me")!

    public let id = NovelBuddySource.sourceID
    public let name = "NovelBuddy"
    public let baseURL: URL
    public var imageHeaders: [String: String] { ["Referer": "https://novelbuddy.me/"] }
    private let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = NovelBuddySource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let url = Parsing.url(Self.apiURL, path: "titles/search", query: [URLQueryItem(name: "q", value: query)])
        return try Self.parseSearch(json: try await client.get(url), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        let chaptersURL = Self.apiURL.appending(path: "titles/\(manga.id)/chapters")
        async let page = try? client.getString(manga.url)
        let chapters = try Self.parseChapters(json: try await client.get(chaptersURL), baseURL: baseURL)
        return Self.parseSeries(html: await page, summary: manga, chapters: chapters)
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        let text = try Self.parseChapter(html: try await client.getString(chapter.url))
        return text.isEmpty ? [] : [Page(index: 0, imageURL: chapter.url, text: text)]
    }

    // MARK: Parsing

    struct SearchResponse: Decodable {
        struct DataBox: Decodable { let items: [Item] }
        struct Item: Decodable {
            let id: String
            let url: String
            let name: String
            let cover: String?
        }
        let data: DataBox
    }

    struct ChaptersResponse: Decodable {
        struct DataBox: Decodable { let chapters: [Item] }
        struct Item: Decodable {
            let id: String
            let url: String
            let name: String
            let number: Double?
            let updated_at: String?
        }
        let data: DataBox
    }

    public static func parseSearch(json: Data, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let items = try JSONDecoder().decode(SearchResponse.self, from: json).data.items
        return items.compactMap { item in
            let title = Parsing.clean(item.name)
            // Machine translations ("MTL - Lord of the Mysteries") are unreadable next to the real ones.
            guard !title.isEmpty, !title.lowercased().hasPrefix("mtl"),
                  let url = Parsing.absoluteURL(item.url, base: baseURL) else { return nil }
            return MangaSummary(sourceID: sourceID, id: item.id, title: title,
                                coverURL: item.cover.flatMap { Parsing.absoluteURL($0, base: baseURL) },
                                url: url, kind: .novel)
        }
    }

    /// The API lists newest first; `number` is the site's running order (1 = first chapter).
    public static func parseChapters(json: Data, baseURL: URL = defaultBaseURL) throws -> [Chapter] {
        let items = try JSONDecoder().decode(ChaptersResponse.self, from: json).data.chapters
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let chapters = items.reversed().enumerated().compactMap { i, item -> Chapter? in
            guard let url = Parsing.absoluteURL(item.url, base: baseURL) else { return nil }
            return Chapter(sourceID: sourceID, id: item.id, url: url, number: item.number ?? Double(i + 1),
                           title: NovelText.chapterTitle(item.name), uploadedAt: item.updated_at.flatMap { iso.date(from: $0) })
        }
        return Parsing.sortedAscending(chapters)
    }

    static func nextData(_ html: String) throws -> [String: Any] {
        guard let start = html.range(of: #"<script id="__NEXT_DATA__" type="application/json">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let obj = try JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              let props = obj["props"] as? [String: Any], let page = props["pageProps"] as? [String: Any]
        else { throw SourceError.parse("NovelBuddy: no page data") }
        return page
    }

    /// Series facts from the series page (nil page = just the chapter list).
    public static func parseSeries(html: String?, summary: MangaSummary, chapters: [Chapter]) -> MangaDetails {
        var details = MangaDetails(summary: summary, chapters: chapters)
        guard let html, let page = try? nextData(html), let manga = page["initialManga"] as? [String: Any] else { return details }
        let title = (manga["name"] as? String).flatMap(Parsing.nonEmpty) ?? summary.title
        let cover = (manga["cover"] as? String).flatMap { Parsing.absoluteURL($0, base: defaultBaseURL) } ?? summary.coverURL
        details.summary = MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url, kind: .novel)
        if let html = manga["summary"] as? String, let paras = try? NovelText.paragraphs(html: html) {
            details.description = paras.map(NovelText.plain).joined(separator: "\n\n")
        }
        details.authors = (manga["authors"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        details.genres = (manga["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        details.status = PublicationStatus(parsing: manga["status"] as? String)
        details.altTitles = (manga["altNames"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.filter { $0 != title }
        return details
    }

    public static func parseChapter(html: String) throws -> [String] {
        let page = try nextData(html)
        guard let chapter = page["initialChapter"] as? [String: Any], let content = chapter["content"] as? String else {
            throw SourceError.parse("NovelBuddy: no chapter content")
        }
        return try NovelText.paragraphs(html: content)
    }
}
