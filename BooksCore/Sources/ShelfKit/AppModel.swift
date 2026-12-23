import Foundation
import Observation
import ShelfCore

/// Search screen state shared by both apps.
@MainActor @Observable
public final class SearchModel {
    public var query = ""
    public var kind: SearchKind = .all
    public var scope: SearchScope = .any
    public var format: BookFormat?
    public var englishOnly = true
    public private(set) var results: [Book] = []
    public private(set) var reports: [SourceReport] = []
    public private(set) var isSearching = false
    public private(set) var lastQuery = ""
    @ObservationIgnored let hub: SearchHub
    @ObservationIgnored private var task: Task<Void, Never>?

    init(hub: SearchHub) { self.hub = hub }

    public var visible: [Book] {
        results.filter { b in
            switch kind {
            case .all: true
            case .ebooks: b.mediaType == .ebook
            case .audiobooks: b.mediaType == .audiobook
            }
        }.filter { b in format == nil || b.editions.contains { $0.format == format } }
    }

    /// Results with a free copy to download.
    public var free: [Book] { visible.filter(\.hasFreeCopy) }
    /// Nothing downloadable came back: the screen explains and offers the catalogue entries instead.
    public var onlyCatalogue: Bool { !isSearching && !lastQuery.isEmpty && free.isEmpty }
    /// When nothing at all matched: Open Library suggestions for a looser query (shown in the "not found" state).
    public private(set) var suggestions: [Book] = []

    public var failedNotice: String? {
        let failed = reports.filter { !$0.answered }
        guard !failed.isEmpty else { return nil }
        let names = failed.map(\.source.name).joined(separator: " and ")
        let answered = reports.count - failed.count
        let why = failed.count == 1 && failed[0].status == .timedOut ? " didn't answer in 15 seconds." : " didn't answer."
        return names + why + (answered > 0 ? " These results come from the other \(answered) source\(answered == 1 ? "" : "s")." : "")
    }

    public func run(_ q: String? = nil) {
        if let q { query = q }
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { results = []; reports = []; return }
        task?.cancel()
        isSearching = true
        lastQuery = text
        let kind = self.kind, english = englishOnly, scope = self.scope
        suggestions = []
        task = Task {
            let r = await hub.search(text, kind: kind == .all ? .all : kind, scope: scope, englishOnly: english)
            guard !Task.isCancelled else { return }
            results = r.books
            reports = r.reports
            isSearching = false
        }
    }

    public func retryFailed() { run() }
}

/// Everything the Books side shares: free-book sources, library, downloads, audiobook player, iCloud sync.
@MainActor @Observable
public final class AppModel {
    public let hub: SearchHub
    public let library: LibraryStore
    public let downloads: DownloadCenter
    public let player: AudioPlayer
    public let search: SearchModel
    @ObservationIgnored public private(set) var sync: LibrarySync?

    public private(set) var standardNew: [Book] = []
    public private(set) var libriVoxPopular: [Book] = []
    public private(set) var gutenbergPopular: [Book] = []
    public private(set) var shelvesFailed: [SourceID] = []
    public private(set) var isLoadingShelves = true
    @ObservationIgnored private var editionsCache: [String: [Edition]] = [:]
    @ObservationIgnored let http = URLSessionHTTPClient()

    public var notice: String?

    public init(enableSync: Bool = false) {
        hub = SearchHub.standard()
        library = LibraryStore()
        downloads = DownloadCenter(library: library, hub: hub)
        player = AudioPlayer(library: library)
        search = SearchModel(hub: hub)
        if enableSync { sync = LibrarySync(library: library) }
    }

    public func loadShelves() async {
        let http = self.http
        async let se = try? StandardEbooks(http: http).newReleases()
        async let lv = try? InternetArchive(http: http).popularLibriVox()
        async let pg = try? Gutenberg(http: http).popular()
        let (a, b, e) = await (se, lv, pg)
        isLoadingShelves = false
        var failed: [SourceID] = []
        if let a { standardNew = a } else { failed.append(.standardEbooks) }
        if let b { libriVoxPopular = b } else { failed.append(.librivox) }
        if let e { gutenbergPopular = e.filter { !$0.title.lowercased().contains("dictionary") } } else { failed.append(.gutenberg) }
        shelvesFailed = failed
    }

    /// Covers only, no duplicates of the same work, no summaries.
    static func clean(_ books: [Book]) -> [Book] {
        var seen = Set<String>()
        return books.filter { $0.coverURL != nil && !$0.isSummary && seen.insert($0.matchKey).inserted }
    }

    /// Free copies of a book: searches every source for its title and author and keeps editions of the same work.
    public func findEditions(_ book: Book) async -> [Edition] {
        if let c = editionsCache[book.id] { return c }
        let q = book.title + (book.authors.first.map { " " + BookText.lastName($0) } ?? "")
        let r = await hub.search(q, kind: .all)
        let key = book.matchKey
        var out = book.editions
        for b in r.books where b.matchKey == key {
            for e in b.editions where !out.contains(where: { $0.id == e.id }) { out.append(e) }
        }
        out.sort { SearchHub.rank($0) < SearchHub.rank($1) }
        editionsCache[book.id] = out
        return out
    }

    /// Download the best (or a chosen) edition.
    public func get(_ book: Book, edition: Edition? = nil) {
        if let e = edition ?? DownloadCenter.bestEdition(book) { downloads.start(book, edition: e); return }
        // Catalogue-only (e.g. from a trending shelf): look for a free copy in every source first.
        Task {
            var full = book
            full.editions = await findEditions(book)
            if let e = DownloadCenter.bestEdition(full) { downloads.start(full, edition: e) }
            else { notice = "No free copy of “\(book.title)” in the sources Shelf searches" }
        }
    }

    /// Starts an audiobook: from the library if its chapter list is known, else fetches the list and streams.
    public func play(_ book: Book, edition: Edition? = nil) async {
        if let item = library.item(book.id), !item.tracks.isEmpty { player.open(item); return }
        guard let e = edition ?? book.editions.first(where: { $0.format?.isAudio == true && $0.isDownloadable }) else { notice = "No recording to play"; return }
        do {
            let tracks = try await AudioTracks.load(e, hub: hub)
            library.add(book)
            library.update(book.id) { $0.tracks = tracks; $0.format = .mp3; $0.editionID = e.id }
            if let item = library.item(book.id) { player.open(item) }
        } catch {
            notice = "Couldn't get the chapters of “\(book.title)” from \(e.source.name)"
        }
    }

    /// Library item for a book (adds it).
    @discardableResult public func add(_ book: Book) -> ShelfItem { library.add(book) }

    /// Retry a failed download with the suggested alternative edition (or the same one).
    public func retry(_ job: DownloadJob, useAlternative: Bool) {
        if useAlternative, case .failed(_, let alt?) = job.state, let e = job.book.editions.first(where: { $0.id == alt }) {
            downloads.start(job.book, edition: e)
        } else {
            downloads.start(job.book, edition: job.edition)
        }
    }
}
