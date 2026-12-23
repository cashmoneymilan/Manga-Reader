import Foundation
import SwiftSoup

/// https://mangapill.com: plain HTML, images on a CDN that checks the Referer.
public struct MangaPillSource: MangaSource {
    public static let sourceID: SourceID = "mangapill"
    public static let defaultBaseURL = URL(string: "https://mangapill.com")!

    public let id = MangaPillSource.sourceID
    public let name = "MangaPill"
    public let baseURL: URL
    public var imageHeaders: [String: String] { ["Referer": "https://mangapill.com/"] }
    private let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = MangaPillSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let url = Parsing.url(baseURL, path: "search", query: [URLQueryItem(name: "q", value: query)])
        return try Self.parseSearch(html: try await client.getString(url), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        try Self.parseSeries(html: try await client.getString(manga.url), summary: manga, baseURL: baseURL)
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        try Self.parseChapter(html: try await client.getString(chapter.url), headers: imageHeaders)
    }

    /// The "Trending Mangas" grid on the home page.
    public func trending() async throws -> [MangaSummary] {
        try Self.parseTrending(html: try await client.getString(baseURL), baseURL: baseURL)
    }

    /// The "New Chapters" grid on the home page: latest English releases across the site.
    public func latestReleases() async throws -> [LatestRelease] {
        try Self.parseLatest(html: try await client.getString(baseURL), baseURL: baseURL)
    }

    // MARK: Parsing

    public static func parseLatest(html: String, baseURL: URL = defaultBaseURL) throws -> [LatestRelease] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let heading = try doc.select("h4").array().first(where: { try $0.text() == "New Chapters" }),
              let grid = try heading.nextElementSibling() ?? heading.parent()?.nextElementSibling() else { return [] }
        let iso = ISO8601DateFormatter()
        var out: [LatestRelease] = []
        var seen = Set<String>()
        for card in grid.children() {
            guard let mangaLink = try card.select("a[href^=/manga/]").first(),
                  let mangaURL = Parsing.absoluteURL(try mangaLink.attr("href"), base: baseURL),
                  let mangaID = mangaID(from: mangaURL), seen.insert(mangaID).inserted,
                  let title = Parsing.nonEmpty(try mangaLink.text()) else { continue }
            let cover = try card.select("img[data-src]").first().flatMap { Parsing.absoluteURL(try $0.attr("data-src"), base: baseURL) }
            let number = Parsing.chapterNumber(inText: (try? card.select("a[href^=/chapters/] div").first()?.text()).flatMap { $0 }?.replacingOccurrences(of: "#", with: "Chapter ") ?? "")
            let date = (try? card.select("time-ago").first()?.attr("datetime")).flatMap { $0 }.flatMap { iso.date(from: $0) }
            out.append(LatestRelease(manga: MangaSummary(sourceID: sourceID, id: mangaID, title: title, coverURL: cover, url: mangaURL),
                                     chapterNumber: number, releasedAt: date))
        }
        return out
    }

    public static func parseTrending(html: String, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let heading = try doc.select("h4").array().first(where: { try $0.text().contains("Trending") }),
              let grid = try heading.parent()?.nextElementSibling() else { return [] }
        return try parseSearch(html: try grid.outerHtml(), baseURL: baseURL)
    }

    public static func parseSearch(html: String, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        var results: [MangaSummary] = []
        var seen = Set<String>()
        for card in try doc.select("div.grid > div") {
            guard let link = try card.select("a[href^=/manga/]").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL),
                  let mangaID = mangaID(from: url), !seen.contains(mangaID) else { continue }
            let titleText = try card.select("div.font-black").first()?.text()
                ?? card.select("a[href^=/manga/]").last()?.text() ?? ""
            guard let title = Parsing.nonEmpty(titleText) else { continue }
            let cover = try card.select("img[data-src]").first().flatMap { Parsing.absoluteURL(try $0.attr("data-src"), base: baseURL) }
            seen.insert(mangaID)
            let type = try card.select("div.bg-purple-500").first().map { try $0.text() }
            results.append(MangaSummary(sourceID: sourceID, id: mangaID, title: title, coverURL: cover, url: url, kind: kind(type: type)))
        }
        return results
    }

    public static func parseSeries(html: String, summary: MangaSummary, baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let h1 = try doc.select("h1").first() else { throw SourceError.parse("MangaPill: no title on series page") }
        let title = Parsing.nonEmpty(try h1.text()) ?? summary.title
        let cover = try doc.select("div.container img[data-src]").first()
            .flatMap { Parsing.absoluteURL(try $0.attr("data-src"), base: baseURL) } ?? summary.coverURL
        let altTitles = try h1.parent()?.select("div.text-sm").array().compactMap { Parsing.nonEmpty(try $0.text()) } ?? []

        var status: String?
        for label in try doc.select("label") where try label.text() == "Status" {
            status = try label.nextElementSibling()?.text()
        }
        let genres = try doc.select("a[href^=/search?genre=]").array().compactMap { Parsing.nonEmpty(try $0.text()) }
        let description = try doc.select("p.text-sm").first().map { try Parsing.multilineText($0) }

        var chapters: [Chapter] = []
        for link in try doc.select("#chapters a[href^=/chapters/]") {
            guard let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL) else { continue }
            let text = Parsing.clean(try link.text())
            // /chapters/4741-10220000/vinland-saga-chapter-220
            let chapterID = url.pathComponents.dropFirst(2).first ?? url.path
            chapters.append(Chapter(sourceID: sourceID, id: chapterID, url: url,
                                    number: Parsing.chapterNumber(inText: text), title: nil))
        }
        let fixed = MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url, kind: summary.kind)
        return MangaDetails(summary: fixed, altTitles: altTitles, description: description, authors: [],
                            status: PublicationStatus(parsing: status), genres: genres,
                            chapters: Parsing.sortedAscending(chapters))
    }

    public static func parseChapter(html: String, headers: [String: String] = ["Referer": "https://mangapill.com/"]) throws -> [Page] {
        let doc = try SwiftSoup.parse(html, defaultBaseURL.absoluteString)
        var images = try doc.select("img.js-page[data-src]").array()
        if images.isEmpty { images = try doc.select("chapter-page img[data-src], picture img[data-src]").array() }
        return try images.compactMap { Parsing.absoluteURL(try $0.attr("data-src"), base: defaultBaseURL) }
            .enumerated().map { Page(index: $0.offset, imageURL: $0.element, headers: headers) }
    }

    /// The purple type badge on search cards: "manga", "manhwa", "manhua", "doujinshi", "novel", "one-shot".
    /// Novels stay untagged here: MangaPill serves them as page images, not text.
    static func kind(type: String?) -> MediaKind? {
        switch type?.lowercased().trimmingCharacters(in: .whitespaces) {
        case "manhwa", "manhua": .webtoon
        case "doujinshi": .doujinshi
        default: nil
        }
    }

    static func mangaID(from url: URL) -> String? {
        let parts = url.pathComponents  // ["/", "manga", "4741", "vinland-saga"]
        guard parts.count >= 3, parts[1] == "manga" else { return nil }
        return parts[2]
    }
}
