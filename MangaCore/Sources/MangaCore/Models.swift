import Foundation

/// Stable identifier for a manga source, e.g. `"mangapill"`.
public struct SourceID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A series as listed by one source (a search hit).
/// What a series is. Decides the reader (pages vs text) and which shelf it sits on.
/// Missing in older saved data means `.manga`.
public enum MediaKind: String, Sendable, Hashable, Codable, CaseIterable {
    case manga, webtoon, comic, novel, doujinshi
    public var label: String {
        switch self {
        case .manga: "Manga"; case .webtoon: "Webtoon"; case .comic: "Comic"
        case .novel: "Light Novel"; case .doujinshi: "Doujinshi"
        }
    }
    /// Text chapters instead of page images.
    public var isText: Bool { self == .novel }
}

public struct MangaSummary: Sendable, Hashable, Codable, Identifiable {
    public let sourceID: SourceID
    /// Source-local identifier (e.g. `"4741"` on MangaPill, a UUID on MangaDex).
    public let id: String
    public let title: String
    public let coverURL: URL?
    public let url: URL
    /// nil = manga (data saved before kinds existed).
    public let kind: MediaKind?

    public var mediaKind: MediaKind { kind ?? .manga }

    public init(sourceID: SourceID, id: String, title: String, coverURL: URL?, url: URL, kind: MediaKind? = nil) {
        self.sourceID = sourceID
        self.id = id
        self.title = title
        self.coverURL = coverURL
        self.url = url
        self.kind = kind
    }
}

public enum PublicationStatus: String, Sendable, Hashable, Codable {
    case ongoing, completed, hiatus, cancelled, unknown

    /// Maps the free-text status shown by a source ("finished", "Ongoing", ...).
    public init(parsing text: String?) {
        let t = (text ?? "").lowercased()
        if t.contains("ongoing") || t.contains("publishing") || t.contains("releasing") {
            self = .ongoing
        } else if t.contains("complete") || t.contains("finished") || t.contains("ended") {
            self = .completed
        } else if t.contains("hiatus") {
            self = .hiatus
        } else if t.contains("cancel") || t.contains("discontinued") {
            self = .cancelled
        } else {
            self = .unknown
        }
    }
}

/// Full series information from one source, including its chapter list.
public struct MangaDetails: Sendable, Hashable, Codable, Identifiable {
    public var summary: MangaSummary
    public var altTitles: [String]
    public var description: String?
    public var authors: [String]
    public var status: PublicationStatus
    public var genres: [String]
    /// Chapters sorted ascending by number where known.
    public var chapters: [Chapter]
    /// Creator and genre metadata from the catalog.
    public var credits: [Credit]?

    public var id: String { summary.id }

    public init(summary: MangaSummary, altTitles: [String] = [], description: String? = nil,
                authors: [String] = [], status: PublicationStatus = .unknown, genres: [String] = [],
                chapters: [Chapter] = [], credits: [Credit]? = nil) {
        self.summary = summary
        self.altTitles = altTitles
        self.description = description
        self.authors = authors
        self.status = status
        self.genres = genres
        self.chapters = chapters
        self.credits = credits
    }
}

/// Creator or tag as listed by the source.
public struct Credit: Sendable, Hashable, Codable, Identifiable {
    public enum Role: String, Sendable, Hashable, Codable, CaseIterable {
        case artist, author, tag
    }

    public let sourceID: SourceID
    public let role: Role
    public let name: String
    /// What the source looks it up by: MangaDex the author/tag UUID.
    public let key: String
    /// Titles with this credit on the source, when it says.
    public let count: Int?

    public var id: String { "\(sourceID.rawValue)|\(role.rawValue)|\(key)" }

    public init(sourceID: SourceID, role: Role, name: String, key: String, count: Int? = nil) {
        self.sourceID = sourceID; self.role = role; self.name = name; self.key = key; self.count = count
    }

    /// Title-cases names a source gives in lower case.
    public var displayName: String {
        guard name == name.lowercased() else { return name }
        return name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

public struct Chapter: Sendable, Hashable, Codable, Identifiable {
    public let sourceID: SourceID
    /// Source-local identifier.
    public let id: String
    public let url: URL
    public let number: Double?
    public let volume: String?
    public let title: String?
    public let language: String
    public let scanlator: String?
    public let uploadedAt: Date?

    public init(sourceID: SourceID, id: String, url: URL, number: Double?, volume: String? = nil,
                title: String? = nil, language: String = "en", scanlator: String? = nil, uploadedAt: Date? = nil) {
        self.sourceID = sourceID
        self.id = id
        self.url = url
        self.number = number
        self.volume = volume
        self.title = title
        self.language = language
        self.scanlator = scanlator
        self.uploadedAt = uploadedAt
    }
}

/// One page image. `headers` must be sent when downloading `imageURL` (e.g. Referer).
public struct Page: Sendable, Hashable, Codable, Identifiable {
    public let index: Int
    /// Image page. For text chapters this is the chapter URL and `text` holds the content.
    public let imageURL: URL
    public let headers: [String: String]
    /// Text chapters (light novels): the chapter as paragraphs, one Page per chapter.
    public let text: [String]?

    public var id: Int { index }

    public init(index: Int, imageURL: URL, headers: [String: String] = [:], text: [String]? = nil) {
        self.index = index
        self.imageURL = imageURL
        self.headers = headers
        self.text = text
    }
}

/// A chapter that just came out somewhere (home-page feeds).
public struct LatestRelease: Sendable, Hashable, Codable {
    public let manga: MangaSummary
    public let chapterNumber: Double?
    public let releasedAt: Date?
    public init(manga: MangaSummary, chapterNumber: Double?, releasedAt: Date?) {
        self.manga = manga; self.chapterNumber = chapterNumber; self.releasedAt = releasedAt
    }
}
