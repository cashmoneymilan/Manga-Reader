import Foundation
import Observation
import MangaCore

public enum ReadingMode: String, Codable, CaseIterable, Sendable {
    case single, double, vertical
    public var label: String {
        switch self { case .single: "Single page"; case .double: "Two pages"; case .vertical: "Vertical scroll" }
    }
}

public enum ReadingDirection: String, Codable, CaseIterable, Sendable {
    case rightToLeft, leftToRight
    public var label: String { self == .rightToLeft ? "Right to left" : "Left to right" }
}

/// Reader preferences, saved in UserDefaults.
public struct ReaderSettings: Codable, Equatable, Sendable {
    public var mode: ReadingMode
    public var direction: ReadingDirection
    public init(mode: ReadingMode, direction: ReadingDirection = .rightToLeft) { self.mode = mode; self.direction = direction }
}

/// Sources, library, downloads and caches for the app.
@MainActor @Observable
public final class AppModel {
    public let defaultMode: ReadingMode
    public let aggregator: Aggregator
    public let library: LibraryStore
    public let downloads: DownloadStore
    public let contentFilter: ContentFilter
    /// Cover and page images.
    public nonisolated let imageLoader: ImageLoader
    public var settings: ReaderSettings { didSet { saveSettings() } }
    /// Light-novel reader typography and theme (TextReader.swift), saved in UserDefaults.
    public var textSettings: TextReaderSettings { didSet { textSettings.save(key: TextReaderSettings.key) } }

    public private(set) var trending: [SeriesMatch] = []
    public private(set) var latest: [LatestRelease] = []
    public var importNotice: String?
    public private(set) var trendingFailed = false
    public private(set) var checkingUpdates = false
    @ObservationIgnored private var chapterCache: [String: MergedChapterList] = [:]
    @ObservationIgnored private let pill: MangaPillSource

    public init(defaultMode: ReadingMode, directory: URL? = nil,
                sources customSources: [any MangaSource]? = nil) {
        self.defaultMode = defaultMode
        let client = URLSessionHTTPClient()
        pill = MangaPillSource(client: client)
        let dir = directory ?? LibraryStore.defaultDirectory
        imageLoader = directory.map { ImageLoader(directory: $0.appendingPathComponent("images", isDirectory: true)) } ?? .main
        aggregator = Aggregator(sources: customSources ?? MangaSources.all(client: client))
        library = LibraryStore(directory: dir)
        downloads = DownloadStore(root: dir.appendingPathComponent("Downloads", isDirectory: true))
        contentFilter = ContentFilter(prefix: "main.")
        if let data = UserDefaults.standard.data(forKey: "readerSettings"),
           let s = try? JSONDecoder().decode(ReaderSettings.self, from: data) {
            settings = s
        } else {
            settings = ReaderSettings(mode: defaultMode)
        }
        textSettings = TextReaderSettings.saved(key: TextReaderSettings.key)
        downloads.attach(self)
    }

    @ObservationIgnored private var prepared: (id: String, chapter: MergedChapter, preferred: SourceID?,
                                               report: PagesReport, until: ContinuousClock.Instant)?
    @ObservationIgnored private var preparation = 0

    public func clearCache() {
        chapterCache = [:]
        prepared = nil
        preparation += 1
    }

    /// Warm only the next reading position on the open series. Never record progress here.
    public func prepareReading(_ list: MergedChapterList) async {
        preparation += 1
        let generation = preparation
        let id = list.series.id
        let disabled = contentFilter.disabledSources
        guard !Task.isCancelled, !list.isOfflineFallback, !list.series.kind.isText,
              let target = nextChapter(in: list),
              downloads.localPages(series: id, chapter: target.chapter.id) == nil,
              target.chapter.options.allSatisfy({ !disabled.contains($0.sourceID) }) else { return }
        let progress = library.entry(id)?.progress
        let preferred = progress?.chapterID == target.chapter.id ? progress?.sourceID : nil
        if let entry = prepared, entry.until > .now, entry.id == id,
           entry.chapter == target.chapter, entry.preferred == preferred { return }
        guard let report = try? await aggregator.pagesReport(for: target.chapter, prefer: preferred),
              let first = report.pages.first, first.text == nil, !Task.isCancelled,
              generation == preparation else { return }
        do {
            try await imageLoader.warm(first)
            if target.page > 0, report.pages.indices.contains(target.page), !Task.isCancelled {
                try await imageLoader.warm(report.pages[target.page])
            }
        } catch { return }
        guard generation == preparation, !Task.isCancelled else { return }
        prepared = (id, target.chapter, preferred, report, .now.advanced(by: .seconds(120)))
    }

    func takePrepared(seriesID: String, chapter: MergedChapter, prefer: SourceID?) -> PagesReport? {
        guard let entry = prepared, entry.until > .now, entry.id == seriesID,
              entry.chapter == chapter, entry.preferred == prefer,
              !contentFilter.disabledSources.contains(entry.report.source) else { return nil }
        prepared = nil
        return entry.report
    }

    public func loadLatest() async {
        if let items = try? await pill.latestReleases() { latest = items }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: "readerSettings") }
    }

    public func sourceName(_ id: SourceID?) -> String {
        guard let id else { return "" }
        return aggregator.sources.first { $0.id == id }?.name ?? id.rawValue
    }

    public var sourceNames: [(id: SourceID, name: String)] { aggregator.sources.map { ($0.id, $0.name) } }

    // MARK: Search and discovery

    public func search(_ query: String) async -> SearchReport {
        await aggregator.searchReport(query, disabledSources: contentFilter.disabledSources)
    }

    public func loadTrending() async {
        do {
            let items = try await pill.trending()
            trending = items.map { SeriesMatch(id: Aggregator.normalize($0.title), title: $0.title, sources: [$0]) }
            trendingFailed = false
        } catch {
            trendingFailed = trending.isEmpty
        }
    }

    /// A trending/single-source item only knows one source; search all sources so fallbacks work.
    public func expand(_ series: SeriesMatch) async -> SeriesMatch {
        guard series.sources.count < 2 else { return series }
        let matches = await search(series.title).matches
        return matches.first { $0.id == series.id } ?? series
    }

    // MARK: Chapters

    public func cachedChapters(_ seriesID: String) -> MergedChapterList? { chapterCache[seriesID] }

    /// Local cover image if this series has downloaded chapters, otherwise its remote cover URL.
    public func coverURL(for series: SeriesMatch) -> URL? {
        downloads.coverURL(for: series.id, fallback: series.coverURL)
    }

    public func chapters(for series: SeriesMatch, refresh: Bool = false,
                         onPreview: (@MainActor (MergedChapterList) -> Void)? = nil) async -> MergedChapterList {
        if !refresh, let cached = chapterCache[series.id] { return cached }
        let list: MergedChapterList
        if !refresh, let onPreview, series.sources.count == 1,
           !contentFilter.disabledSources.contains(series.sources[0].sourceID) {
            // The selected source can answer while the other catalogs are still searching.
            async let expanded = expand(series)
            let preview = await aggregator.chapters(for: series)
            if !Task.isCancelled, !preview.chapters.isEmpty, library.entry(series.id)?.progress == nil {
                onPreview(preview)
            }
            let full = await expanded
            if full == series || Task.isCancelled {
                list = preview
            } else {
                let merged = await aggregator.chapters(for: full, reusing: preview)
                list = merged.chapters.isEmpty && !preview.chapters.isEmpty ? preview : merged
            }
        } else {
            list = await aggregator.chapters(for: expand(series))
        }
        guard !Task.isCancelled else { return list }
        if !list.chapters.isEmpty {
            chapterCache[series.id] = list
            library.recordChapters(list, markSeen: true)
            return list
        }
        // Offline or all sources failed: show downloaded chapters on this device instead of an empty error screen.
        if let offline = downloads.offlineChapterList(for: series) {
            return offline
        }
        return list
    }

    /// Enqueues the next `n` chapters starting at where the user will read next (skipping already-saved ones).
    public func downloadNext(_ n: Int, of series: SeriesMatch) async {
        let list = await chapters(for: series)
        guard let next = nextChapter(in: list),
              let i = list.chapters.firstIndex(where: { $0.id == next.chapter.id }) else { return }
        let slice = Array(list.chapters[i..<min(i + n, list.chapters.count)])
        downloads.enqueue(list.series, slice)
    }

    /// Enqueues every unread chapter of a series (skipping already-saved ones).
    public func downloadUnread(of series: SeriesMatch) async {
        let list = await chapters(for: series)
        let read = library.entry(list.series.id)?.readChapters ?? []
        let unread = list.chapters.filter { !read.contains($0.id) }
        guard !unread.isEmpty else { return }
        downloads.enqueue(list.series, unread)
    }

    /// Enqueues the newest `count` chapters of a series (used by Updates > Download New).
    public func downloadNewest(_ count: Int, of series: SeriesMatch) async {
        guard count > 0 else { return }
        let list = await chapters(for: series)
        guard !list.chapters.isEmpty else { return }
        downloads.enqueue(list.series, Array(list.chapters.suffix(count)))
    }

    /// Checks every followed series for new chapters (a few at a time).
    public func checkUpdates() async {
        guard !checkingUpdates else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        let followed = library.followed.map(\.series)
        await withTaskGroup(of: MergedChapterList?.self) { group in
            var iterator = followed.makeIterator()
            func addNext() {
                if let s = iterator.next() {
                    group.addTask { [aggregator] in
                        let list = await aggregator.chapters(for: s)
                        return list.chapters.isEmpty ? nil : list
                    }
                }
            }
            for _ in 0..<3 { addNext() }
            while let result = await group.next() {
                if let list = result {
                    chapterCache[list.series.id] = list
                    library.recordChapters(list, markSeen: false)
                }
                addNext()
            }
        }
    }

    /// The chapter to open from a series page: resume, else first unread after the last read, else chapter 1.
    public func nextChapter(in list: MergedChapterList) -> (chapter: MergedChapter, page: Int)? {
        let entry = library.entry(list.series.id)
        if let p = entry?.progress, let i = list.chapters.firstIndex(where: { $0.id == p.chapterID }) {
            if !p.isFinished { return (list.chapters[i], p.page) }
            if i + 1 < list.chapters.count { return (list.chapters[i + 1], 0) }
            return (list.chapters[i], 0)
        }
        return list.chapters.first.map { ($0, 0) }
    }
}
