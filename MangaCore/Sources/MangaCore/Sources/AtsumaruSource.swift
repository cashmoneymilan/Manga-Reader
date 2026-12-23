import Foundation

/// https://atsu.moe (Atsumaru): English-only reader with a public JSON API (Typesense search).
/// Behind Cloudflare but plain requests are not challenged (31 Oct 2026). Images and covers are
/// served from cdn.atsu.moe (the same paths on atsu.moe answer 410/301).
public struct AtsumaruSource: MangaSource {
    public static let sourceID: SourceID = "atsumaru"
    public static let defaultBaseURL = URL(string: "https://atsu.moe")!
    public static let cdnURL = URL(string: "https://cdn.atsu.moe")!

    public let id = AtsumaruSource.sourceID
    public let name = "Atsumaru"
    public let baseURL: URL
    public var imageHeaders: [String: String] { ["Referer": "https://atsu.moe/"] }
    private let client: any HTTPClient

    private static let json = ["Accept": "application/json"]

    public init(client: any HTTPClient = URLSessionHTTPClient(), baseURL: URL = AtsumaruSource.defaultBaseURL) {
        self.client = client
        self.baseURL = baseURL
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        let url = Parsing.url(baseURL, path: "collections/manga/documents/search", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "query_by", value: "title,englishTitle,otherNames"),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "include_fields", value: "id,title,englishTitle,poster,type,isAdult"),
        ])
        return try Self.parseSearch(data: try await client.get(url, headers: Self.json), baseURL: baseURL)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        let pageURL = Parsing.url(baseURL, path: "api/manga/page", query: [URLQueryItem(name: "id", value: manga.id)])
        let chaptersURL = Parsing.url(baseURL, path: "api/manga/allChapters", query: [URLQueryItem(name: "mangaId", value: manga.id)])
        async let page = client.get(pageURL, headers: Self.json)
        async let list = client.get(chaptersURL, headers: Self.json)
        return try Self.parseSeries(data: try await page, chapters: try await list, summary: manga, baseURL: baseURL)
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        // Chapter ids are stored as "<mangaId>/<chapterId>".
        let parts = chapter.id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw SourceError.parse("Atsumaru: bad chapter id \(chapter.id)") }
        let url = Parsing.url(baseURL, path: "api/read/chapter", query: [
            URLQueryItem(name: "mangaId", value: parts[0]), URLQueryItem(name: "chapterId", value: parts[1]),
        ])
        return try Self.parseChapter(data: try await client.get(url, headers: Self.json), headers: imageHeaders)
    }

    // MARK: Parsing

    private struct SearchResponse: Decodable {
        struct Hit: Decodable { let document: Doc }
        struct Doc: Decodable {
            let id: String
            let title: String
            let englishTitle: String?
            let poster: String?
            let isAdult: Bool?
        }
        let hits: [Hit]
    }

    public static func parseSearch(data: Data, baseURL: URL = defaultBaseURL) throws -> [MangaSummary] {
        let response = try decode(SearchResponse.self, from: data)
        var seen = Set<String>()
        return response.hits.compactMap { hit in
            let d = hit.document
            guard d.isAdult != true, seen.insert(d.id).inserted,
                  let title = Parsing.nonEmpty(d.englishTitle) ?? Parsing.nonEmpty(d.title) else { return nil }
            return MangaSummary(sourceID: sourceID, id: d.id, title: title, coverURL: d.poster.flatMap(imageURL),
                                url: baseURL.appending(path: "manga/\(d.id)"))
        }
    }

    private struct PageResponse: Decodable {
        struct Manga: Decodable {
            struct Poster: Decodable { let image: String? }
            struct Named: Decodable { let name: String; let type: String? }
            struct Group: Decodable { let id: String; let name: String? }
            let id: String
            let scanlators: [Group]?
            let title: String?
            let englishTitle: String?
            let otherNames: [String]?
            let synopsis: String?
            let status: String?
            let poster: Poster?
            let authors: [Named]?
            let genres: [Named]?
        }
        let mangaPage: Manga
    }

    private struct ChaptersResponse: Decodable {
        struct Item: Decodable {
            let id: String
            let title: String?
            let number: Double?
            let createdAt: Double?
            let scanlationMangaId: String?
        }
        let chapters: [Item]
    }

    public static func parseSeries(data: Data, chapters chapterData: Data, summary: MangaSummary,
                                   baseURL: URL = defaultBaseURL) throws -> MangaDetails {
        let m = try decode(PageResponse.self, from: data).mangaPage
        let list = try decode(ChaptersResponse.self, from: chapterData).chapters
        let title = Parsing.nonEmpty(m.englishTitle) ?? Parsing.nonEmpty(m.title) ?? summary.title
        let cover = m.poster?.image.flatMap(imageURL) ?? summary.coverURL
        var authors: [String] = []
        for a in m.authors ?? [] where !authors.contains(a.name) { authors.append(a.name) }
        let alt = (m.otherNames ?? []).filter { $0 != title }
        // Some series carry several scanlation groups with the same chapters: keep one per number,
        // preferring groups in the order the site ranks them.
        let groups = m.scanlators ?? []
        let rank = Dictionary(groups.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let groupName = Dictionary(groups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var best: [Double: ChaptersResponse.Item] = [:]
        var seen = Set<String>()
        var unnumbered: [ChaptersResponse.Item] = []
        for c in list where seen.insert(c.id).inserted {
            guard let n = number(of: c) else { unnumbered.append(c); continue }
            let r = rank[c.scanlationMangaId ?? ""] ?? Int.max
            if let current = best[n], (rank[current.scanlationMangaId ?? ""] ?? Int.max) <= r { continue }
            best[n] = c
        }
        let chapters = (best.values + unnumbered).map { c -> Chapter in
            let label = Parsing.nonEmpty(c.title)
            // "Chapter 220" adds nothing; keep real titles ("Chapter 5: The Oath", "Side Story").
            let isPlain = label.map { $0.wholeMatch(of: /(?i)(?:chapter|ch\.?)\s*\d+(?:\.\d+)?/) != nil } ?? true
            return Chapter(sourceID: sourceID, id: "\(m.id)/\(c.id)",
                           url: baseURL.appending(path: "read/\(m.id)/\(c.id)"),
                           number: number(of: c), title: isPlain ? nil : label, language: "en",
                           scanlator: c.scanlationMangaId.flatMap { groupName[$0] ?? nil },
                           uploadedAt: c.createdAt.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
        let fixed = MangaSummary(sourceID: sourceID, id: summary.id, title: title, coverURL: cover, url: summary.url)
        return MangaDetails(summary: fixed, altTitles: alt, description: Parsing.nonEmpty(m.synopsis), authors: authors,
                            status: PublicationStatus(parsing: m.status), genres: (m.genres ?? []).map(\.name),
                            chapters: Parsing.sortedAscending(chapters))
    }

    private static func number(of c: ChaptersResponse.Item) -> Double? {
        c.number ?? c.title.flatMap(Parsing.chapterNumber(inText:))
    }

    private struct ReadResponse: Decodable {
        struct Chapter: Decodable {
            struct PageItem: Decodable { let image: String; let number: Int? }
            let pages: [PageItem]
        }
        let readChapter: Chapter
    }

    public static func parseChapter(data: Data, headers: [String: String] = ["Referer": "https://atsu.moe/"]) throws -> [Page] {
        let pages = try decode(ReadResponse.self, from: data).readChapter.pages
        let ordered = pages.enumerated().sorted { ($0.element.number ?? $0.offset) < ($1.element.number ?? $1.offset) }
        return ordered.compactMap { imageURL($0.element.image) }
            .enumerated().map { Page(index: $0.offset, imageURL: $0.element, headers: headers) }
    }

    /// "/static/posters/x.jpg", "posters/x.jpg" or an absolute URL -> https://cdn.atsu.moe/static/...
    static func imageURL(_ raw: String) -> URL? {
        if raw.hasPrefix("http") || raw.hasPrefix("//") { return Parsing.absoluteURL(raw, base: cdnURL) }
        var path = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        if !path.hasPrefix("static/") { path = "static/" + path }
        return URL(string: path, relativeTo: cdnURL)?.absoluteURL
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch {
            throw SourceError.parse("Atsumaru: \(error)")
        }
    }
}
