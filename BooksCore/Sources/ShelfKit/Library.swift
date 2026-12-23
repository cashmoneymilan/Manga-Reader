import Foundation
import Observation
import ShelfCore

/// Where the reader / player is in a book. Ebooks: `chapter` = spine index, `progression` = 0…1 inside it.
/// PDFs: `chapter` = page index. Audiobooks: `chapter` = track index, `progression` = seconds into the track.
public struct ReadingPosition: Codable, Hashable, Sendable {
    public var chapter: Int
    public var progression: Double
    /// Whole-book progress 0…1.
    public var total: Double
    public var label: String?
    public var updatedAt: Date

    public init(chapter: Int, progression: Double, total: Double, label: String? = nil, updatedAt: Date = .now) {
        self.chapter = chapter; self.progression = progression; self.total = total; self.label = label; self.updatedAt = updatedAt
    }
}

public struct Bookmark: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var chapter: Int
    public var progression: Double
    public var label: String
    public var createdAt = Date()
    public init(chapter: Int, progression: Double, label: String) { self.chapter = chapter; self.progression = progression; self.label = label }
}

public struct Highlight: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var chapter: Int
    public var text: String
    public var color: String       // yellow, green, blue, pink, purple
    public var note: String?
    public var chapterTitle: String?
    public var createdAt = Date()
    public init(chapter: Int, text: String, color: String, note: String? = nil, chapterTitle: String? = nil) {
        self.chapter = chapter; self.text = text; self.color = color; self.note = note; self.chapterTitle = chapterTitle
    }
}

/// One book in the library. Files stay on each device (`file`, local tracks); everything else syncs over iCloud.
public struct ShelfItem: Codable, Hashable, Sendable, Identifiable {
    public var book: Book
    public var format: BookFormat?
    /// File name inside `LibraryStore.filesDirectory` (ebook file, or folder of tracks for audiobooks). Device-local.
    public var file: String?
    public var tracks: [AudioTrack]
    public var addedAt: Date
    public var lastOpened: Date?
    public var wantToRead: Bool
    public var finished: Bool
    public var collections: [String]
    public var position: ReadingPosition?
    public var bookmarks: [Bookmark]
    public var highlights: [Highlight]
    /// Chosen edition (where the file came from).
    public var editionID: String?
    public var updatedAt: Date

    public var id: String { book.id }

    public init(book: Book, format: BookFormat? = nil, file: String? = nil) {
        self.book = book; self.format = format; self.file = file; tracks = []; addedAt = .now; wantToRead = false
        finished = false; collections = []; bookmarks = []; highlights = []; updatedAt = .now
    }

    public var isAudio: Bool { book.mediaType == .audiobook }
    public var isPDF: Bool { format == .pdf }
    public var progress: Double { finished ? 1 : position?.total ?? 0 }
    public var isStarted: Bool { (position?.total ?? 0) > 0.001 && !finished }
    /// "NEW" badge: added in the last 3 days and never opened.
    public var isNew: Bool { lastOpened == nil && addedAt > Date.now.addingTimeInterval(-3 * 86400) && !finished }
    public var totalDuration: TimeInterval? {
        let sum = tracks.compactMap(\.duration).reduce(0, +)
        return sum > 0 ? sum : book.duration
    }

    /// Kind label shown in Continue ("BOOK", "PDF", "AUDIOBOOK").
    public var kindLabel: String { isAudio ? "Audiobook" : (isPDF ? "PDF" : "Book") }
}

public enum LibraryFilter: String, CaseIterable, Sendable, Identifiable {
    case all = "All", wantToRead = "Want to Read", finished = "Finished", books = "Books", audiobooks = "Audiobooks", pdfs = "PDFs"
    public var id: String { rawValue }
}

public enum LibrarySort: String, CaseIterable, Sendable, Identifiable {
    case recent = "Recent", title = "Title", author = "Author", progress = "Progress", added = "Date Added"
    public var id: String { rawValue }

    public func apply(_ items: [ShelfItem]) -> [ShelfItem] {
        switch self {
        case .recent: items.sorted { ($0.lastOpened ?? $0.addedAt) > ($1.lastOpened ?? $1.addedAt) }
        case .title: items.sorted { $0.book.title.localizedStandardCompare($1.book.title) == .orderedAscending }
        case .author: items.sorted { BookText.lastName($0.book.authors.first ?? "~").localizedStandardCompare(BookText.lastName($1.book.authors.first ?? "~")) == .orderedAscending }
        case .progress: items.sorted { $0.progress > $1.progress }
        case .added: items.sorted { $0.addedAt > $1.addedAt }
        }
    }
}

/// The library on disk (Application Support/Shelf/library.json) with change callbacks for iCloud sync.
@MainActor @Observable
public final class LibraryStore {
    public private(set) var items: [String: ShelfItem] = [:]
    public private(set) var collections: [String] = []
    @ObservationIgnored public var onUserChange: (([String]) -> Void)?
    @ObservationIgnored public var onCollectionsChange: (() -> Void)?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored public let filesDirectory: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    public nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Shelf", isDirectory: true)
    }

    public init(directory: URL = LibraryStore.defaultDirectory) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("library.json")
        filesDirectory = directory.appendingPathComponent("Files", isDirectory: true)
        try? FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        load()
    }

    struct Saved: Codable { var items: [ShelfItem]; var collections: [String] }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder.shelf.decode(Saved.self, from: data) else { return }
        items = Dictionary(saved.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        collections = saved.collections
    }

    public func saveNow() {
        let saved = Saved(items: Array(items.values), collections: collections)
        if let data = try? JSONEncoder.shelf.encode(saved) { try? data.write(to: fileURL, options: .atomic) }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    // MARK: Reading

    public func item(_ id: String) -> ShelfItem? { items[id] }
    public func contains(_ id: String) -> Bool { items[id] != nil }

    public var all: [ShelfItem] { items.values.sorted { ($0.lastOpened ?? $0.addedAt) > ($1.lastOpened ?? $1.addedAt) } }

    public func filtered(_ f: LibraryFilter, collection: String? = nil) -> [ShelfItem] {
        let base = collection.map { c in all.filter { $0.collections.contains(c) } } ?? all
        switch f {
        case .all: return base
        case .wantToRead: return base.filter(\.wantToRead)
        case .finished: return base.filter(\.finished)
        case .books: return base.filter { !$0.isAudio && !$0.isPDF }
        case .audiobooks: return base.filter(\.isAudio)
        case .pdfs: return base.filter(\.isPDF)
        }
    }

    public func count(_ f: LibraryFilter) -> Int { filtered(f).count }
    public func count(collection: String) -> Int { items.values.filter { $0.collections.contains(collection) }.count }

    /// Continue: started and not finished, most recent first.
    public var continueItems: [ShelfItem] {
        items.values.filter(\.isStarted).sorted { ($0.position?.updatedAt ?? .distantPast) > ($1.position?.updatedAt ?? .distantPast) }
    }
    public var wantToRead: [ShelfItem] { all.filter { $0.wantToRead && !$0.finished } }
    public var recentlyAdded: [ShelfItem] { items.values.sorted { $0.addedAt > $1.addedAt } }

    // MARK: Files (device-local)

    public func localURL(_ item: ShelfItem) -> URL? {
        guard let file = item.file else { return nil }
        let url = filesDirectory.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func isDownloaded(_ item: ShelfItem) -> Bool {
        if item.isAudio { return localTrackCount(item) == item.tracks.count && !item.tracks.isEmpty }
        return localURL(item) != nil
    }

    public func trackURL(_ item: ShelfItem, _ track: AudioTrack) -> URL {
        filesDirectory.appendingPathComponent(Self.safe(item.id), isDirectory: true)
            .appendingPathComponent(String(format: "%03d.%@", track.index, track.url.pathExtension.isEmpty ? "mp3" : track.url.pathExtension))
    }

    public func localTrackCount(_ item: ShelfItem) -> Int {
        item.tracks.filter { FileManager.default.fileExists(atPath: trackURL(item, $0).path) }.count
    }

    /// Playable URL: the downloaded file if there is one, else stream.
    public func playableURL(_ item: ShelfItem, _ track: AudioTrack) -> URL {
        let local = trackURL(item, track)
        return FileManager.default.fileExists(atPath: local.path) ? local : track.url
    }

    public nonisolated static func safe(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" })
    }

    // MARK: Writing (user changes sync)

    public func upsert(_ item: ShelfItem, user: Bool = true) {
        var item = item
        item.updatedAt = .now
        items[item.id] = item
        scheduleSave()
        if user { onUserChange?([item.id]) }
    }

    /// Adds a book (no file yet) if missing; returns the item.
    @discardableResult
    public func add(_ book: Book) -> ShelfItem {
        if let existing = items[book.id] { return existing }
        let item = ShelfItem(book: book)
        upsert(item)
        return item
    }

    public func update(_ id: String, user: Bool = true, _ change: (inout ShelfItem) -> Void) {
        guard var item = items[id] else { return }
        change(&item)
        upsert(item, user: user)
    }

    public func setPosition(_ id: String, _ pos: ReadingPosition) {
        update(id) {
            $0.position = pos
            $0.lastOpened = .now
            if pos.total >= 0.995 && !$0.isAudio { $0.finished = true }
        }
    }

    public func toggleWantToRead(_ book: Book) {
        add(book)
        update(book.id) { $0.wantToRead.toggle() }
    }

    public func setFinished(_ id: String, _ finished: Bool) { update(id) { $0.finished = finished; if finished { $0.wantToRead = false } } }

    public func remove(_ id: String) {
        guard let item = items[id] else { return }
        if let file = item.file { try? FileManager.default.removeItem(at: filesDirectory.appendingPathComponent(file)) }
        try? FileManager.default.removeItem(at: filesDirectory.appendingPathComponent(Self.safe(id)))
        // Covers the Importer saved from the file (Files/Covers/<id>.<ext>).
        let covers = filesDirectory.appendingPathComponent("Covers", isDirectory: true)
        for f in (try? FileManager.default.contentsOfDirectory(at: covers, includingPropertiesForKeys: nil)) ?? []
            where f.deletingPathExtension().lastPathComponent == Self.safe(id) { try? FileManager.default.removeItem(at: f) }
        items[id] = nil
        scheduleSave()
        onUserChange?([id])
    }

    /// Deletes the downloaded file(s) but keeps the book, progress and notes.
    public func removeDownload(_ id: String) {
        guard let item = items[id] else { return }
        if let file = item.file { try? FileManager.default.removeItem(at: filesDirectory.appendingPathComponent(file)) }
        try? FileManager.default.removeItem(at: filesDirectory.appendingPathComponent(Self.safe(id)))
        update(id, user: false) { $0.file = nil }
    }

    // MARK: Collections

    public func createCollection(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !collections.contains(n) else { return }
        collections.append(n)
        scheduleSave()
        onCollectionsChange?()
    }

    public func deleteCollection(_ name: String) {
        collections.removeAll { $0 == name }
        for id in items.keys where items[id]!.collections.contains(name) { update(id) { $0.collections.removeAll { $0 == name } } }
        scheduleSave()
        onCollectionsChange?()
    }

    public func toggle(_ id: String, in collection: String) {
        update(id) { item in
            if item.collections.contains(collection) { item.collections.removeAll { $0 == collection } } else { item.collections.append(collection) }
        }
    }

    // MARK: Sync merge

    /// Merges entries from iCloud: newer `updatedAt` wins, but local file info always stays.
    public func merge(remote: [ShelfItem], removed: [String] = []) {
        var changed = false
        for r in remote {
            if let local = items[r.id] {
                guard r.updatedAt > local.updatedAt else { continue }
                var merged = r
                merged.file = local.file
                merged.format = local.format ?? r.format
                merged.book.coverURL = local.book.coverURL?.isFileURL == true ? local.book.coverURL : r.book.coverURL
                if merged.tracks.isEmpty { merged.tracks = local.tracks }
                items[r.id] = merged
            } else {
                var fresh = r
                fresh.file = nil
                if fresh.book.coverURL?.isFileURL == true { fresh.book.coverURL = nil }
                items[r.id] = fresh
            }
            changed = true
        }
        for id in removed where items[id] != nil && items[id]!.file == nil { items[id] = nil; changed = true }
        if changed { scheduleSave() }
    }

    public func mergeCollections(_ remote: [String]) {
        let union = collections + remote.filter { !collections.contains($0) }
        if union != collections { collections = union; scheduleSave() }
    }
}

public extension JSONEncoder {
    static var shelf: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }
}
public extension JSONDecoder {
    static var shelf: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }
}
