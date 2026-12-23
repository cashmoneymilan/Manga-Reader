import Foundation
import Observation
import MangaCore

/// A chapter saved on this device.
public struct DownloadedChapter: Codable, Hashable, Sendable {
    public var seriesID: String
    public var seriesTitle: String
    public var coverURL: URL?
    public var chapter: MergedChapter
    public var sourceID: SourceID
    public var files: [String]      // file names inside the chapter folder, in page order
    public var bytes: Int64
    public var savedAt: Date
}

public enum DownloadState: Equatable, Sendable {
    case none
    case queued
    case downloading(Double)
    case done
    case failed(String)
}

/// An in-flight, queued, or failed download shown in the Downloads screen.
public struct QueuedDownload: Identifiable, Sendable {
    public var id: String { DownloadStore.key(series.id, chapter.id) }
    public let series: SeriesMatch
    public let chapter: MergedChapter
    public let state: DownloadState
}

/// Saves chapters to Application Support/Manga/Downloads/<series>/<chapter>/ and reads them back.
@MainActor @Observable
public final class DownloadStore {
    public private(set) var saved: [String: DownloadedChapter] = [:]     // key: seriesID/chapterID
    public private(set) var states: [String: DownloadState] = [:]
    @ObservationIgnored private var pendingMeta: [String: (series: SeriesMatch, chapter: MergedChapter)] = [:]
    @ObservationIgnored private var pendingOrder: [String] = []
    @ObservationIgnored let root: URL
    @ObservationIgnored private var queue: [(SeriesMatch, MergedChapter)] = []
    @ObservationIgnored private var workers = 0
    /// Chapters downloaded at the same time, and pages fetched at once inside each chapter.
    public nonisolated static let chapterWorkers = 3
    public nonisolated static let pagesPerChapter = 8
    @ObservationIgnored private weak var aggregatorHolder: AppModel?

    public init(root: URL = LibraryStore.defaultDirectory.appendingPathComponent("Downloads", isDirectory: true)) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    func attach(_ app: AppModel) { aggregatorHolder = app }

    public nonisolated static func key(_ seriesID: String, _ chapterID: String) -> String { "\(seriesID)/\(chapterID)" }
    /// A saved text chapter (light novel) is this one file: its paragraphs as a JSON array of strings.
    public nonisolated static let textFile = "text.json"
    public nonisolated static let coverFile = "cover.img"

    public func state(series: String, chapter: String) -> DownloadState {
        let k = Self.key(series, chapter)
        if saved[k] != nil { return .done }
        return states[k] ?? .none
    }

    public func isDownloaded(series: String, chapter: String) -> Bool {
        saved[Self.key(series, chapter)] != nil
    }

    public func hasDownloads(for seriesID: String) -> Bool {
        saved.values.contains { $0.seriesID == seriesID }
    }

    public func downloadedCount(for seriesID: String) -> Int {
        saved.values.reduce(0) { $0 + ($1.seriesID == seriesID ? 1 : 0) }
    }

    public func downloadedSeriesIDs() -> Set<String> {
        Set(saved.values.map(\.seriesID))
    }

    public func chapters(for seriesID: String) -> [DownloadedChapter] {
        saved.values.filter { $0.seriesID == seriesID }.sorted { ($0.chapter.number ?? 0) < ($1.chapter.number ?? 0) }
    }

    /// Local cover image saved alongside downloaded chapters, or `fallback` if none was saved.
    public func coverURL(for seriesID: String, fallback: URL? = nil) -> URL? {
        let local = root.appendingPathComponent(Self.safe(seriesID), isDirectory: true)
            .appendingPathComponent(Self.coverFile)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        return fallback
    }

    /// Builds a chapter list from downloaded chapters when the device is offline or sources don't answer.
    public func offlineChapterList(for series: SeriesMatch) -> MergedChapterList? {
        let savedChapters = chapters(for: series.id)
        guard !savedChapters.isEmpty else { return nil }
        return MergedChapterList(series: series, chapters: savedChapters.map(\.chapter), details: [], failures: [],
                                 isOfflineFallback: true)
    }

    /// Chapters currently downloading or waiting in the queue, in enqueue order.
    public var activeItems: [QueuedDownload] {
        pendingOrder.compactMap { k in
            guard let st = states[k], let meta = pendingMeta[k] else { return nil }
            switch st {
            case .downloading, .queued:
                return QueuedDownload(series: meta.series, chapter: meta.chapter, state: st)
            default:
                return nil
            }
        }
    }

    /// Chapters whose download failed and can be retried or dismissed.
    public var failedItems: [QueuedDownload] {
        pendingOrder.compactMap { k in
            guard let st = states[k], let meta = pendingMeta[k] else { return nil }
            if case .failed = st { return QueuedDownload(series: meta.series, chapter: meta.chapter, state: st) }
            return nil
        }
    }

    public var activeCount: Int {
        states.values.reduce(0) { n, st in
            switch st { case .queued, .downloading: n + 1; default: n }
        }
    }

    public var failedCount: Int {
        states.values.reduce(0) { n, st in
            if case .failed = st { return n + 1 }
            return n
        }
    }

    /// Downloaded chapters grouped by series, most recently saved series first.
    public var bySeries: [(seriesID: String, title: String, cover: URL?, chapters: [DownloadedChapter])] {
        Dictionary(grouping: saved.values, by: \.seriesID).map { id, items in
            let sorted = items.sorted { ($0.chapter.number ?? 0) < ($1.chapter.number ?? 0) }
            return (id, items[0].seriesTitle, coverURL(for: id, fallback: items[0].coverURL), sorted)
        }.sorted { a, b in
            (a.chapters.map(\.savedAt).max() ?? .distantPast) > (b.chapters.map(\.savedAt).max() ?? .distantPast)
        }
    }

    public var totalBytes: Int64 { saved.values.reduce(0) { $0 + $1.bytes } }

    /// Local page URLs if the chapter is saved.
    public func localPages(series: String, chapter: String) -> (SourceID, [Page])? {
        guard let d = saved[Self.key(series, chapter)] else { return nil }
        let dir = folder(series, chapter)
        if d.files == [Self.textFile] {
            // Text chapter: the paragraphs as a JSON array.
            let url = dir.appendingPathComponent(Self.textFile)
            guard let data = try? Data(contentsOf: url), let text = try? JSONDecoder().decode([String].self, from: data) else { return nil }
            return (d.sourceID, [Page(index: 0, imageURL: url, text: text)])
        }
        let pages = d.files.enumerated().map { Page(index: $0.offset, imageURL: dir.appendingPathComponent($0.element)) }
        return (d.sourceID, pages)
    }

    public func enqueue(_ series: SeriesMatch, _ chapters: [MergedChapter]) {
        for c in chapters where state(series: series.id, chapter: c.id) == .none || isFailed(series.id, c.id) {
            let k = Self.key(series.id, c.id)
            states[k] = .queued
            pendingMeta[k] = (series, c)
            if !pendingOrder.contains(k) { pendingOrder.append(k) }
            queue.append((series, c))
        }
        while workers < Self.chapterWorkers && workers < queue.count {
            workers += 1
            Task { await run() }
        }
    }

    public func cancel(series: String, chapter: String) {
        let k = Self.key(series, chapter)
        queue.removeAll { $0.0.id == series && $0.1.id == chapter }
        states[k] = nil
        pendingMeta[k] = nil
        pendingOrder.removeAll { $0 == k }
    }

    public func retry(series: String, chapter: String) {
        let k = Self.key(series, chapter)
        guard let meta = pendingMeta[k] else { return }
        enqueue(meta.series, [meta.chapter])
    }

    public func retryFailed() {
        let items = failedItems
        for item in items { enqueue(item.series, [item.chapter]) }
    }

    public func dismissFailed(series: String, chapter: String) {
        let k = Self.key(series, chapter)
        guard isFailed(series, chapter) else { return }
        states[k] = nil
        pendingMeta[k] = nil
        pendingOrder.removeAll { $0 == k }
    }

    public func delete(series: String, chapter: String) {
        let k = Self.key(series, chapter)
        saved[k] = nil
        states[k] = nil
        pendingMeta[k] = nil
        pendingOrder.removeAll { $0 == k }
        try? FileManager.default.removeItem(at: folder(series, chapter))
        // Clean up the series folder (and cached cover) once its last chapter is deleted.
        if !hasDownloads(for: series) {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(Self.safe(series)))
        }
    }

    public func deleteAll(series: String) {
        for d in chapters(for: series) { delete(series: series, chapter: d.chapter.id) }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(Self.safe(series)))
    }

    /// Deletes every downloaded chapter in this section (keeps the root folder intact).
    public func deleteAll() {
        cancelAll()
        let seriesIDs = downloadedSeriesIDs()
        saved = [:]
        for id in seriesIDs {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(Self.safe(id)))
        }
    }

    // MARK: Export

    /// Copies all downloaded chapters of one series into `<destination>/<Series Title>/<Chapter>/...`
    /// using human-readable names. Returns the created series folder URL.
    @discardableResult
    public func exportSeries(_ seriesID: String, to destination: URL) throws -> URL {
        let items = chapters(for: seriesID)
        guard let first = items.first else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        let seriesDir = destination.appendingPathComponent(Self.exportSafeName(first.seriesTitle), isDirectory: true)
        try fm.createDirectory(at: seriesDir, withIntermediateDirectories: true)
        if let cover = coverURL(for: seriesID), cover.isFileURL {
            let destCover = seriesDir.appendingPathComponent("cover.jpg")
            try? fm.removeItem(at: destCover)
            try? fm.copyItem(at: cover, to: destCover)
        }
        for d in items {
            let srcDir = folder(d.seriesID, d.chapter.id)
            let chapterName: String = {
                if let n = d.chapter.number {
                    let base = "Chapter \(MergedChapter.format(n))"
                    if let t = d.chapter.title, !t.isEmpty, t.lowercased() != base.lowercased() {
                        return "\(base) - \(t)"
                    }
                    return base
                }
                return d.chapter.displayTitle
            }()
            let destDir = seriesDir.appendingPathComponent(Self.exportSafeName(chapterName), isDirectory: true)
            try? fm.removeItem(at: destDir)
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            if d.files == [Self.textFile] {
                let textURL = srcDir.appendingPathComponent(Self.textFile)
                if let data = try? Data(contentsOf: textURL),
                   let paragraphs = try? JSONDecoder().decode([String].self, from: data) {
                    let joined = paragraphs.joined(separator: "\n\n")
                    try joined.write(to: destDir.appendingPathComponent("chapter.txt"), atomically: true, encoding: .utf8)
                }
            } else {
                for file in d.files {
                    let src = srcDir.appendingPathComponent(file)
                    let dst = destDir.appendingPathComponent(file)
                    if fm.fileExists(atPath: src.path) {
                        try fm.copyItem(at: src, to: dst)
                    }
                }
            }
        }
        return seriesDir
    }

    /// Exports multiple series into `<destination>/` (or into a named subfolder like an artist's name).
    /// Returns the number of series exported.
    @discardableResult
    public func exportSeries(_ seriesIDs: [String], subfolder: String? = nil, to destination: URL) throws -> URL {
        let fm = FileManager.default
        let target: URL
        if let subfolder, !subfolder.isEmpty {
            target = destination.appendingPathComponent(Self.exportSafeName(subfolder), isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
        } else {
            target = destination
        }
        for id in seriesIDs where hasDownloads(for: id) {
            try exportSeries(id, to: target)
        }
        return target
    }

    /// Exports every downloaded series in this section into `<destination>/`.
    @discardableResult
    public func exportAll(to destination: URL) throws -> Int {
        let ids = bySeries.map(\.seriesID)
        for id in ids { try exportSeries(id, to: destination) }
        return ids.count
    }

    static func exportSafeName(_ s: String) -> String {
        let cleaned = s.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(120))
    }

    /// Stops the queue; a chapter mid-download is dropped.
    public func cancelAll() {
        for (series, chapter) in queue { states[Self.key(series.id, chapter.id)] = nil }
        queue.removeAll()
        for k in states.keys { states[k] = nil }
        pendingMeta = [:]
        pendingOrder = []
    }

    private func isFailed(_ s: String, _ c: String) -> Bool {
        if case .failed = states[Self.key(s, c)] { return true }
        return false
    }

    private func run() async {
        defer { workers -= 1 }
        while !queue.isEmpty {
            let (series, chapter) = queue.removeFirst()
            let k = Self.key(series.id, chapter.id)
            guard states[k] != nil else { continue }
            guard let app = aggregatorHolder else { states[k] = .failed("Not ready"); continue }
            states[k] = .downloading(0)
            do {
                let report = try await app.aggregator.pagesReport(for: chapter)
                let dir = folder(series.id, chapter.id)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var files: [String] = []
                var bytes: Int64 = 0
                if let text = report.pages.first?.text {
                    let data = try JSONEncoder().encode(text)
                    try data.write(to: dir.appendingPathComponent(Self.textFile), options: .atomic)
                    files = [Self.textFile]
                    bytes = Int64(data.count)
                } else {
                    let imagePages = report.pages.filter { $0.text == nil }
                    let total = max(imagePages.count, 1)
                    let loader = app.imageLoader
                    var byIndex: [Int: (name: String, bytes: Int64)] = [:]
                    var completed = 0
                    try await withThrowingTaskGroup(of: (Int, String, Int64).self) { group in
                        var iterator = imagePages.makeIterator()
                        func addNext() -> Bool {
                            guard let page = iterator.next() else { return false }
                            group.addTask {
                                let data = try await loader.data(page.imageURL, headers: page.headers)
                                let ext = page.imageURL.pathExtension.isEmpty ? "img" : page.imageURL.pathExtension
                                let name = String(format: "%03d.%@", page.index, ext)
                                try data.write(to: dir.appendingPathComponent(name), options: .atomic)
                                return (page.index, name, Int64(data.count))
                            }
                            return true
                        }
                        for _ in 0..<Self.pagesPerChapter { if !addNext() { break } }
                        while let (idx, name, count) = try await group.next() {
                            if Task.isCancelled || states[k] == nil {
                                group.cancelAll()
                                throw CancellationError()
                            }
                            byIndex[idx] = (name, count)
                            completed += 1
                            states[k] = .downloading(Double(completed) / Double(total))
                            _ = addNext()
                        }
                    }
                    let ordered = imagePages.compactMap { byIndex[$0.index] }
                    files = ordered.map(\.name)
                    bytes = ordered.reduce(0) { $0 + $1.bytes }
                }
                // Save the series cover locally once so Downloads and Library show covers offline.
                await saveCoverIfNeeded(for: series, loader: app.imageLoader)
                let record = DownloadedChapter(seriesID: series.id, seriesTitle: series.title, coverURL: series.coverURL,
                                               chapter: chapter, sourceID: report.source, files: files, bytes: bytes, savedAt: .now)
                try JSONEncoder.manga.encode(record).write(to: dir.appendingPathComponent("chapter.json"), options: .atomic)
                saved[k] = record
                states[k] = nil
                pendingMeta[k] = nil
                pendingOrder.removeAll { $0 == k }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: folder(series.id, chapter.id))
            } catch {
                states[k] = .failed("No source could load this chapter")
                try? FileManager.default.removeItem(at: folder(series.id, chapter.id))
            }
        }
    }

    private func saveCoverIfNeeded(for series: SeriesMatch, loader: ImageLoader) async {
        guard let url = series.coverURL else { return }
        let seriesDir = root.appendingPathComponent(Self.safe(series.id), isDirectory: true)
        let coverPath = seriesDir.appendingPathComponent(Self.coverFile)
        guard !FileManager.default.fileExists(atPath: coverPath.path) else { return }
        if let data = try? await loader.data(url) {
            try? FileManager.default.createDirectory(at: seriesDir, withIntermediateDirectories: true)
            try? data.write(to: coverPath, options: .atomic)
        }
    }

    private func folder(_ series: String, _ chapter: String) -> URL {
        root.appendingPathComponent(Self.safe(series), isDirectory: true).appendingPathComponent(Self.safe(chapter), isDirectory: true)
    }

    static func safe(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" })
    }

    fileprivate func load() {
        let fm = FileManager.default
        guard let seriesDirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for s in seriesDirs {
            for c in (try? fm.contentsOfDirectory(at: s, includingPropertiesForKeys: nil)) ?? [] {
                if let data = try? Data(contentsOf: c.appendingPathComponent("chapter.json")),
                   let d = try? JSONDecoder.manga.decode(DownloadedChapter.self, from: data) {
                    saved[Self.key(d.seriesID, d.chapter.id)] = d
                }
            }
        }
    }
}
