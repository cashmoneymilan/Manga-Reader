import Foundation

/// https://mangadex.org via its public JSON API.
public struct MangaDexSource: MangaSource, BrowsableSource {
    public static let sourceID: SourceID = "mangadex"
    public static let defaultBaseURL = URL(string: "https://api.mangadex.org")!
    static let siteURL = URL(string: "https://mangadex.org")!
    static let coversURL = URL(string: "https://uploads.mangadex.org/covers")!
    static let safeContentRatings = ["safe", "suggestive"]
    /// Format tags (GET /manga/tag).
    static let doujinshiTag = "b13b2a48-c720-44a9-9c77-39c9979373fb"
    static let longStripTag = "3e2b8dae-350e-4ab8-a8ce-016e844b9f0d"

    public let id: SourceID
    public let name: String
    public let baseURL: URL
    public let contentRatings: [String]
    public var imageHeaders: [String: String] { [:] }
    /// MangaDex's API turns away browser User-Agents (302 to its site since Nov 2026), so it gets its own name.
    public static let apiHeaders = ["User-Agent": "Manga/1.0 (personal reader; iOS)"]
    let client: any HTTPClient

    public init(client: any HTTPClient = URLSessionHTTPClient(),
                baseURL: URL = MangaDexSource.defaultBaseURL,
                id: SourceID = MangaDexSource.sourceID,
                name: String = "MangaDex") {
        self.client = client
        self.baseURL = baseURL
        self.id = id
        self.name = name
        self.contentRatings = Self.safeContentRatings
    }

    public func popular() async throws -> [MangaSummary] { try await browse(order: "followedCount") }
    public func newest() async throws -> [MangaSummary] { try await browse(order: "latestUploadedChapter") }

    /// Titles with English chapters, by `order` (descending).
    func browse(order: String) async throws -> [MangaSummary] {
        var items = [
            URLQueryItem(name: "limit", value: "24"),
            URLQueryItem(name: "includes[]", value: "cover_art"),
            URLQueryItem(name: "order[\(order)]", value: "desc"),
            URLQueryItem(name: "availableTranslatedLanguage[]", value: "en"),
            URLQueryItem(name: "hasAvailableChapters", value: "true"),
        ]
        items += contentRatings.map { URLQueryItem(name: "contentRating[]", value: $0) }
        let data = try await client.get(Parsing.url(baseURL, path: "manga", query: items), headers: MangaDexSource.apiHeaders)
        return try Self.parseSearch(json: data, sourceID: id)
    }

    public func search(_ query: String) async throws -> [MangaSummary] {
        var items = [
            URLQueryItem(name: "title", value: query),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "includes[]", value: "cover_art"),
            URLQueryItem(name: "order[relevance]", value: "desc"),
            // English only: skip series with no English chapters at all.
            URLQueryItem(name: "availableTranslatedLanguage[]", value: "en"),
        ]
        items += contentRatings.map { URLQueryItem(name: "contentRating[]", value: $0) }
        let data = try await client.get(Parsing.url(baseURL, path: "manga", query: items), headers: MangaDexSource.apiHeaders)
        return try Self.parseSearch(json: data, sourceID: id)
    }

    public func details(_ manga: MangaSummary) async throws -> MangaDetails {
        let infoURL = Parsing.url(baseURL, path: "manga/\(manga.id)", query: [
            URLQueryItem(name: "includes[]", value: "author"),
            URLQueryItem(name: "includes[]", value: "artist"),
            URLQueryItem(name: "includes[]", value: "cover_art"),
        ])
        async let infoData = client.get(infoURL, headers: MangaDexSource.apiHeaders)

        var chapters: [Chapter] = []
        var offset = 0
        let limit = 500
        repeat {
            var items = [
                URLQueryItem(name: "translatedLanguage[]", value: "en"),
                URLQueryItem(name: "order[chapter]", value: "asc"),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "includes[]", value: "scanlation_group"),
            ]
            items += contentRatings.map { URLQueryItem(name: "contentRating[]", value: $0) }
            let data = try await client.get(Parsing.url(baseURL, path: "manga/\(manga.id)/feed", query: items), headers: MangaDexSource.apiHeaders)
            let page = try Self.parseFeed(json: data, sourceID: id)
            chapters += page.chapters
            offset += limit
            if offset >= page.total || offset >= 10_000 { break }
        } while true

        var details = try Self.parseManga(json: try await infoData, sourceID: id)
        details.chapters = Parsing.sortedAscending(chapters)
        return details
    }

    public func pages(_ chapter: Chapter) async throws -> [Page] {
        let data = try await client.get(baseURL.appending(path: "at-home/server/\(chapter.id)"), headers: MangaDexSource.apiHeaders)
        return try Self.parseAtHome(json: data, headers: imageHeaders)
    }

    // MARK: Parsing

    public static func parseSearch(json: Data, sourceID: SourceID = MangaDexSource.sourceID) throws -> [MangaSummary] {
        let list = try decode(Collection<MangaDTO>.self, from: json)
        return list.data.map { $0.summary(sourceID: sourceID) }
    }

    /// Parses `/manga/<id>` (a single-entity response). Chapters are left empty.
    public static func parseManga(json: Data, sourceID: SourceID = MangaDexSource.sourceID) throws -> MangaDetails {
        let entity = try decode(Entity<MangaDTO>.self, from: json)
        return entity.data.details(sourceID: sourceID)
    }

    public struct FeedPage: Sendable {
        public let chapters: [Chapter]
        public let total: Int
    }

    public static func parseFeed(json: Data, sourceID: SourceID = MangaDexSource.sourceID) throws -> FeedPage {
        let list = try decode(Collection<ChapterDTO>.self, from: json)
        return FeedPage(chapters: list.data.compactMap { $0.chapter(sourceID: sourceID) }, total: list.total ?? list.data.count)
    }

    public static func parseAtHome(json: Data, headers: [String: String] = [:]) throws -> [Page] {
        let home = try decode(AtHomeDTO.self, from: json)
        guard let base = URL(string: home.baseUrl) else { throw SourceError.parse("MangaDex: bad at-home baseUrl") }
        return home.chapter.data.enumerated().map { index, file in
            Page(index: index, imageURL: base.appending(path: "data/\(home.chapter.hash)/\(file)"), headers: headers)
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw SourceError.parse("MangaDex: \(error)")
        }
    }
}

// MARK: - DTOs

/// MangaDex sends `[]` instead of `{}` for empty localized maps.
struct LocalizedMap: Decodable, Sendable {
    let values: [String: String]
    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        values = (try? c.decode([String: String].self)) ?? [:]
    }
    var best: String? { values["en"] ?? values["ja-ro"] ?? values.values.sorted().first }
}

struct Collection<T: Decodable>: Decodable { let data: [T]; let total: Int? }
private struct Entity<T: Decodable>: Decodable { let data: T }

struct RelationshipDTO: Decodable {
    struct Attributes: Decodable { let fileName: String?; let name: String? }
    let id: String
    let type: String
    let attributes: Attributes?
}

struct MangaDTO: Decodable {
    struct Tag: Decodable {
        struct Attributes: Decodable { let name: LocalizedMap; let group: String? }
        let id: String?
        let attributes: Attributes
    }
    struct Attributes: Decodable {
        let title: LocalizedMap
        let altTitles: [LocalizedMap]?
        let description: LocalizedMap?
        let status: String?
        let tags: [Tag]?
        let originalLanguage: String?
    }
    let id: String
    let attributes: Attributes
    let relationships: [RelationshipDTO]?

    var title: String {
        if let en = attributes.title.values["en"] { return en }
        if let enAlt = attributes.altTitles?.lazy.compactMap({ $0.values["en"] }).first { return enAlt }
        return attributes.title.best ?? id
    }

    func summary(sourceID: SourceID = MangaDexSource.sourceID) -> MangaSummary {
        let cover = relationships?.first { $0.type == "cover_art" }?.attributes?.fileName
            .map { MangaDexSource.coversURL.appending(path: "\(id)/\($0).512.jpg") }
        return MangaSummary(sourceID: sourceID, id: id, title: title, coverURL: cover,
                            url: MangaDexSource.siteURL.appending(path: "title/\(id)"), kind: kind)
    }

    /// Doujinshi format tag -> doujinshi; Long Strip format or Korean/Chinese original -> webtoon; else manga (nil).
    var kind: MediaKind? {
        let tagIDs = Set((attributes.tags ?? []).compactMap(\.id))
        if tagIDs.contains(MangaDexSource.doujinshiTag) { return .doujinshi }
        let lang = (attributes.originalLanguage ?? "").lowercased()
        if tagIDs.contains(MangaDexSource.longStripTag) || lang == "ko" || lang.hasPrefix("zh") { return .webtoon }
        return nil
    }

    func details(sourceID: SourceID = MangaDexSource.sourceID) -> MangaDetails {
        var alts: [String] = []
        for name in attributes.title.values.values.sorted() + (attributes.altTitles ?? []).flatMap({ $0.values.values })
        where name != title && !alts.contains(name) {
            alts.append(name)
        }
        var people: [String] = []
        var credits: [Credit] = []
        let names = Dictionary((relationships ?? []).compactMap { r in r.attributes?.name.map { (r.id, $0) } }, uniquingKeysWith: { a, _ in a })
        for rel in relationships ?? [] where rel.type == "author" || rel.type == "artist" {
            guard let name = rel.attributes?.name ?? names[rel.id] else { continue }
            if !people.contains(name) { people.append(name) }
            let role: Credit.Role = rel.type == "author" ? .author : .artist
            // Same person as author and artist: one chip.
            if !credits.contains(where: { $0.key == rel.id }) {
                credits.append(Credit(sourceID: sourceID, role: role, name: name, key: rel.id))
            }
        }
        for tag in attributes.tags ?? [] {
            guard let id = tag.id, let name = tag.attributes.name.values["en"] else { continue }
            credits.append(Credit(sourceID: sourceID, role: .tag, name: name, key: id))
        }
        let genres = (attributes.tags ?? [])
            .filter { $0.attributes.group == "genre" || $0.attributes.group == "theme" }
            .compactMap { $0.attributes.name.values["en"] }
        return MangaDetails(summary: summary(sourceID: sourceID), altTitles: alts, description: attributes.description?.values["en"],
                            authors: people, status: PublicationStatus(parsing: attributes.status), genres: genres,
                            credits: credits)
    }
}

private struct ChapterDTO: Decodable {
    struct Attributes: Decodable {
        let volume: String?
        let chapter: String?
        let title: String?
        let translatedLanguage: String?
        let externalUrl: String?
        let isUnavailable: Bool?
        let publishAt: String?
        let pages: Int?
    }
    let id: String
    let attributes: Attributes
    let relationships: [RelationshipDTO]?

    func chapter(sourceID: SourceID = MangaDexSource.sourceID) -> Chapter? {
        let a = attributes
        if a.externalUrl != nil || (a.pages ?? 0) == 0 || a.isUnavailable == true { return nil }
        let groups = (relationships ?? []).filter { $0.type == "scanlation_group" }.compactMap { $0.attributes?.name }
        let date = a.publishAt.flatMap { try? Date($0, strategy: .iso8601) }
        return Chapter(sourceID: sourceID, id: id,
                       url: MangaDexSource.siteURL.appending(path: "chapter/\(id)"),
                       number: a.chapter.flatMap(Double.init), volume: a.volume,
                       title: Parsing.nonEmpty(a.title), language: a.translatedLanguage ?? "en",
                       scanlator: groups.isEmpty ? nil : groups.joined(separator: " & "), uploadedAt: date)
    }
}

private actor MangaDexTagCache {
    static let shared = MangaDexTagCache()
    private var map: [String: String]?
    func lookup() -> [String: String]? { map }
    func store(_ value: [String: String]) { map = value }
}

private struct AtHomeDTO: Decodable {
    struct ChapterFiles: Decodable { let hash: String; let data: [String] }
    let baseUrl: String
    let chapter: ChapterFiles
}
