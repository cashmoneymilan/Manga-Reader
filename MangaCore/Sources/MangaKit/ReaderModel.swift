import Foundation
import Observation
import MangaCore

/// Persists the currently open reader session so iOS/macOS restarts reopen directly to the same chapter and page.
public struct ActiveReaderSession: Codable, Sendable, Equatable {
    public let series: SeriesMatch
    public let chapters: [MergedChapter]
    public let chapter: MergedChapter
    public let page: Int
    public let source: SourceID?
    /// Cached pages for `chapter` so restoring after background termination is instantaneous.
    public let pages: [Page]
    public let savedAt: Date

    public init(series: SeriesMatch, chapters: [MergedChapter], chapter: MergedChapter,
                page: Int, source: SourceID?, pages: [Page] = [], savedAt: Date = .now) {
        self.series = series
        self.chapters = chapters
        self.chapter = chapter
        self.page = page
        self.source = source
        self.pages = pages
        self.savedAt = savedAt
    }

    public static var defaultURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Manga", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("active-reader-session.json")
    }

    public static func save(_ session: ActiveReaderSession, to url: URL = defaultURL) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public static func load(from url: URL = defaultURL) -> ActiveReaderSession? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ActiveReaderSession.self, from: data)
    }

    public static func clear(at url: URL = defaultURL) {
        try? FileManager.default.removeItem(at: url)
    }
}

/// State for one reading session. Loads pages with source fallback, remembers progress,
/// moves between chapters and preloads the next one.
@MainActor @Observable
public final class ReaderModel {
    public enum SourceStatus: Equatable { case untried, failed, loaded(Int), saved(Int) }
    public enum Phase: Equatable { case loading, ready, failed }

    /// Number of immediate pages decoded into RAM first before kicking off deeper & next-chapter preloads.
    public static let priorityPreloadAhead = 6
    /// Pages ahead of the current page decoded into RAM for instant page turns.
    public static let hotPreloadAhead = 25
    /// Pages ahead of the current page prefetched to disk cache (covers a full chapter).
    public static let warmPreloadAhead = 60
    /// Pages behind the current page kept decoded in RAM for instant swipe-back.
    public static let preloadBehind = 2
    /// First N pages of the next chapter decoded into RAM so crossing chapter boundaries is instant.
    public static let nextChapterHotPages = 15
    /// Total pages of the next chapter warmed (RAM + disk cache).
    public static let nextChapterWarmPages = 35
    /// Pages preloaded for chapter N+2 once approaching the end of the current chapter.
    public static let nextNextChapterHotPages = 6
    public static let nextNextChapterWarmPages = 14
    private static let preloadConcurrency = 6

    public let app: AppModel
    public let series: SeriesMatch
    public let chapters: [MergedChapter]
    public private(set) var chapter: MergedChapter
    public private(set) var pages: [Page] = []
    public private(set) var phase: Phase = .loading
    public private(set) var source: SourceID?
    public private(set) var sourceStatus: [SourceID: SourceStatus] = [:]
    /// True while a chapter transition (next/previous/jump) is in flight; blocks overlapping chapter flips.
    public private(set) var isTransitioning = false
    /// "MangaPill didn't load this chapter, so it switched to MangaTown". Cleared after a few seconds by the view.
    public var notice: String?
    public var page: Int = 0 { didSet { if page != oldValue { pageChanged() } } }
    /// Already-loaded pages for the next chapter (local or preloaded) so the pager can render its first page
    /// directly when swiping past the end of the current chapter — no spinner or "Opening Chapter…" flash.
    public private(set) var nextChapterPreviewPages: [Page] = []
    /// Already-loaded pages for the previous chapter for seamless backward swipes.
    public private(set) var previousChapterPreviewPages: [Page] = []
    /// Called whenever the active chapter, page, or loaded pages change so the host can persist the session.
    @ObservationIgnored public var onSessionChange: ((ActiveReaderSession) -> Void)?

    @ObservationIgnored private var startPage: Int
    /// Source to try first on the first load (the one saved with reading progress, so page numbers line up).
    @ObservationIgnored private var startSource: SourceID?
    /// Cached pages from a restored session; consumed on first load so returning from background is instant.
    @ObservationIgnored private var initialPages: [Page]?
    @ObservationIgnored private var preloaded: [String: PagesReport] = [:]
    /// Chapters whose first image has already been verified (so transitions skip the async probe).
    @ObservationIgnored private var verifiedChapters: Set<String> = []
    @ObservationIgnored private var inFlightChapterPreloads: [String: Task<PagesReport?, Never>] = [:]
    @ObservationIgnored private var chapterImagePreloadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pagePreloadTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0

    public init(app: AppModel, series: SeriesMatch, chapters: [MergedChapter], start: MergedChapter, page: Int = 0,
                source: SourceID? = nil, initialPages: [Page]? = nil) {
        self.app = app
        self.series = series
        self.chapters = chapters
        self.chapter = start
        self.startPage = page
        let saved = app.library.entry(series.id)?.progress
        self.startSource = source ?? (saved?.chapterID == start.id ? saved?.sourceID : nil)
        self.initialPages = initialPages?.isEmpty == false ? initialPages : nil
    }

    public var index: Int? { chapters.firstIndex { $0.id == chapter.id } }
    public var hasNext: Bool { index.map { $0 + 1 < chapters.count } ?? false }
    public var hasPrevious: Bool { index.map { $0 > 0 } ?? false }
    public var sourceName: String { source.map(app.sourceName) ?? "" }
    public var isSaved: Bool { app.downloads.localPages(series: series.id, chapter: chapter.id) != nil }

    // MARK: Text chapters (light novels)

    /// Text chapters keep progress as a position out of this many, so the library's page/pageCount
    /// (Continue Reading, sync, "finished") work unchanged.
    public nonisolated static let textPositions = 1000
    /// The chapter comes as text (one page holding paragraphs), not page images.
    public var isText: Bool { series.kind.isText || pages.first?.text != nil }
    /// The chapter's paragraphs, minus a first line that only repeats the chapter heading.
    public var paragraphs: [String] { NovelText.dropHeading(pages.first?.text ?? [], number: chapter.number, title: chapter.title) }
    /// 0...1 through a text chapter. Setting it records progress.
    public var fraction: Double {
        get { Double(page) / Double(Self.textPositions - 1) }
        set { page = Int((min(max(newValue, 0), 1) * Double(Self.textPositions - 1)).rounded()) }
    }
    private var pageCount: Int { isText ? Self.textPositions : pages.count }

    /// Sources that have this chapter, in try order.
    public var chapterSources: [SourceID] {
        var seen = Set<SourceID>()
        return chapter.options.map(\.sourceID).filter { seen.insert($0).inserted }
    }

    /// Cancels any background page/chapter preloads (call when closing the reader).
    public func cancelPreloads() {
        pagePreloadTask?.cancel()
        pagePreloadTask = nil
        for (_, task) in inFlightChapterPreloads { task.cancel() }
        inFlightChapterPreloads.removeAll()
        for (_, task) in chapterImagePreloadTasks { task.cancel() }
        chapterImagePreloadTasks.removeAll()
    }

    public func load(prefer explicit: SourceID? = nil) async {
        pagePreloadTask?.cancel()
        pagePreloadTask = nil
        loadGeneration += 1
        let gen = loadGeneration
        let prefer = explicit ?? startSource
        startSource = nil
        let restored = explicit == nil ? initialPages : nil
        initialPages = nil

        if tryInstantLoad(prefer: prefer, explicit: explicit, restored: restored) {
            return
        }

        phase = .loading
        pages = []
        notice = nil
        sourceStatus = Dictionary(uniqueKeysWithValues: chapterSources.map { ($0, SourceStatus.untried) })

        do {
            let initialReport: PagesReport?
            if prefer == nil {
                if let cached = preloaded.removeValue(forKey: chapter.id) {
                    initialReport = cached
                } else if let inFlight = inFlightChapterPreloads.removeValue(forKey: chapter.id) {
                    initialReport = await inFlight.value
                } else {
                    initialReport = nil
                }
            } else {
                initialReport = nil
            }
            guard gen == loadGeneration else { return }

            let report: PagesReport
            if let ready = initialReport, verifiedChapters.contains(chapter.id) {
                report = ready
            } else {
                report = try await resolveVerifiedReport(for: chapter, prefer: prefer, initialReport: initialReport)
            }
            guard gen == loadGeneration else { return }
            applyReport(report, explicit: explicit)
        } catch {
            guard gen == loadGeneration else { return }
            for s in chapterSources where sourceStatus[s] == .untried { sourceStatus[s] = .failed }
            phase = .failed
        }
    }

    /// Synchronously finishes loading when the chapter is already available locally, restored, or preloaded & verified,
    /// avoiding any `.loading` spinner flash between chapters.
    private func tryInstantLoad(prefer: SourceID?, explicit: SourceID?, restored: [Page]?) -> Bool {
        let freshStatus = Dictionary(uniqueKeysWithValues: chapterSources.map { ($0, SourceStatus.untried) })
        if explicit == nil, let (src, local) = app.downloads.localPages(series: series.id, chapter: chapter.id) {
            sourceStatus = freshStatus
            source = src
            sourceStatus[src] = .saved(local.count)
            notice = nil
            finishLoading(local)
            return true
        }
        if let restored, !restored.isEmpty {
            sourceStatus = freshStatus
            if let src = prefer {
                source = src
                sourceStatus[src] = .loaded(restored.count)
            }
            notice = nil
            finishLoading(restored)
            return true
        }
        if explicit == nil, let prepared = app.takePrepared(seriesID: series.id, chapter: chapter, prefer: prefer) {
            sourceStatus = freshStatus
            applyReport(prepared, explicit: nil)
            return true
        }
        if prefer == nil, verifiedChapters.contains(chapter.id),
           let cached = preloaded.removeValue(forKey: chapter.id) {
            sourceStatus = freshStatus
            applyReport(cached, explicit: explicit)
            return true
        }
        return false
    }

    private func applyReport(_ report: PagesReport, explicit: SourceID?) {
        verifiedChapters.insert(chapter.id)
        for f in report.skipped { sourceStatus[f.sourceID] = .failed }
        sourceStatus[report.source] = .loaded(report.pages.count)
        source = report.source
        if let first = report.skipped.first, explicit == nil {
            notice = "\(app.sourceName(first.sourceID)) didn't load this chapter, so it switched to \(app.sourceName(report.source))"
        } else {
            notice = nil
        }
        finishLoading(report.pages)
    }

    /// Fetches a chapter's pages and verifies the first image loads, falling back across sources if a source
    /// lists broken image URLs.
    private func resolveVerifiedReport(for targetChapter: MergedChapter,
                                       prefer: SourceID?,
                                       initialReport: PagesReport?) async throws -> PagesReport {
        var report: PagesReport
        if let initialReport {
            report = initialReport
        } else {
            report = try await app.aggregator.pagesReport(for: targetChapter, prefer: prefer)
        }
        var badImages = Set<SourceID>()
        while !series.kind.isText, report.pages.first?.text == nil, let first = report.pages.first,
              (try? await app.imageLoader.data(first.imageURL, headers: first.headers)) == nil {
            try Task.checkCancellation()
            badImages.insert(report.source)
            let earlier = report.skipped
            report = try await app.aggregator.pagesReport(for: targetChapter, excluding: badImages)
            report = PagesReport(source: report.source, chapter: report.chapter, pages: report.pages,
                                 skipped: earlier + badImages.map { SourceFailure(sourceID: $0, message: "images didn't load", isTimeout: false) } + report.skipped)
        }
        return report
    }

    private func finishLoading(_ newPages: [Page]) {
        let target = min(startPage, max((newPages.first?.text != nil ? Self.textPositions : newPages.count) - 1, 0))
        startPage = 0
        pages = newPages
        phase = .ready
        if page != target {
            page = target
        } else {
            pageChanged()
        }
        pruneDistantPreloads()
        refreshAdjacentPreviews()
    }

    public func switchSource(_ id: SourceID) async {
        startPage = page
        await load(prefer: id)
    }

    private func rememberCurrentChapterForBackSwipe() {
        guard phase == .ready, !pages.isEmpty, let src = source,
              let opt = chapter.options.first(where: { $0.sourceID == src }) else { return }
        if preloaded[chapter.id] == nil {
            preloaded[chapter.id] = PagesReport(source: src, chapter: opt, pages: pages, skipped: [])
            verifiedChapters.insert(chapter.id)
        }
    }

    public func open(_ c: MergedChapter, page p: Int = 0) async {
        guard !isTransitioning else { return }
        isTransitioning = true
        defer { isTransitioning = false }
        rememberCurrentChapterForBackSwipe()
        chapter = c
        startPage = p
        initialPages = nil
        await load()
    }

    /// Synchronously advances to the next chapter if it is already downloaded or preloaded & verified.
    /// Returns true if the transition completed immediately with zero loading state.
    @discardableResult
    public func nextChapterIfReady() -> Bool {
        guard phase == .ready, !isTransitioning, let i = index, i + 1 < chapters.count else { return false }
        let next = chapters[i + 1]
        guard isChapterInstantlyReady(next) else { return false }
        isTransitioning = true
        defer { isTransitioning = false }
        rememberCurrentChapterForBackSwipe()
        pagePreloadTask?.cancel()
        pagePreloadTask = nil
        loadGeneration += 1
        chapter = next
        startPage = 0
        initialPages = nil
        startSource = nil
        return tryInstantLoad(prefer: nil, explicit: nil, restored: nil)
    }

    /// Synchronously moves to the previous chapter if it is already downloaded or preloaded & verified.
    @discardableResult
    public func previousChapterIfReady(toEnd: Bool = false) -> Bool {
        guard phase == .ready, !isTransitioning, let i = index, i > 0 else { return false }
        let prev = chapters[i - 1]
        guard isChapterInstantlyReady(prev) else { return false }
        isTransitioning = true
        defer { isTransitioning = false }
        rememberCurrentChapterForBackSwipe()
        pagePreloadTask?.cancel()
        pagePreloadTask = nil
        loadGeneration += 1
        chapter = prev
        startPage = toEnd ? Int.max : 0
        initialPages = nil
        startSource = nil
        return tryInstantLoad(prefer: nil, explicit: nil, restored: nil)
    }

    private func isChapterInstantlyReady(_ c: MergedChapter) -> Bool {
        if app.downloads.localPages(series: series.id, chapter: c.id) != nil { return true }
        return preloaded[c.id] != nil && verifiedChapters.contains(c.id)
    }

    public func nextChapter() async {
        if nextChapterIfReady() { return }
        guard phase == .ready, !isTransitioning, let i = index, i + 1 < chapters.count else { return }
        await open(chapters[i + 1])
    }

    public func previousChapter(toEnd: Bool = false) async {
        if previousChapterIfReady(toEnd: toEnd) { return }
        guard phase == .ready, !isTransitioning, let i = index, i > 0 else { return }
        await open(chapters[i - 1], page: toEnd ? Int.max : 0)
    }

    public var currentSession: ActiveReaderSession {
        ActiveReaderSession(series: series, chapters: chapters, chapter: chapter, page: page, source: source, pages: pages)
    }

    private func pageChanged() {
        guard phase == .ready, !pages.isEmpty else { return }
        app.library.recordProgress(series: series, chapter: chapter, page: page, pageCount: pageCount, source: source)
        onSessionChange?(currentSession)
        if isText {
            if fraction > 0.2 { scheduleAdjacentChapterPreloads(forPage: page) }
            return
        }
        startPagePreload(around: page)
    }

    private func startPagePreload(around p: Int) {
        pagePreloadTask?.cancel()
        let currentPages = pages
        let loader = app.imageLoader
        pagePreloadTask = Task { [weak self] in
            // 1. Immediate priority batch: current page + next 6 + previous 1 into RAM.
            let priorityAheadEnd = min(p + Self.priorityPreloadAhead, currentPages.count - 1)
            var priorityIndices: [Int] = []
            if currentPages.indices.contains(p) { priorityIndices.append(p) }
            if p + 1 <= priorityAheadEnd { priorityIndices.append(contentsOf: (p + 1)...priorityAheadEnd) }
            if currentPages.indices.contains(p - 1) { priorityIndices.append(p - 1) }
            await Self.warmImages(priorityIndices.map { currentPages[$0] }, toMemory: true, concurrency: Self.preloadConcurrency, loader: loader)
            guard !Task.isCancelled else { return }

            // 2. Immediately begin warming the next chapter (and N+2 when approaching chapter end)
            // so swiping across a chapter boundary never hits a loading spinner.
            self?.scheduleAdjacentChapterPreloads(forPage: p)

            // 3. Hot RAM window: up to 20 pages ahead + 2 behind decoded into memory.
            let hotAheadStart = priorityAheadEnd + 1
            let hotAheadEnd = min(p + Self.hotPreloadAhead, currentPages.count - 1)
            var hotIndices: [Int] = []
            if hotAheadStart <= hotAheadEnd { hotIndices.append(contentsOf: hotAheadStart...hotAheadEnd) }
            if Self.preloadBehind > 1 {
                for b in stride(from: p - 2, through: max(0, p - Self.preloadBehind), by: -1) where currentPages.indices.contains(b) {
                    hotIndices.append(b)
                }
            }
            if !hotIndices.isEmpty {
                await Self.warmImages(hotIndices.map { currentPages[$0] }, toMemory: true, concurrency: Self.preloadConcurrency, loader: loader)
            }
            guard !Task.isCancelled else { return }

            // 4. Deep disk window: up to 60 pages ahead downloaded to disk cache so long chapters never stall.
            let warmStart = hotAheadEnd + 1
            let warmEnd = min(p + Self.warmPreloadAhead, currentPages.count - 1)
            if warmStart <= warmEnd {
                await Self.warmImages((warmStart...warmEnd).map { currentPages[$0] }, toMemory: false, concurrency: 4, loader: loader)
            }
        }
    }

    private func scheduleAdjacentChapterPreloads(forPage p: Int) {
        guard let i = index else { return }
        // Always warm the next chapter (N+1) right away.
        if i + 1 < chapters.count {
            preloadChapter(chapters[i + 1], hotCount: Self.nextChapterHotPages, warmCount: Self.nextChapterWarmPages)
        }
        // Once past halfway on short chapters or within 12 pages of the end, also warm chapter N+2.
        if i + 2 < chapters.count, (pages.count <= 16 || p >= max(0, pages.count - 12)) {
            preloadChapter(chapters[i + 2], hotCount: Self.nextNextChapterHotPages, warmCount: Self.nextNextChapterWarmPages)
        }
    }

    private func preloadChapter(_ target: MergedChapter, hotCount: Int, warmCount: Int) {
        if let (_, local) = app.downloads.localPages(series: series.id, chapter: target.id) {
            refreshAdjacentPreviews()
            warmChapterImages(chapterID: target.id, pages: local, hotCount: hotCount, warmCount: 0)
            return
        }
        if let existing = preloaded[target.id], verifiedChapters.contains(target.id) {
            refreshAdjacentPreviews()
            warmChapterImages(chapterID: target.id, pages: existing.pages, hotCount: hotCount, warmCount: warmCount)
            return
        }
        guard inFlightChapterPreloads[target.id] == nil else { return }

        let task = Task<PagesReport?, Never> { [weak self] in
            guard let self else { return nil }
            defer { self.inFlightChapterPreloads[target.id] = nil }
            guard let report = try? await self.resolveVerifiedReport(for: target, prefer: nil, initialReport: nil),
                  !Task.isCancelled else { return nil }
            self.preloaded[target.id] = report
            self.verifiedChapters.insert(target.id)
            self.refreshAdjacentPreviews()
            self.warmChapterImages(chapterID: target.id, pages: report.pages, hotCount: hotCount, warmCount: warmCount)
            return report
        }
        inFlightChapterPreloads[target.id] = task
    }

    private func warmChapterImages(chapterID: String, pages targetPages: [Page], hotCount: Int, warmCount: Int) {
        let imagePages = targetPages.filter { $0.text == nil }
        guard !imagePages.isEmpty, chapterImagePreloadTasks[chapterID] == nil else { return }
        let loader = app.imageLoader
        let hot = Array(imagePages.prefix(hotCount))
        let warm = warmCount > hotCount ? Array(imagePages.dropFirst(hotCount).prefix(warmCount - hotCount)) : []
        chapterImagePreloadTasks[chapterID] = Task { [weak self] in
            defer { self?.chapterImagePreloadTasks[chapterID] = nil }
            await Self.warmImages(hot, toMemory: true, concurrency: Self.preloadConcurrency, loader: loader)
            guard !Task.isCancelled, !warm.isEmpty else { return }
            await Self.warmImages(warm, toMemory: false, concurrency: 4, loader: loader)
        }
    }

    private func refreshAdjacentPreviews() {
        let nextPages: [Page] = {
            guard let i = index, i + 1 < chapters.count else { return [] }
            let c = chapters[i + 1]
            if let (_, local) = app.downloads.localPages(series: series.id, chapter: c.id) { return local }
            if verifiedChapters.contains(c.id), let cached = preloaded[c.id] { return cached.pages }
            return []
        }()
        if nextChapterPreviewPages != nextPages { nextChapterPreviewPages = nextPages }

        let prevPages: [Page] = {
            guard let i = index, i > 0 else { return [] }
            let c = chapters[i - 1]
            if let (_, local) = app.downloads.localPages(series: series.id, chapter: c.id) { return local }
            if verifiedChapters.contains(c.id), let cached = preloaded[c.id] { return cached.pages }
            return []
        }()
        if previousChapterPreviewPages != prevPages { previousChapterPreviewPages = prevPages }
    }

    private func pruneDistantPreloads() {
        guard let i = index else { return }
        let keepRange = max(0, i - 2)...min(chapters.count - 1, i + 3)
        let keepIDs = Set(keepRange.map { chapters[$0].id })
        for key in Array(preloaded.keys) where !keepIDs.contains(key) {
            preloaded.removeValue(forKey: key)
            verifiedChapters.remove(key)
        }
        for (key, task) in inFlightChapterPreloads where !keepIDs.contains(key) {
            task.cancel()
            inFlightChapterPreloads.removeValue(forKey: key)
        }
        for (key, task) in chapterImagePreloadTasks where !keepIDs.contains(key) {
            task.cancel()
            chapterImagePreloadTasks.removeValue(forKey: key)
        }
    }

    private static func warmImages(_ pages: [Page], toMemory: Bool, concurrency: Int, loader: ImageLoader) async {
        guard !pages.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var started = 0
            for page in pages where page.text == nil {
                if Task.isCancelled { break }
                if started >= concurrency { await group.next() }
                let url = page.imageURL
                let headers = page.headers.isEmpty ? nil : page.headers
                group.addTask {
                    if toMemory {
                        _ = try? await loader.image(url, headers: headers)
                    } else {
                        _ = try? await loader.data(url, headers: headers)
                    }
                }
                started += 1
            }
        }
    }
}
