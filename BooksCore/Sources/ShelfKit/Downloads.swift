import Foundation
import Observation
import ShelfCore

public enum DownloadState: Equatable, Sendable {
    case queued
    case waiting(String)                 // e.g. "Waiting for Internet Archive"
    case downloading(Double, Int64, Int64?)   // fraction, bytes received, total
    case failed(String, alternative: String?)  // plain reason; next best edition id
    case done
}

/// A download in the Downloads list.
public struct DownloadJob: Identifiable, Sendable, Equatable {
    public var id: String { book.id }
    public var book: Book
    public var edition: Edition
    public var state: DownloadState
    public var startedAt = Date()
    /// When a fake file was caught and thrown away (shown as its own row).
    public var discarded: String?
    /// Fallbacks taken on the way, in plain words ("Standard Ebooks: the source is down, used Project Gutenberg").
    public var fallbacks: [String] = []
    /// The edition that finally worked (differs from `edition` after a fallback).
    public var usedEdition: Edition?
}

/// Downloads ebook files and audiobook tracks into the library's Files folder, checks every file's bytes
/// (EPUB = zip with mimetype, PDF = %PDF, MP3 frames) and throws away web pages pretending to be books.
@MainActor @Observable
public final class DownloadCenter {
    public private(set) var jobs: [String: DownloadJob] = [:]
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let hub: SearchHub
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let fetcher = FileFetcher()

    public init(library: LibraryStore, hub: SearchHub) { self.library = library; self.hub = hub }

    public var active: [DownloadJob] {
        jobs.values.filter { if case .done = $0.state { false } else if case .failed = $0.state { false } else { true } }.sorted { $0.startedAt < $1.startedAt }
    }
    public var failed: [DownloadJob] { jobs.values.filter { if case .failed = $0.state { true } else { false } }.sorted { $0.startedAt > $1.startedAt } }
    public var finished: [DownloadJob] { jobs.values.filter { $0.state == .done }.sorted { $0.startedAt > $1.startedAt } }
    /// Overall progress of active downloads (header ring), nil when idle.
    public var overallProgress: Double? {
        let a = active
        guard !a.isEmpty else { return nil }
        let fractions: [Double] = a.map { job -> Double in if case .downloading(let f, _, _) = job.state { return f } else { return 0 } }
        return fractions.reduce(0, +) / Double(fractions.count)
    }

    public func state(_ bookID: String) -> DownloadState? { jobs[bookID]?.state }

    public func clearFinished() { for j in finished + failed { jobs[j.id] = nil } }

    public func cancel(_ bookID: String) {
        tasks[bookID]?.cancel()
        tasks[bookID] = nil
        jobs[bookID] = nil
    }

    /// Starts downloading `edition` of `book`; adds the book to the library.
    public func start(_ book: Book, edition: Edition) {
        if case .downloading = jobs[book.id]?.state { return }
        library.add(book)
        jobs[book.id] = DownloadJob(book: book, edition: edition, state: .queued)
        tasks[book.id] = Task { [weak self] in await self?.run(book, edition) }
    }

    /// The best downloadable edition of a book (EPUB first).
    public nonisolated static func bestEdition(_ book: Book, excluding: Set<String> = []) -> Edition? {
        book.editions.filter { $0.isDownloadable && !excluding.contains($0.id) }.min { SearchHub.rank($0) < SearchHub.rank($1) }
    }

    private func set(_ id: String, _ state: DownloadState) { jobs[id]?.state = state }

    /// Editions to try for an ebook: the chosen one, then the other downloadable ones best-first (max 4 tries).
    public nonisolated static func fallbackChain(_ book: Book, first: Edition) -> [Edition] {
        let rest = book.editions.filter { $0.isDownloadable && $0.id != first.id && $0.format?.isAudio != true }
            .sorted { SearchHub.rank($0) < SearchHub.rank($1) }
        return Array(([first] + rest).prefix(4))
    }

    private func run(_ book: Book, _ edition: Edition) async {
        let id = book.id
        let audio = book.mediaType == .audiobook || edition.format?.isAudio == true
        let chain = audio ? [edition] : Self.fallbackChain(book, first: edition)
        var lastError: Error?
        var tried: Set<String> = []
        for (i, e) in chain.enumerated() {
            if i > 0, let prev = lastError {
                let why = (prev as? SourceError)?.description ?? Self.plain(prev)
                jobs[id]?.fallbacks.append("\(chain[i - 1].source.name): \(why). Trying \(e.source.name).")
                set(id, .waiting("\(chain[i - 1].source.name) failed; trying \(e.source.name)"))
            }
            tried.insert(e.id)
            do {
                if audio { try await runAudio(book, e) } else { try await runEbook(book, e) }
                jobs[id]?.usedEdition = e
                set(id, .done)
                tasks[id] = nil
                return
            } catch is CancellationError {
                jobs[id] = nil; tasks[id] = nil; return
            } catch {
                if Task.isCancelled { jobs[id] = nil; tasks[id] = nil; return }
                if case .invalidFile = error as? SourceError { jobs[id]?.discarded = (error as? SourceError)?.description }
                lastError = error
            }
        }
        let reason = (lastError as? SourceError)?.description ?? lastError.map(Self.plain) ?? "Download failed"
        let alt = Self.bestEdition(book, excluding: tried)
        set(id, .failed(chain.count > 1 ? "\(reason) (tried \(chain.count) copies)" : reason, alternative: alt?.id))
        tasks[id] = nil
    }

    static func plain(_ error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .timedOut: return "The source took too long to answer"
            case .notConnectedToInternet: return "You're offline"
            case .cannotFindHost, .cannotConnectToHost: return "The source is down"
            default: return u.localizedDescription
            }
        }
        if case SourceError.http(let code) = error { return code == 503 || code == 502 ? "The source is busy (error \(code)); try again in a minute" : "The source answered with error \(code)" }
        return error.localizedDescription
    }

    private func runEbook(_ book: Book, _ edition: Edition) async throws {
        let id = book.id
        var url: URL
        var format = edition.format ?? .epub
        switch edition.access {
        case .download(let u): url = u
        case .resolve:
            set(id, .waiting("Finding the file on \(edition.source.name)"))
            guard let resolver = hub.sources.compactMap({ $0 as? EditionResolving }).first(where: { ($0 as? BookSource)?.id == .internetArchive }) else { throw SourceError.notFound }
            let r = try await resolver.resolve(edition)
            url = r.url; format = r.format
        default: throw SourceError.invalidFile("This edition can't be downloaded")
        }
        set(id, .downloading(0, 0, edition.sizeBytes))
        let tmp = try await fetcher.fetch(url) { [weak self] got, total in
            Task { @MainActor in self?.set(id, .downloading(total.map { Double(got) / Double(max($0, 1)) } ?? 0, got, total)) }
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let size = (try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        try FileCheck.validate(FileCheck.head(of: tmp), expected: format, size: size)
        let name = LibraryStore.safe(id) + "." + format.fileExtension
        let dest = library.filesDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        library.update(id, user: false) {
            $0.file = name; $0.format = format; $0.editionID = edition.id; $0.addedAt = .now
        }
        library.update(id) { _ in }   // sync the edition choice
    }

    private func runAudio(_ book: Book, _ edition: Edition) async throws {
        let id = book.id
        set(id, .waiting("Getting the chapter list from \(edition.source.name)"))
        let tracks = try await AudioTracks.load(edition, hub: hub)
        library.update(id) { $0.tracks = tracks; $0.format = .mp3; $0.editionID = edition.id; $0.file = LibraryStore.safe(id) }
        guard let item = library.item(id) else { return }
        try FileManager.default.createDirectory(at: library.filesDirectory.appendingPathComponent(LibraryStore.safe(id)), withIntermediateDirectories: true)
        let totalBytes = tracks.compactMap(\.sizeBytes).reduce(0, +)
        var doneBytes: Int64 = 0
        for (i, t) in tracks.enumerated() {
            try Task.checkCancellation()
            let dest = library.trackURL(item, t)
            if FileManager.default.fileExists(atPath: dest.path) { doneBytes += t.sizeBytes ?? 0; continue }
            let base = doneBytes
            let tmp = try await fetcher.fetch(t.url) { [weak self] got, _ in
                let fraction = totalBytes > 0 ? Double(base + got) / Double(totalBytes) : Double(i) / Double(tracks.count)
                Task { @MainActor in self?.set(id, .downloading(min(fraction, 0.999), base + got, totalBytes > 0 ? totalBytes : nil)) }
            }
            let size = (try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            do { try FileCheck.validate(FileCheck.head(of: tmp), expected: .mp3, size: size) } catch { try? FileManager.default.removeItem(at: tmp); throw error }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            doneBytes += t.sizeBytes ?? size
        }
    }
}

/// Track lists for audiobook editions (LibriVox API, else Internet Archive metadata).
public enum AudioTracks {
    public static func load(_ edition: Edition, hub: SearchHub) async throws -> [AudioTrack] {
        if edition.source == .librivox, let lv = hub.source(.librivox) as? TrackListing {
            if let t = try? await lv.tracks(for: edition), !t.isEmpty { return t }
            // Fall back to the recording's archive.org item.
            if let ia = edition.id.split(separator: ":").last, !ia.isEmpty, let iaSource = hub.source(.internetArchive) as? TrackListing {
                var e = edition; e.access = .resolve(String(ia)); e.source = .internetArchive
                return try await iaSource.tracks(for: e)
            }
        }
        guard let ia = hub.source(.internetArchive) as? TrackListing else { throw SourceError.notFound }
        return try await ia.tracks(for: edition)
    }
}

/// URLSession download task with byte progress, bridged to async.
final class FileFetcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 45
        c.timeoutIntervalForResource = 60 * 60
        c.httpAdditionalHeaders = ["User-Agent": URLSessionHTTPClient.userAgent]
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()
    private let lock = NSLock()
    private var handlers: [Int: (progress: (Int64, Int64?) -> Void, done: CheckedContinuation<URL, Error>)] = [:]

    func fetch(_ url: URL, headers: [String: String] = [:], progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL {
        var request = URLRequest(url: url)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.withLock { handlers[task.taskIdentifier] = (progress, cont) }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private func take(_ id: Int) -> CheckedContinuation<URL, Error>? {
        lock.withLock { handlers.removeValue(forKey: id)?.done }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let h = lock.withLock { handlers[downloadTask.taskIdentifier]?.progress }
        h?(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard let cont = take(downloadTask.taskIdentifier) else { return }
        guard (200..<300).contains(status) else { cont.resume(throwing: SourceError.http(status)); return }
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.moveItem(at: location, to: keep); cont.resume(returning: keep) } catch { cont.resume(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, let cont = take(task.taskIdentifier) {
            cont.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
        }
    }
}
