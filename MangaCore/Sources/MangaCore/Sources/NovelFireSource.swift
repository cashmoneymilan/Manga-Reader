import Foundation
import SwiftSoup

/// https://novelfire.net: light and web novels, plain HTML. The chapter list is split into pages of
/// 100 and the site rate-limits after about a dozen quick requests, so only the first and last list pages
/// are read; the chapters in between follow its fixed `/chapter-<n>` scheme. Chapter pages on novelfire.net now redirect through a script page to its
/// mirror novelphoenix.com (same slugs), so the text is read from there.
public struct NovelFireSource: MangaSource {
    public static let sourceID: SourceID = "novelfire"
    public static let defaultBaseURL = URL(string: "https://novelfire.net")!
    public static let mirrorURL = URL(string: "https://novelphoenix.com")!

    public let id = NovelFireSource.sourceID
    public let name = "NovelFire"
    public let baseURL: URL
    public var imageHeaders: [String: String] { ["Referer": "https://novelfire.net/"] }
    private let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = NovelFireSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let url = Parsing.url(baseURL, path: "search", query: [URLQueryItem(name: "keyword", value: query)])
        return try Self.parseSearch(html: try await client.getString(url), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        let listURL = manga.url.appending(path: "chapters")
        async let seriesHTML = client.getString(manga.url)
        let first = try await client.getString(listURL)
        let lastPage = try Self.lastPage(html: first)
        var details = try Self.parseSeries(html: try await seriesHTML, summary: manga, baseURL: baseURL)
        var last: [Chapter] = []
        if lastPage > 1 {
            var comps = URLComponents(url: listURL, resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "page", value: String(lastPage))]
            last = (try? Self.parseChapterList(html: try await client.getString(comps.url!), baseURL: baseURL)) ?? []
        }
        details.chapters = Self.fullList(first: try Self.parseChapterList(html: first, baseURL: baseURL), last: last,
                                         count: try Self.chapterCount(html: try await seriesHTML), slug: manga.id, baseURL: baseURL)
        return details
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        var text: [String] = []
        if let mirror = Self.mirrorURL(for: chapter.url) {
            text = (try? Self.parseChapter(html: try await client.getString(mirror))) ?? []
        }
        if text.isEmpty { text = try Self.parseChapter(html: try await client.getString(chapter.url)) }
        return text.isEmpty ? [] : [Page(index: 0, imageURL: chapter.url, text: text)]
    }

    /// novelfire.net/book/<slug>/chapter-<n> → novelphoenix.com/novel/<slug>/chapter-<n>
    static func mirrorURL(for url: URL) -> URL? {
        let parts = url.pathComponents   // ["/", "book", slug, "chapter-1"]
        guard parts.count >= 4, parts[1] == "book" else { return nil }
        return mirrorURL.appending(path: "novel/\(parts[2])/\(parts[3])")
    }

    // MARK: Parsing

    public static func parseSearch(html: String, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        try doc.select("section.popular-novels").remove()
        var out: [MangaSummary] = []
        var seen = Set<String>()
        for item in try doc.select("li.novel-item") {
            guard let link = try item.select("a[href*=/book/]").first(),
                  let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL),
                  let slug = slug(from: url), seen.insert(slug).inserted else { continue }
            let title = try Parsing.nonEmpty(item.select(".novel-title").first()?.text()) ?? Parsing.nonEmpty(link.attr("title"))
            guard let title else { continue }
            let img = try item.select("img").first()
            let src = try img.map { try $0.hasAttr("data-src") ? $0.attr("data-src") : $0.attr("src") }
            out.append(MangaSummary(sourceID: sourceID, id: slug, title: title,
                                    coverURL: src.flatMap { Parsing.absoluteURL($0, base: baseURL) },
                                    url: baseURL.appending(path: "book/\(slug)"), kind: .novel))
        }
        return out
    }

    public static func parseSeries(html: String, summary: MangaSummary, baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        guard let h1 = try doc.select("h1.novel-title, h1").first() else { throw SourceError.parse("NovelFire: no title") }
        let title = Parsing.nonEmpty(try h1.text()) ?? summary.title
        let cover = try doc.select("meta[property=og:image]").first().flatMap { Parsing.absoluteURL(try $0.attr("content"), base: baseURL) }
            ?? summary.coverURL
        let authors = try doc.select(".author [itemprop=author]").array().compactMap { Parsing.nonEmpty(try $0.text()) }
        let genres = try doc.select(".categories a").array().compactMap { Parsing.nonEmpty(try $0.text()) }
        var status: String?
        for span in try doc.select(".header-stats span") where try span.select("small").text() == "Status" {
            status = try span.select("strong").text()
        }
        let description = try doc.select(".summary .content").first().map { el -> String in
            try el.select(".expand").remove()
            return try NovelText.paragraphs(in: el).map(NovelText.plain).joined(separator: "\n\n")
        }
        let alt = try doc.select(".alternative-title").array().compactMap { Parsing.nonEmpty(try $0.text()) }
        return MangaDetails(summary: MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url, kind: .novel),
                            altTitles: alt, description: description, authors: authors,
                            status: PublicationStatus(parsing: status), genres: genres)
    }

    public static func parseChapterList(html: String, baseURL: URL = defaultBaseURL) throws -> [Chapter] {
        let doc = try SwiftSoup.parse(html, baseURL.absoluteString)
        var out: [Chapter] = []
        for link in try doc.select("ul.chapter-list li a[href]") {
            guard let url = Parsing.absoluteURL(try link.attr("href"), base: baseURL) else { continue }
            let number = Double(try link.select(".chapter-no").text().trimmingCharacters(in: .whitespaces))
                ?? Parsing.chapterNumber(inText: url.lastPathComponent.replacingOccurrences(of: "-", with: " "))
            let name = try Parsing.nonEmpty(link.select(".chapter-title").text()) ?? Parsing.nonEmpty(link.attr("title")) ?? ""
            let date = Parsing.date(try link.select("time").attr("datetime"), format: "yyyy-MM-dd HH:mm:ss")
            out.append(Chapter(sourceID: sourceID, id: url.lastPathComponent, url: url, number: number,
                               title: NovelText.chapterTitle(name), uploadedAt: date))
        }
        return out
    }

    /// "1432 Chapters" in the series page header.
    static func chapterCount(html: String) throws -> Int? {
        let doc = try SwiftSoup.parse(html)
        for span in try doc.select(".header-stats span") where try span.select("small").text() == "Chapters" {
            return Int(try span.select("strong").text().filter(\.isNumber))
        }
        return nil
    }

    /// The first and last list pages as listed, with `/chapter-<n>` filled in for every number between.
    static func fullList(first: [Chapter], last: [Chapter], count: Int?, slug: String, baseURL: URL = defaultBaseURL) -> [Chapter] {
        var byNumber: [Double: Chapter] = [:]
        for c in first + last { if let n = c.number, byNumber[n] == nil { byNumber[n] = c } }
        let top = max(count ?? 0, Int(last.compactMap(\.number).max() ?? 0))
        let known = Int(first.compactMap(\.number).max() ?? 0)
        if top > known {
            for n in (known + 1)...top where byNumber[Double(n)] == nil {
                let url = baseURL.appending(path: "book/\(slug)/chapter-\(n)")
                byNumber[Double(n)] = Chapter(sourceID: sourceID, id: "chapter-\(n)", url: url, number: Double(n))
            }
        }
        return byNumber.keys.sorted().compactMap { byNumber[$0] } + first.filter { $0.number == nil }
    }

    /// Highest `?page=` in the chapter list's pagination (1 when there's none).
    static func lastPage(html: String) throws -> Int {
        let doc = try SwiftSoup.parse(html)
        let pages = try doc.select(".pagination a[href*=page=]").array().compactMap { a -> Int? in
            guard let comps = URLComponents(string: try a.attr("href")) else { return nil }
            return comps.queryItems?.first { $0.name == "page" }?.value.flatMap(Int.init)
        }
        return min(pages.max() ?? 1, 60)
    }

    public static func parseChapter(html: String) throws -> [String] {
        let doc = try SwiftSoup.parse(html)
        guard let content = try doc.select("#content").first() else { return [] }
        try content.select("h1, h2, h3, h4").remove()
        return try NovelText.paragraphs(in: content)
    }

    static func slug(from url: URL) -> String? {
        let parts = url.pathComponents
        guard parts.count >= 3, parts[1] == "book" else { return nil }
        return parts[2]
    }
}
