import Foundation
import SwiftSoup

/// https://weebcentral.com: HTMX site with a large English library (incl. official translations).
/// Behind Cloudflare, but plain requests with a browser User-Agent are not challenged (31 Oct 2026);
/// the apps still route it through `CloudflareAwareClient` in case that changes.
/// Images are on separate CDNs (e.g. hot.planeptune.us) that only want a Referer.
public struct WeebCentralSource: MangaSource {
    public static let sourceID: SourceID = "weebcentral"
    public static let defaultBaseURL = URL(string: "https://weebcentral.com")!

    public let id = WeebCentralSource.sourceID
    public let name = "Weeb Central"
    public let baseURL: URL
    public var imageHeaders: [String: String] { ["Referer": "https://weebcentral.com/"] }
    private let client: any HTTPClient

    /// HTMX fragments are served for these requests.
    private static let htmx = ["HX-Request": "true"]

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = WeebCentralSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let url = Parsing.url(baseURL, path: "search/data", query: [
            URLQueryItem(name: "author", value: ""),
            URLQueryItem(name: "text", value: query),
            URLQueryItem(name: "sort", value: "Best Match"),
            URLQueryItem(name: "order", value: "Descending"),
            URLQueryItem(name: "official", value: "Any"),
            URLQueryItem(name: "anime", value: "Any"),
            URLQueryItem(name: "adult", value: "False"),   // content rating filter
            URLQueryItem(name: "display_mode", value: "Full Display"),
        ])
        return try Self.parseSearch(html: try await client.getString(url, headers: Self.htmx), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        let page = try await client.getString(manga.url)
        var details = try Self.parseSeries(html: page, summary: manga, baseURL: baseURL)
        // The series page only lists the newest few chapters; the full list is a separate fragment.
        let listURL = baseURL.appending(path: "series/\(manga.id)/full-chapter-list")
        let list = try await client.getString(listURL, headers: Self.htmx)
        details.chapters = try Self.parseChapterList(html: list, baseURL: baseURL)
        return details
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        let url = Parsing.url(baseURL, path: "chapters/\(chapter.id)/images", query: [
            URLQueryItem(name: "is_prev", value: "False"),
            URLQueryItem(name: "current_page", value: "1"),
            URLQueryItem(name: "reading_style", value: "long_strip"),
        ])
        return try Self.parseChapter(html: try await client.getString(url, headers: Self.htmx), headers: imageHeaders)
    }

    // MARK: Parsing

    public static func parseSearch(html: String, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let doc = try SwiftSoup.parseBodyFragment(html, baseURL.absoluteString)
        var results: [MangaSummary] = []
        var seen = Set<String>()
        for card in try doc.select("article") where card.parent()?.tagName() != "a" {
            guard let link = try card.select("a[href*=/series/]").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL),
                  let seriesID = seriesID(from: url), !seen.contains(seriesID) else { continue }
            // Title: the text link in the details column, else the cover's alt text ("X cover").
            var title = try card.select("a.link[href*=/series/]").first().map { try $0.text() }
            if Parsing.nonEmpty(title) == nil, let alt = try card.select("img[alt]").first()?.attr("alt") {
                title = alt.hasSuffix(" cover") ? String(alt.dropLast(" cover".count)) : alt
            }
            guard let name = Parsing.nonEmpty(title) else { continue }
            let cover = try card.select("img[src]").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) }
            seen.insert(seriesID)
            results.append(MangaSummary(sourceID: sourceID, id: seriesID, title: name, coverURL: cover, url: url))
        }
        return results
    }

    /// Metadata from the series page. Its chapter list is partial; `details` replaces it with the full list.
    public static func parseSeries(html: String, summary: MangaSummary, baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let h1 = try doc.select("main h1").first() else { throw SourceError.parse("Weeb Central: no title on series page") }
        let title = Parsing.nonEmpty(try h1.text()) ?? summary.title
        let cover = try doc.select("main picture img[src]").first()
            .flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) } ?? summary.coverURL

        var authors: [String] = []
        var genres: [String] = []
        var status: String?
        for item in try doc.select("main ul li") {
            guard let label = try item.select("strong").first()?.text() else { continue }
            let links = try item.select("a").array().compactMap { Parsing.nonEmpty(try $0.text()) }
            switch label.lowercased() {
            case let l where l.hasPrefix("author"): authors = links
            case let l where l.hasPrefix("tag"): genres = links
            case let l where l.hasPrefix("status"): status = links.first
            default: break
            }
        }
        let description = try doc.select("main li p").first().map { try Parsing.multilineText($0) }
        let fixed = MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url)
        return MangaDetails(summary: fixed, description: description, authors: authors,
                            status: PublicationStatus(parsing: status), genres: genres,
                            chapters: try parseChapterList(html: html, baseURL: baseURL))
    }

    /// The `full-chapter-list` fragment (also matches the partial list on the series page).
    public static func parseChapterList(html: String, baseURL: URL = defaultBaseURL) throws -> [Chapter] {
        let doc = try SwiftSoup.parseBodyFragment(html, baseURL.absoluteString)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var chapters: [Chapter] = []
        var seen = Set<String>()
        for link in try doc.select("a[href*=/chapters/]") {
            guard let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL),
                  let chapterID = url.pathComponents.last, url.pathComponents.count == 3,
                  seen.insert(chapterID).inserted else { continue }
            let fullText = Parsing.clean(try link.text())
            let label = Parsing.nonEmpty(try link.select("span.grow > span").first()?.text()) ?? fullText
            let date = (try? link.select("time[datetime]").first()?.attr("datetime")).flatMap { $0 }.flatMap { iso.date(from: $0) }
            let number = chapterNumber(label)
            chapters.append(Chapter(sourceID: sourceID, id: chapterID, url: url, number: number,
                                    title: number == nil ? label : nil, language: "en", uploadedAt: date))
        }
        return Parsing.sortedAscending(chapters)
    }

    public static func parseChapter(html: String, headers: [String: String] = ["Referer": "https://weebcentral.com/"]) throws -> [Page] {
        let doc = try SwiftSoup.parseBodyFragment(html, defaultBaseURL.absoluteString)
        return try doc.select("img[src]").array()
            .compactMap { Parsing.absoluteURL(try $0.attr("src"), base: defaultBaseURL) }
            .filter { !$0.path.contains("/static/images/") }
            .enumerated().map { Page(index: $0.offset, imageURL: $0.element, headers: headers) }
    }

    /// "Chapter 21.5" -> 21.5; also "Episode 12", "#12", and "Kapitel 162" (Viz's English Monster uses it).
    static func chapterNumber(_ label: String) -> Double? {
        if let n = Parsing.chapterNumber(inText: label) { return n }
        guard let match = label.firstMatch(of: /(?i)(?:episode|ep\.?|kapitel|#)\s*(\d+(?:\.\d+)?)/) else { return nil }
        return Double(match.1)
    }

    static func seriesID(from url: URL) -> String? {
        let parts = url.pathComponents  // ["/", "series", "01J76XY7FQY59WRK2YWX5T4E5N", "Vinland-Saga"]
        guard parts.count >= 3, parts[1] == "series" else { return nil }
        return parts[2]
    }
}
