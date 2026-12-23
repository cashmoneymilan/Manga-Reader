import Foundation
@testable import MangaCore

/// Serves canned responses by URL; records requests and peak concurrency.
final class FakeHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private let responder: @Sendable (URL) throws -> String
    private let delay: Duration
    private var inFlight = 0
    private(set) var peakInFlight = 0
    private(set) var requested: [URL] = []

    init(delay: Duration = .zero, responder: @escaping @Sendable (URL) throws -> String) {
        self.delay = delay
        self.responder = responder
    }

    func get(_ url: URL, headers: [String: String]) async throws -> Data {
        lock.withLock {
            requested.append(url)
            inFlight += 1
            peakInFlight = max(peakInFlight, inFlight)
        }
        defer { lock.withLock { inFlight -= 1 } }
        if delay > .zero { try await Task.sleep(for: delay) }
        return Data(try responder(url).utf8)
    }
}

/// In-memory source for Aggregator tests.
struct FakeSource: MangaSource {
    let id: SourceID
    var name: String { id.rawValue }
    let baseURL = URL(string: "https://example.com")!
    var imageHeaders: [String: String] { [:] }

    var titles: [String] = []
    var chapterNumbers: [Double?] = []
    var pageCount = 3
    var delay: Duration = .zero
    var failSearch = false
    var failDetails = false
    var failPages = false

    func summary(_ title: String) -> MangaSummary {
        MangaSummary(sourceID: id, id: "\(id.rawValue)-\(title)", title: title, coverURL: nil,
                     url: URL(string: "https://example.com/\(id.rawValue)/\(title.hashValue)")!)
    }

    func search(_ query: String) async throws -> [MangaSummary] {
        if delay > .zero { try await Task.sleep(for: delay) }
        if failSearch { throw SourceError.http(503) }
        return titles.map(summary)
    }

    func details(_ manga: MangaSummary) async throws -> MangaDetails {
        if delay > .zero { try await Task.sleep(for: delay) }
        if failDetails { throw SourceError.parse("boom") }
        let chapters = chapterNumbers.enumerated().map { i, n in
            Chapter(sourceID: id, id: "\(id.rawValue)-c\(i)", url: URL(string: "https://example.com/\(id.rawValue)/c\(i)")!,
                    number: n, title: n == nil ? "Extra" : nil)
        }
        return MangaDetails(summary: manga, chapters: chapters)
    }

    func pages(_ chapter: Chapter) async throws -> [Page] {
        if failPages { throw SourceError.http(404) }
        return (0..<pageCount).map { Page(index: $0, imageURL: URL(string: "https://img.example.com/\(id.rawValue)/\($0).jpg")!) }
    }
}
