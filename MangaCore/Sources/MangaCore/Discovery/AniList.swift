import Foundation

/// A title from a discovery catalogue (AniList). It isn't on any reading source yet: opening it
/// searches every source for `searchTitles` first.
public struct DiscoveryTitle: Sendable, Hashable, Codable, Identifiable {
    /// "anilist:30051"
    public let id: String
    public let english: String?
    public let romaji: String?
    public let coverURL: URL?
    /// Wide banner art (AniList bannerImage), when the title has one.
    public let bannerURL: URL?
    /// AniList format: MANGA, NOVEL, ONE_SHOT.
    public let format: String?
    /// JP, KR, CN, TW.
    public let country: String?
    public let genres: [String]
    /// 0–100.
    public let score: Int?
    /// RELEASING, FINISHED, HIATUS, CANCELLED, NOT_YET_RELEASED.
    public let status: String?
    public let chapters: Int?
    public let volumes: Int?
    public let year: Int?
    public let summary: String?
    public let isAdult: Bool

    public init(id: String, english: String?, romaji: String?, coverURL: URL?, bannerURL: URL? = nil, format: String? = nil,
                country: String? = nil, genres: [String] = [], score: Int? = nil, status: String? = nil, chapters: Int? = nil,
                volumes: Int? = nil, year: Int? = nil, summary: String? = nil, isAdult: Bool = false) {
        self.id = id; self.english = english; self.romaji = romaji; self.coverURL = coverURL; self.bannerURL = bannerURL
        self.format = format; self.country = country; self.genres = genres; self.score = score; self.status = status
        self.chapters = chapters; self.volumes = volumes; self.year = year; self.summary = summary; self.isAdult = isAdult
    }

    /// English title when AniList has one, else the romaji one.
    public var title: String { english ?? romaji ?? "" }

    /// Light novels by format; Korean and Chinese comics are webtoons (manhwa/manhua); the rest manga.
    public var kind: MediaKind {
        if format == "NOVEL" { return .novel }
        if let c = country, ["KR", "CN", "TW"].contains(c) { return .webtoon }
        return .manga
    }

    /// Titles to search the reading sources with, best first.
    public var searchTitles: [String] {
        var out: [String] = []
        for t in [english, romaji].compactMap({ $0 }) where !t.isEmpty {
            if !out.contains(where: { Aggregator.normalize($0) == Aggregator.normalize(t) }) { out.append(t) }
        }
        return out
    }

    /// Grouping keys this title would have on the reading sources (for "In your library").
    public var seriesKeys: Set<String> {
        Set(searchTitles.map { Aggregator.seriesKey($0, kind: kind) }.filter { !$0.isEmpty })
    }

    public var isFinished: Bool { status == "FINISHED" }
}

/// What a discovery list filters on. Genres are AniList genres; the rest are AniList tags.
public struct DiscoveryGenre: Sendable, Hashable, Codable, Identifiable {
    public enum Field: String, Sendable, Hashable, Codable { case genre, tag }
    public let name: String
    public let field: Field
    /// The AniList value when it differs from `name` ("Delinquents" for "Delinquents & Yankii").
    public let value: String
    public let icon: String
    /// Tile colour, 0xRRGGBB.
    public let color: UInt32

    public var id: String { name }

    public init(_ name: String, _ field: Field = .genre, value: String? = nil, icon: String, color: UInt32) {
        self.name = name; self.field = field; self.value = value ?? name; self.icon = icon; self.color = color
    }

    /// Genres for the Home strip.
    public static let all: [DiscoveryGenre] = [
        DiscoveryGenre("Action", icon: "flame.fill", color: 0xD9480F),
        DiscoveryGenre("Sports", icon: "figure.basketball", color: 0x2B8A3E),
        DiscoveryGenre("Seinen", .tag, icon: "person.fill", color: 0x495057),
        DiscoveryGenre("Delinquents", .tag, icon: "bolt.fill", color: 0xC2255C),
        DiscoveryGenre("Psychological", icon: "brain.head.profile", color: 0x5F3DC4),
        DiscoveryGenre("Historical", .tag, icon: "building.columns.fill", color: 0x8F5B2E),
        DiscoveryGenre("Martial Arts", .tag, icon: "figure.martial.arts", color: 0xB02525),
        DiscoveryGenre("Samurai", .tag, icon: "shield.lefthalf.filled", color: 0x364FC7),
        DiscoveryGenre("Football", .tag, icon: "soccerball", color: 0x087F5B),
        DiscoveryGenre("Basketball", .tag, icon: "basketball.fill", color: 0xE8590C),
        DiscoveryGenre("Boxing", .tag, icon: "figure.boxing", color: 0xA61E4D),
        DiscoveryGenre("Adventure", icon: "map.fill", color: 0x1971C2),
        DiscoveryGenre("Fantasy", icon: "sparkles", color: 0x6741D9),
        DiscoveryGenre("Drama", icon: "theatermasks.fill", color: 0x9C36B5),
        DiscoveryGenre("Mystery", icon: "magnifyingglass", color: 0x1864AB),
        DiscoveryGenre("Thriller", icon: "exclamationmark.triangle.fill", color: 0x862E9C),
        DiscoveryGenre("Horror", icon: "moon.fill", color: 0x343A40),
        DiscoveryGenre("Sci-Fi", icon: "atom", color: 0x0B7285),
        DiscoveryGenre("Romance", icon: "heart.fill", color: 0xD6336C),
        DiscoveryGenre("Comedy", icon: "face.smiling.inverse", color: 0xF08C00),
        DiscoveryGenre("Slice of Life", icon: "cup.and.saucer.fill", color: 0x5C940D),
        DiscoveryGenre("Supernatural", icon: "eye.fill", color: 0x7048E8),
        DiscoveryGenre("Isekai", .tag, icon: "door.left.hand.open", color: 0x3B5BDB),
    ]

    public static func named(_ name: String) -> DiscoveryGenre? { all.first { $0.name == name } }
}

/// Ready-made AniList lists for Home. All use the content rating filter (`isAdult: false`).
public enum DiscoveryShelf: String, Sendable, Hashable, Codable, CaseIterable {
    case trending, popular, topRated, webtoons, novels, completed, newSeries, sports, delinquents

    /// AniList `media(...)` arguments.
    var arguments: String {
        switch self {
        case .trending: "sort: TRENDING_DESC, countryOfOrigin: JP, format_in: [MANGA]"
        case .popular: "sort: POPULARITY_DESC, status: RELEASING, format_in: [MANGA]"
        case .topRated: "sort: SCORE_DESC, popularity_greater: 15000, format_in: [MANGA]"
        case .webtoons: "sort: TRENDING_DESC, countryOfOrigin: KR, format_in: [MANGA]"
        case .novels: "sort: TRENDING_DESC, format: NOVEL"
        case .completed: "sort: POPULARITY_DESC, status: FINISHED, format_in: [MANGA]"
        case .newSeries:
            "sort: TRENDING_DESC, countryOfOrigin: JP, format_in: [MANGA], startDate_greater: \(DiscoveryShelf.fuzzyDate(monthsAgo: 18))"
        case .sports: "sort: POPULARITY_DESC, genre_in: [\"Sports\"], format_in: [MANGA]"
        case .delinquents: "sort: POPULARITY_DESC, tag_in: [\"Delinquents\"], minimumTagRank: 60, format_in: [MANGA]"
        }
    }

    /// AniList FuzzyDateInt (YYYYMMDD) for N months ago.
    static func fuzzyDate(monthsAgo: Int, now: Date = .now) -> Int {
        let d = Calendar(identifier: .gregorian).date(byAdding: .month, value: -monthsAgo, to: now) ?? now
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d)
        return (c.year ?? 2025) * 10000 + (c.month ?? 1) * 100 + (c.day ?? 1)
    }
}

/// AniList's public GraphQL API (https://graphql.anilist.co, no key; ~30 requests a minute).
/// Home asks for everything it needs in a handful of aliased requests.
public struct AniListClient: Sendable {
    public typealias Transport = @Sendable (_ body: Data) async throws -> Data
    public static let endpoint = URL(string: "https://graphql.anilist.co")!
    private let transport: Transport

    public init(transport: Transport? = nil) {
        self.transport = transport ?? AniListClient.urlSessionTransport
    }

    static let fields = """
    id title { english romaji } coverImage { extraLarge large } bannerImage format countryOfOrigin genres \
    averageScore status chapters volumes startDate { year } isAdult description(asHtml: false)
    """
    static let liteFields = "id title { english romaji } coverImage { extraLarge large } format countryOfOrigin genres averageScore status chapters startDate { year } isAdult"

    /// Several shelves in one request.
    public func shelves(_ shelves: [DiscoveryShelf], perPage: Int = 20) async throws -> [DiscoveryShelf: [DiscoveryTitle]] {
        let parts = shelves.map { "\($0.rawValue): Page(perPage: \(perPage)) { media(type: MANGA, isAdult: false, \($0.arguments)) { \(Self.fields) } }" }
        let data = try await run("{ \(parts.joined(separator: " ")) }")
        var out: [DiscoveryShelf: [DiscoveryTitle]] = [:]
        for s in shelves { out[s] = data[s.rawValue].map(Self.pageTitles) ?? [] }
        return out
    }

    /// Popular titles in one genre or tag.
    public func genre(_ g: DiscoveryGenre, page: Int = 1, perPage: Int = 50) async throws -> [DiscoveryTitle] {
        let filter = g.field == .genre ? "genre_in: [\(Self.quoted(g.value))]" : "tag_in: [\(Self.quoted(g.value))], minimumTagRank: 60"
        let q = "{ list: Page(page: \(page), perPage: \(perPage)) { media(type: MANGA, isAdult: false, sort: POPULARITY_DESC, \(filter)) { \(Self.fields) } } }"
        return (try await run(q))["list"].map(Self.pageTitles) ?? []
    }

    /// A few covers per genre, for the genre tiles.
    public func genreCovers(_ genres: [DiscoveryGenre], perGenre: Int = 3) async throws -> [String: [URL]] {
        let parts = genres.enumerated().map { i, g in
            let filter = g.field == .genre ? "genre_in: [\(Self.quoted(g.value))]" : "tag_in: [\(Self.quoted(g.value))], minimumTagRank: 70"
            return "g\(i): Page(perPage: \(perPerGenre(perGenre))) { media(type: MANGA, isAdult: false, sort: POPULARITY_DESC, \(filter)) { coverImage { large } } }"
        }
        let data = try await run("{ \(parts.joined(separator: " ")) }")
        var out: [String: [URL]] = [:]
        for (i, g) in genres.enumerated() {
            let media = ((data["g\(i)"] as? [String: Any])?["media"] as? [[String: Any]]) ?? []
            out[g.name] = media.compactMap { (($0["coverImage"] as? [String: Any])?["large"] as? String).flatMap(URL.init(string:)) }
        }
        return out
    }
    private func perPerGenre(_ n: Int) -> Int { max(1, min(n, 6)) }

    /// AniList's community recommendations for each seed title (looked up by search).
    /// Seeds AniList doesn't know are left out; one bad seed doesn't fail the rest.
    public func recommendations(for seeds: [String], perSeed: Int = 15) async throws -> [String: [DiscoveryTitle]] {
        guard !seeds.isEmpty else { return [:] }
        let parts = seeds.enumerated().map { i, s in
            "r\(i): Page(perPage: 1) { media(search: \(Self.quoted(s)), type: MANGA, isAdult: false) { id recommendations(perPage: \(perSeed), sort: RATING_DESC) { nodes { rating mediaRecommendation { \(Self.liteFields) } } } } }"
        }
        let data = try await run("{ \(parts.joined(separator: " ")) }", allowPartial: true)
        var out: [String: [DiscoveryTitle]] = [:]
        for (i, seed) in seeds.enumerated() {
            guard let media = ((data["r\(i)"] as? [String: Any])?["media"] as? [[String: Any]])?.first,
                  let nodes = (media["recommendations"] as? [String: Any])?["nodes"] as? [[String: Any]] else { continue }
            let titles = nodes.filter { ($0["rating"] as? Int ?? 1) > 0 }
                .compactMap { ($0["mediaRecommendation"] as? [String: Any]).flatMap(Self.title) }
                .filter { !$0.isAdult }
            if !titles.isEmpty { out[seed] = titles }
        }
        return out
    }

    // MARK: Plumbing

    private func run(_ query: String, allowPartial: Bool = false) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["query": query])
        let data = try await transport(body)
        return try Self.parse(data, allowPartial: allowPartial)
    }

    /// The `data` object; throws on errors unless partial data is acceptable (missing search hits).
    static func parse(_ data: Data, allowPartial: Bool) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SourceError.parse("AniList: not JSON") }
        let errors = root["errors"] as? [[String: Any]] ?? []
        let result = root["data"] as? [String: Any]
        if let result, errors.isEmpty || allowPartial { return result }
        let message = errors.compactMap { $0["message"] as? String }.joined(separator: "; ")
        throw SourceError.parse("AniList: \(message.isEmpty ? "no data" : message)")
    }

    static func pageTitles(_ page: Any) -> [DiscoveryTitle] {
        ((page as? [String: Any])?["media"] as? [[String: Any]] ?? []).compactMap(title).filter { !$0.isAdult }
    }

    static func title(_ m: [String: Any]) -> DiscoveryTitle? {
        guard let id = m["id"] as? Int else { return nil }
        let t = m["title"] as? [String: Any]
        let english = (t?["english"] as? String).flatMap(Parsing.nonEmpty)
        let romaji = (t?["romaji"] as? String).flatMap(Parsing.nonEmpty)
        guard english != nil || romaji != nil else { return nil }
        let cover = m["coverImage"] as? [String: Any]
        let coverURL = ((cover?["extraLarge"] as? String) ?? (cover?["large"] as? String)).flatMap(URL.init(string:))
        return DiscoveryTitle(
            id: "anilist:\(id)", english: english, romaji: romaji, coverURL: coverURL,
            bannerURL: (m["bannerImage"] as? String).flatMap(URL.init(string:)),
            format: m["format"] as? String, country: m["countryOfOrigin"] as? String,
            genres: m["genres"] as? [String] ?? [], score: m["averageScore"] as? Int, status: m["status"] as? String,
            chapters: m["chapters"] as? Int, volumes: m["volumes"] as? Int,
            year: (m["startDate"] as? [String: Any])?["year"] as? Int,
            summary: (m["description"] as? String).map(cleanDescription).flatMap(Parsing.nonEmpty),
            isAdult: m["isAdult"] as? Bool ?? false)
    }

    /// AniList descriptions carry <br> and <i> tags and a "(Source: ...)" credit.
    static func cleanDescription(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<br />", with: "\n")
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\(Source:[^)]*\)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#039;", with: "'").replacingOccurrences(of: "&rsquo;", with: "'")
        t = t.replacingOccurrences(of: #"\n\s*\n+"#, with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func quoted(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        return URLSession(configuration: config)
    }()

    static let urlSessionTransport: Transport = { body in
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Cloudflare rejects library default user agents (error 1010).
        request.setValue("Manga/1.0 (Apple; personal reader)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            // A missing search seed answers 404 with partial data; let parse() decide.
            if http.statusCode == 404, (try? JSONSerialization.jsonObject(with: data)) != nil { return data }
            throw SourceError.http(http.statusCode)
        }
        return data
    }
}
