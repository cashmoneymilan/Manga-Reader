import Foundation

public enum SourceError: Error, LocalizedError, Sendable, Hashable, CustomStringConvertible {
    /// Non-2xx HTTP status.
    case http(Int)
    /// The response could not be understood (layout changed, bad JSON, ...).
    case parse(String)
    case notFound
    /// No source could provide the requested content.
    case unavailable

    public var description: String {
        switch self {
        case .http(let status): "HTTP \(status)"
        case .parse(let message): "parse error: \(message)"
        case .notFound: "not found"
        case .unavailable: "unavailable"
        }
    }

    public var errorDescription: String? { description }
}

public protocol MangaSource: Sendable {
    var id: SourceID { get }
    var name: String { get }
    var baseURL: URL { get }
    /// Headers needed to download this source's images.
    var imageHeaders: [String: String] { get }

    func search(_ query: String) async throws -> [MangaSummary]
    func details(_ manga: MangaSummary) async throws -> MangaDetails
    func pages(_ chapter: Chapter) async throws -> [Page]
    /// Per-source multiplier on the aggregator's timeout (default 1).
    var timeoutMultiplier: Int { get }
}

public extension MangaSource {
    /// Sources behind a browser check need longer on first contact (the check is solved once, then cached).
    var timeoutMultiplier: Int { 1 }
}

/// All built-in sources in default priority order.
public enum MangaSources {
    /// The original four first; the Cloudflare-fronted sites come after them as backups.
    public static func all(client: any HTTPClient = URLSessionHTTPClient()) -> [any MangaSource] {
        return primary(client: client) + protected(client: client)
            + comics(client: client)
            + novels(client: client)
    }

    /// Western comics without a challenge: OceComic. (Read Comics Online is in `protected`.)
    public static func comics(client: any HTTPClient = URLSessionHTTPClient()) -> [any MangaSource] {
        [OceComicSource(client: client)]
    }

    /// Light and web novels (text chapters): NovelBuddy, NovelFire, ReadNovelFull.
    public static func novels(client: any HTTPClient = URLSessionHTTPClient()) -> [any MangaSource] {
        [
            NovelBuddySource(client: client),
            NovelFireSource(client: client),
            ReadNovelFullSource(client: client),
        ]
    }

    /// MangaPill, MangaDex, MangaTown, MangaKatana.
    public static func primary(client: any HTTPClient = URLSessionHTTPClient()) -> [any MangaSource] {
        [
            MangaPillSource(client: client),
            MangaDexSource(client: client),
            MangaTownSource(client: client),
            MangaKatanaSource(client: client),
        ]
    }

    /// Sites behind Cloudflare: Weeb Central, Atsumaru, Read Comics Online (comics; always challenged).
    public static func protected(client: any HTTPClient = URLSessionHTTPClient()) -> [any MangaSource] {
        [
            WeebCentralSource(client: client),
            AtsumaruSource(client: client),
            ReadComicsOnlineSource(client: client),
        ]
    }

}
