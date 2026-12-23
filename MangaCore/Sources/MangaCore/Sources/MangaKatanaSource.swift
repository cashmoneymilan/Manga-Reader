import Foundation
import SwiftSoup

/// https://mangakatana.com: page list lives in a JS array in the chapter HTML.
public struct MangaKatanaSource: MangaSource {
    public static let sourceID: SourceID = "mangakatana"
    public static let defaultBaseURL = URL(string: "https://mangakatana.com")!

    /// MangaKatana answers searches sent less than ~2 s apart with an empty 200 body.
    static let searchGate = RequestGate(interval: .milliseconds(2200))

    public let id = MangaKatanaSource.sourceID
    public let name = "MangaKatana"
    public let baseURL: URL
    public var imageHeaders: [String: String] { ["Referer": "https://mangakatana.com/"] }
    private let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = MangaKatanaSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = "/"
        comps.queryItems = [URLQueryItem(name: "search", value: query), URLQueryItem(name: "search_by", value: "book_name")]
        for _ in 0..<3 {
            try await Self.searchGate.wait()
            let html = try await client.getString(comps.url!)
            if !html.isEmpty { return Self.dropUnrelated(try Self.parseSearch(html: html, baseURL: baseURL), query: query) }
        }
        throw SourceError.parse("MangaKatana: empty search response (throttled)")
    }

    /// With no match, MangaKatana answers with a list of unrelated popular series. If nothing shares
    /// a word with the query, treat it as "no results".
    static func dropUnrelated(_ results: [MangaSummary], query: String) -> [MangaSummary] {
        let words = Set(Aggregator.normalize(query).split(separator: " ").filter { $0.count >= 2 })
        guard !words.isEmpty else { return results }
        let related = results.contains { r in
            let t = Aggregator.normalize(r.title)
            return words.contains { t.contains($0) }
        }
        return related ? results : []
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        try Self.parseSeries(html: try await client.getString(manga.url), summary: manga, baseURL: baseURL)
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        try Self.parseChapter(html: try await client.getString(chapter.url), headers: imageHeaders)
    }

    // MARK: Parsing

    /// Handles both the results list and the series page the search redirects to on a single exact match.
    public static func parseSearch(html: String, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        if try !doc.select("#single_book").isEmpty() {
            let canonical = try doc.select("link[rel=canonical]").first()?.attr("href") ?? ""
            guard let url = Parsing.absoluteURL(canonical, base: baseURL),
                  let title = Parsing.nonEmpty(try doc.select("#single_book h1.heading").first()?.text()) else { return [] }
            let cover = try doc.select("#single_book .cover img").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) }
            return [MangaSummary(sourceID: sourceID, id: mangaID(from: url), title: title, coverURL: cover, url: url)]
        }
        var results: [MangaSummary] = []
        var seen = Set<String>()
        for item in try doc.select("#book_list > div.item") {
            guard let link = try item.select("h3.title a").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL),
                  let title = Parsing.nonEmpty(try link.text()) else { continue }
            let mangaID = mangaID(from: url)
            guard seen.insert(mangaID).inserted else { continue }
            let cover = try item.select(".wrap_img img").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) }
            results.append(MangaSummary(sourceID: sourceID, id: mangaID, title: title, coverURL: cover, url: url))
        }
        return results
    }

    public static func parseSeries(html: String, summary: MangaSummary, baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let book = try doc.select("#single_book").first() else {
            throw SourceError.parse("MangaKatana: no #single_book on series page")
        }
        let title = Parsing.nonEmpty(try book.select("h1.heading").first()?.text()) ?? summary.title
        let cover = try book.select(".cover img").first().flatMap { Parsing.absoluteURL(try $0.attr("src"), base: baseURL) } ?? summary.coverURL
        let altTitles = (try book.select(".alt_name").first()?.text() ?? "")
            .split(separator: ";").compactMap { Parsing.nonEmpty(String($0)) }
        let authors = try book.select(".authors a").array().compactMap { Parsing.nonEmpty(try $0.text()) }
        let genres = try book.select(".genres a").array().compactMap { Parsing.nonEmpty(try $0.text()) }
        let status = try book.select(".value.status").first()?.text()
        let description = try book.select(".summary p").first().map { try Parsing.multilineText($0) }

        var chapters: [Chapter] = []
        for row in try doc.select(".chapters table tr") {
            guard let link = try row.select(".chapter a").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL) else { continue }
            let text = Parsing.clean(try link.text())
            let number = Parsing.chapterNumber(inPath: url.path) ?? Parsing.chapterNumber(inText: text)
            let chapterTitle = text.replacing(/^(?i)chapter\s*[\d.]+\s*:?\s*/, with: "")
            let uploaded = try row.select(".update_time").first().flatMap { Parsing.date(try $0.text(), format: "MMM-dd-yyyy") }
            chapters.append(Chapter(sourceID: sourceID, id: url.path.replacingOccurrences(of: "/manga/", with: ""),
                                    url: url, number: number, title: Parsing.nonEmpty(chapterTitle), uploadedAt: uploaded))
        }
        let fixed = MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url)
        return MangaDetails(summary: fixed, altTitles: altTitles, description: description, authors: authors,
                            status: PublicationStatus(parsing: status), genres: genres,
                            chapters: Parsing.sortedAscending(chapters))
    }

    /// Reads `var thzq=['...','...']`. Falls back to the longest JS array of image URLs if the name changes.
    public static func parseChapter(html: String, headers: [String: String] = ["Referer": "https://mangakatana.com/"]) throws -> [Page] {
        var best: [String] = []
        var named: [String]?
        for match in html.matches(of: /var\s+(\w+)\s*=\s*\[([^\]]*)\]/) {
            let urls = match.2.matches(of: /['"](https?:\/\/[^'"]+)['"]/).map { String($0.1) }
            if match.1 == "thzq" { named = urls }
            if urls.count > best.count { best = urls }
        }
        let urls = (named?.isEmpty == false ? named : nil) ?? best
        return urls.compactMap { URL(string: $0) }.enumerated().map { Page(index: $0.offset, imageURL: $0.element, headers: headers) }
    }

    /// `https://mangakatana.com/manga/one-piece.49` -> `one-piece.49`
    static func mangaID(from url: URL) -> String {
        url.pathComponents.count >= 3 && url.pathComponents[1] == "manga" ? url.pathComponents[2] : url.path
    }
}
