import Foundation
import Observation
import os
import MangaCore

/// Where the reader stopped in a series.
public struct ReadingProgress: Codable, Hashable, Sendable {
    public var chapterID: String
    public var chapterNumber: Double?
    public var chapterTitle: String
    public var page: Int          // 0-based
    public var pageCount: Int
    public var sourceID: SourceID?
    public var updatedAt: Date

    public var isFinished: Bool { pageCount > 0 && page >= pageCount - 1 }
    /// Imported progress marker. Real reading always wins over it in a merge.
    public var isImported: Bool { sourceID == nil && pageCount == 0 }
    public var fraction: Double { pageCount > 0 ? Double(page + 1) / Double(pageCount) : 0 }
    /// Text chapters (light novels) store a position out of ReaderModel.textPositions, not a page.
    public var isTextPosition: Bool { pageCount == ReaderModel.textPositions }
    /// "Page 7 of 24", or "43% read" for a text chapter; "Up next" before it's opened.
    public var positionLabel: String {
        guard pageCount > 0 else { return "Up next" }
        if isTextPosition { return "\(max(1, Int((Double(page) / Double(pageCount - 1) * 100).rounded())))% read" }
        return "Page \(page + 1) of \(pageCount)"
    }
}

/// One series the user has touched: followed, reading, or both.
public struct LibraryEntry: Codable, Hashable, Identifiable, Sendable {
    public var series: SeriesMatch
    public var followed: Bool
    public var addedAt: Date
    public var progress: ReadingProgress?
    /// MergedChapter ids the user finished.
    public var readChapters: Set<String> = []
    /// Latest chapter number when the user last opened the series (for "new" badges).
    public var seenLatest: Double?
    /// Latest chapter number found by the last update check.
    public var latest: Double?
    public var latestTitle: String?
    public var latestFoundAt: Date?
    public var chapterCount: Int?
    public var status: PublicationStatus?
    public var lastChecked: Date?
    /// Last change the user made (follow, read, progress). Drives iCloud merging.
    public var modifiedAt: Date?
    /// Sources that answered the last chapter check. When this set grows, the extra chapters
    /// are old chapters the new source has, not new releases, so the "new" baseline resets.
    public var answeredSources: [String]?
    /// Every chapter numbered below this counts as read (imported reading history).
    public var readThrough: Double?

    public var id: String { series.id }

    /// Chapters out since the user last looked (whole numbers only, never negative).
    public var newCount: Int {
        guard followed, let latest, let seen = seenLatest, latest > seen else { return 0 }
        return max(1, Int(latest.rounded(.down) - seen.rounded(.down)))
    }
}

/// The user's library, saved as JSON in Application Support/Manga/library.json.
@MainActor @Observable
public final class LibraryStore {
    public private(set) var entries: [String: LibraryEntry] = [:]
    @ObservationIgnored private let file: URL

    public init(directory: URL = LibraryStore.defaultDirectory) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("library.json")
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder.manga.decode([String: LibraryEntry].self, from: data) {
            entries = decoded
        }
    }

    public nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Manga", isDirectory: true)
    }

    // MARK: Queries

    public func entry(_ seriesID: String) -> LibraryEntry? { entries[seriesID] }
    public func isFollowed(_ seriesID: String) -> Bool { entries[seriesID]?.followed ?? false }

    /// Series with unfinished or recent progress, most recent first.
    public var continueReading: [LibraryEntry] {
        entries.values.filter { $0.progress != nil }
            .sorted { ($0.progress?.updatedAt ?? .distantPast) > ($1.progress?.updatedAt ?? .distantPast) }
    }

    public var followed: [LibraryEntry] {
        entries.values.filter(\.followed).sorted { $0.series.title.localizedCaseInsensitiveCompare($1.series.title) == .orderedAscending }
    }

    /// Followed series with new chapters first (newest find first), then the rest by latest find.
    public var updates: [LibraryEntry] {
        followed.sorted { a, b in
            if (a.newCount > 0) != (b.newCount > 0) { return a.newCount > 0 }
            return (a.latestFoundAt ?? .distantPast) > (b.latestFoundAt ?? .distantPast)
        }
    }

    public var totalNew: Int { followed.reduce(0) { $0 + $1.newCount } }

    // MARK: Changes

    public func follow(_ series: SeriesMatch, _ on: Bool = true) {
        var e = entries[series.id] ?? LibraryEntry(series: series, followed: false, addedAt: .now)
        e.followed = on
        e.series = series
        e.modifiedAt = .now
        if on, e.seenLatest == nil { e.seenLatest = e.latest }
        entries[series.id] = e
        markDirty(series.id)
        save()
    }

    /// Records chapter-list facts after loading a series page; opening it clears the "new" badge.
    public func recordChapters(_ list: MergedChapterList, markSeen: Bool) {
        guard var e = entries[list.series.id] else { return }
        let latest = list.latest
        if let n = latest?.number, n != e.latest { e.latest = n; e.latestFoundAt = .now }
        e.latestTitle = latest?.displayTitle
        e.chapterCount = list.mainChapterCount
        e.status = list.details.first?.status
        e.lastChecked = .now
        e.series = list.series
        let answered = list.details.filter { !$0.chapters.isEmpty }.map(\.summary.sourceID.rawValue).sorted()
        let gainedSource = !Set(answered).isSubset(of: Set(e.answeredSources ?? []))
        e.answeredSources = answered
        if markSeen || (e.followed && e.seenLatest == nil) || gainedSource { e.seenLatest = e.latest }
        if let through = e.readThrough {
            e.readChapters.formUnion(list.chapters.filter { ($0.number ?? .infinity) < through }.map(\.id))
        }
        entries[list.series.id] = e
        save()
    }

    public func recordProgress(series: SeriesMatch, chapter: MergedChapter, page: Int, pageCount: Int, source: SourceID?) {
        var e = entries[series.id] ?? LibraryEntry(series: series, followed: false, addedAt: .now)
        e.progress = ReadingProgress(chapterID: chapter.id, chapterNumber: chapter.number, chapterTitle: chapter.displayTitle,
                                     page: page, pageCount: pageCount, sourceID: source, updatedAt: .now)
        if pageCount > 0, page >= pageCount - 1 { e.readChapters.insert(chapter.id) }
        e.modifiedAt = .now
        entries[series.id] = e
        markDirty(series.id)
        save()
    }

    public func setRead(_ chapterIDs: [String], in series: SeriesMatch, read: Bool) {
        var e = entries[series.id] ?? LibraryEntry(series: series, followed: false, addedAt: .now)
        if read { e.readChapters.formUnion(chapterIDs) } else { e.readChapters.subtract(chapterIDs) }
        e.modifiedAt = .now
        entries[series.id] = e
        markDirty(series.id)
        save()
    }

    public func removeProgress(_ seriesID: String) {
        guard var e = entries[seriesID] else { return }
        e.progress = nil
        e.modifiedAt = .now
        entries[seriesID] = e   // kept (not deleted) so the removal syncs to other devices
        markDirty(seriesID)
        save()
    }

    @ObservationIgnored private let writer = LibraryWriter()
    /// Called with entry ids the user changed, so the iCloud sync can upload them.
    @ObservationIgnored public var onUserChange: (([String]) -> Void)?
    private func markDirty(_ id: String) { onUserChange?([id]) }

    /// Applies entries from another device. Newer user changes win; read marks are merged.
    /// Reading position: real reading beats an imported position whatever the timestamps, then the newer one wins.
    /// A missing remote position never clears a local one: a fresh device (or an old build that stamped its
    /// imports as new) must not wipe the reader's current position.
    public func merge(remote: [LibraryEntry]) {
        var changed = false
        for r in remote {
            guard let local = entries[r.id] else { entries[r.id] = r; changed = true; continue }
            var m = local
            let remoteNewer = (r.modifiedAt ?? .distantPast) > (local.modifiedAt ?? .distantPast)
            if remoteNewer {
                m.followed = r.followed
                m.modifiedAt = r.modifiedAt
                if r.followed, m.seenLatest == nil { m.seenLatest = r.seenLatest }
            }
            m.progress = Self.better(local.progress, r.progress)
            m.readChapters.formUnion(r.readChapters)
            if let rs = r.seenLatest { m.seenLatest = max(m.seenLatest ?? rs, rs) }
            if m != local { entries[r.id] = m; changed = true }
        }
        if changed { save() }
    }

    static func better(_ a: ReadingProgress?, _ b: ReadingProgress?) -> ReadingProgress? {
        guard let a else { return b }
        guard let b else { return a }
        if a.isImported != b.isImported { return a.isImported ? b : a }
        return b.updatedAt > a.updatedAt ? b : a
    }

    /// Imported reading history: "on chapter N" marks everything before N as read and puts N in
    /// Continue Reading at its first page. Chapter ids are "n:<number>", so no fetching is needed.
    public func applyHistory(_ items: [(series: SeriesMatch, chapter: Double)]) {
        for (series, n) in items {
            var e = entries[series.id] ?? LibraryEntry(series: series, followed: true, addedAt: .now)
            e.followed = true
            e.readThrough = n
            let whole = Int(n.rounded(.down))
            if whole > 0 { e.readChapters.formUnion((0..<whole).map { "n:\($0)" }.filter { $0 != "n:\(whole)" }) }
            let id = "n:" + MergedChapter.format(n)
            if e.progress == nil || (e.progress?.chapterNumber ?? 0) < n {
                e.progress = ReadingProgress(chapterID: id, chapterNumber: n, chapterTitle: "Chapter \(MergedChapter.format(n))",
                                             page: 0, pageCount: 0, sourceID: nil, updatedAt: Date(timeIntervalSince1970: 0))
            }
            entries[series.id] = e
        }
        save()
        onUserChange?(items.map(\.series.id))
    }

    /// Adds series as followed in one go. Returns how many were new.
    @discardableResult
    public func followAll(_ list: [SeriesMatch]) -> Int {
        var added = 0
        for s in list {
            if entries[s.id]?.followed == true { continue }
            var e = entries[s.id] ?? LibraryEntry(series: s, followed: false, addedAt: .now)
            e.followed = true
            entries[s.id] = e
            added += 1
        }
        save()
        onUserChange?(list.map(\.id))
        return added
    }

    /// Saves in order through one actor, so a slow older write can never land after a newer one.
    private func save() {
        let snapshot = entries
        let file = self.file
        Task { await writer.write(snapshot, to: file) }
    }
}

extension JSONEncoder {
    static var manga: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
}
extension JSONDecoder {
    static var manga: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

actor LibraryWriter {
    /// Set at once (not through the actor queue) so a save already queued can't recreate a wiped file.
    private nonisolated let retired = OSAllocatedUnfairLock(initialState: false)
    nonisolated func retire() { retired.withLock { $0 = true } }
    func write(_ entries: [String: LibraryEntry], to file: URL) {
        guard let data = try? JSONEncoder.manga.encode(entries) else { return }
        retired.withLock { done in if !done { try? data.write(to: file, options: .atomic) } }
    }
}
