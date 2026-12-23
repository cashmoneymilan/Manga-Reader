import Foundation

public enum SearchKind: String, Sendable, CaseIterable { case all, ebooks, audiobooks }

/// What the search text means: anything (titles and authors), an author's name, or an ISBN.
public enum SearchScope: String, Sendable, CaseIterable, Identifiable {
    case any = "Title or Author", author = "Author", isbn = "ISBN"
    public var id: String { rawValue }

    /// "978-0-593-54362-7" → "9780593543627" when the text is an ISBN-10/13.
    public static func isbn(in text: String) -> String? {
        let digits = text.uppercased().filter { $0.isNumber || $0 == "X" }
        let rest = text.filter { !$0.isNumber && $0 != "-" && $0 != " " && $0.uppercased() != "X" }
        guard rest.isEmpty || text.lowercased().hasPrefix("isbn") else { return nil }
        return digits.count == 13 || digits.count == 10 ? digits : nil
    }
}

public protocol BookSource: Sendable {
    var id: SourceID { get }
    /// Which kinds of results this source can give.
    var kinds: Set<MediaType> { get }
    func search(_ query: String) async throws -> [Book]
    /// Books by an author. Default: the plain search (most sources match author names too).
    func search(author: String) async throws -> [Book]
}

extension BookSource {
    public func search(author: String) async throws -> [Book] { try await search(author) }
}

/// Sources whose editions need a lookup before download (Internet Archive item files).
public protocol EditionResolving: Sendable {
    func resolve(_ edition: Edition) async throws -> (url: URL, format: BookFormat, size: Int64?)
}

/// Sources that can list an audiobook's tracks.
public protocol TrackListing: Sendable {
    func tracks(for edition: Edition) async throws -> [AudioTrack]
}
