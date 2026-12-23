import Foundation

/// A source that failed or timed out during an aggregated call.
public struct SourceFailure: Error, Sendable, Hashable {
    public init(sourceID: SourceID, message: String, isTimeout: Bool) {
        self.sourceID = sourceID; self.message = message; self.isTimeout = isTimeout
    }
    public let sourceID: SourceID
    public let message: String
    public let isTimeout: Bool
}

/// The same series found on one or more sources.
public struct SeriesMatch: Sendable, Hashable, Identifiable, Codable {
    /// Normalised title, shared by every source's entry.
    public let id: String
    public let title: String
    /// One entry per source, in source-priority order.
    public let sources: [MangaSummary]

    public init(id: String, title: String, sources: [MangaSummary]) {
        self.id = id; self.title = title; self.sources = sources
    }

    public var coverURL: URL? { sources.lazy.compactMap(\.coverURL).first }
    /// The kind the first source reports (manga unless a source says otherwise).
    public var kind: MediaKind { sources.lazy.compactMap(\.kind).first ?? .manga }
    public var sourceIDs: [SourceID] { sources.map(\.sourceID) }
}

public struct PagesReport: Sendable {
    public init(source: SourceID, chapter: Chapter, pages: [Page], skipped: [SourceFailure]) {
        self.source = source; self.chapter = chapter; self.pages = pages; self.skipped = skipped
    }
    public let source: SourceID
    public let chapter: Chapter
    public let pages: [Page]
    /// Sources tried before `source` that failed or had no pages, in order.
    public let skipped: [SourceFailure]
}

public struct SearchReport: Sendable {
    public init(query: String, matches: [SeriesMatch], failures: [SourceFailure]) {
        self.query = query; self.matches = matches; self.failures = failures
    }
    public let query: String
    public let matches: [SeriesMatch]
    public let failures: [SourceFailure]
}

/// One chapter number with every source that has it.
public struct MergedChapter: Sendable, Hashable, Identifiable, Codable {
    public let id: String
    public let number: Double?
    public let title: String?
    /// Source chapters for this number, in source-priority order (try in this order).
    public let options: [Chapter]

    public init(id: String, number: Double?, title: String?, options: [Chapter]) {
        self.id = id; self.number = number; self.title = title; self.options = options
    }

    public var displayTitle: String {
        let label = number.map { "Chapter \(Self.format($0))" }
        switch (label, title) {
        case let (l?, t?): return "\(l): \(t)"
        case let (l?, nil): return l
        case let (nil, t?): return t
        case (nil, nil): return "Untitled chapter"
        }
    }

    public static func format(_ number: Double) -> String {
        number.rounded() == number ? String(Int(number)) : String(number)
    }
}

public struct MergedChapterList: Sendable {
    public let series: SeriesMatch
    /// Ascending by number; chapters without a number come last.
    public let chapters: [MergedChapter]
    /// Details per source that answered, in source-priority order (description, genres, ...).
    public let details: [MangaDetails]
    public let failures: [SourceFailure]
    /// True when no live source answered and the list was built from downloaded chapters on this device.
    public let isOfflineFallback: Bool

    public init(series: SeriesMatch, chapters: [MergedChapter], details: [MangaDetails], failures: [SourceFailure],
                isOfflineFallback: Bool = false) {
        self.series = series
        self.chapters = chapters
        self.details = details
        self.failures = failures
        self.isOfflineFallback = isOfflineFallback
    }

    public var latest: MergedChapter? { chapters.last { $0.number != nil } ?? chapters.last }

    /// Whole-numbered chapters only (extras like 12.5 and unnumbered side stories don't count).
    public var mainChapterCount: Int {
        Set(chapters.compactMap { $0.number }.filter { $0 >= 1 && $0.rounded() == $0 }).count
    }

    /// Readable chapters each source has (0 means the source knows the series but has nothing to read).
    public func chapterCount(for source: SourceID) -> Int {
        details.first { $0.summary.sourceID == source }?.chapters.count ?? 0
    }
}

public actor Aggregator {
    public nonisolated let sources: [any MangaSource]
    public let perSourceTimeout: Duration

    public init(sources: [any MangaSource], perSourceTimeout: Duration = .seconds(12)) {
        self.sources = sources
        self.perSourceTimeout = perSourceTimeout
    }

    nonisolated func priority(of id: SourceID) -> Int {
        sources.firstIndex { $0.id == id } ?? Int.max
    }

    public nonisolated func source(_ id: SourceID) -> (any MangaSource)? {
        sources.first { $0.id == id }
    }

    // MARK: Search

    public func search(_ query: String, disabledSources: Set<SourceID> = []) async -> [SeriesMatch] {
        await searchReport(query, disabledSources: disabledSources).matches
    }

    public func searchReport(_ query: String, disabledSources: Set<SourceID> = []) async -> SearchReport {
        let timeout = perSourceTimeout
        let activeSources = sources.enumerated().filter { !disabledSources.contains($0.element.id) }
        let results = await withTaskGroup(of: (Int, Result<[MangaSummary], SourceFailure>).self) { group in
            for (index, source) in activeSources {
                group.addTask {
                    (index, await Self.run(source.id, timeout: timeout * source.timeoutMultiplier) { try await source.search(query) })
                }
            }
            var out: [(Int, Result<[MangaSummary], SourceFailure>)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }

        var failures: [SourceFailure] = []
        // key -> (entries per source, best rank, first source priority)
        var groups: [String: (title: String, entries: [MangaSummary], bestRank: Int, priority: Int)] = [:]
        for (priority, result) in results {
            switch result {
            case .failure(let f): failures.append(f)
            case .success(let hits):
                for (rank, hit) in hits.enumerated() {
                    let key = Self.seriesKey(hit.title, kind: hit.mediaKind)
                    guard !key.isEmpty else { continue }
                    if var g = groups[key] {
                        guard !g.entries.contains(where: { $0.sourceID == hit.sourceID }) else { continue }
                        g.entries.append(hit)
                        g.bestRank = min(g.bestRank, rank)
                        groups[key] = g
                    } else {
                        groups[key] = (hit.mediaKind.isText ? Self.novelTitle(hit.title) : hit.title, [hit], rank, priority)
                    }
                }
            }
        }
        let q = Self.normalize(query)
        let matches = groups.map { key, g in
            (match: SeriesMatch(id: key, title: g.title, sources: g.entries), exact: Self.normalize(g.title) == q, rank: g.bestRank, priority: g.priority)
        }
        .sorted { a, b in
            if a.exact != b.exact { return a.exact }
            if a.rank != b.rank { return a.rank < b.rank }
            if a.match.sources.count != b.match.sources.count { return a.match.sources.count > b.match.sources.count }
            if a.priority != b.priority { return a.priority < b.priority }
            return a.match.id < b.match.id
        }
        .map(\.match)
        return SearchReport(query: query, matches: matches, failures: failures)
    }

    // MARK: Chapters

    public func chapters(for series: SeriesMatch, reusing preview: MergedChapterList? = nil) async -> MergedChapterList {
        let timeout = perSourceTimeout
        // Reuse only an exact source match. Different editions may share a normalized title.
        let reusable = preview?.series.id == series.id ? preview?.details.filter { detail in
            series.sources.contains { $0.sourceID == detail.summary.sourceID &&
                $0.id == detail.summary.id && $0.url == detail.summary.url }
        } ?? [] : []
        let jobs: [(Int, any MangaSource, MangaSummary)] = series.sources.compactMap { summary in
            guard !reusable.contains(where: { $0.summary.sourceID == summary.sourceID }) else { return nil }
            return source(summary.sourceID).map { (priority(of: summary.sourceID), $0, summary) }
        }
        let results = await withTaskGroup(of: (Int, Result<MangaDetails, SourceFailure>).self) { group in
            for (priority, source, summary) in jobs {
                group.addTask {
                    (priority, await Self.run(source.id, timeout: timeout * source.timeoutMultiplier) { try await source.details(summary) })
                }
            }
            var out: [(Int, Result<MangaDetails, SourceFailure>)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }

        var details: [MangaDetails] = []
        var failures: [SourceFailure] = []
        for (_, result) in results {
            switch result {
            case .success(var d):
                // English only, whatever the source claims to carry.
                d.chapters = d.chapters.filter { $0.language.lowercased().hasPrefix("en") }
                details.append(d)
            case .failure(let f): failures.append(f)
            }
        }
        if !reusable.isEmpty {
            details.append(contentsOf: reusable)
            details.sort { priority(of: $0.summary.sourceID) < priority(of: $1.summary.sourceID) }
        }
        return MergedChapterList(series: series, chapters: Self.merge(details), details: details, failures: failures)
    }

    /// Merges per-source chapter lists (given in priority order) by chapter number.
    static func merge(_ details: [MangaDetails]) -> [MergedChapter] {
        var byNumber: [Double: [Chapter]] = [:]
        var unnumbered: [Chapter] = []
        for d in details {
            for chapter in d.chapters {
                if let n = chapter.number { byNumber[n, default: []].append(chapter) } else { unnumbered.append(chapter) }
            }
        }
        let numbered = byNumber.keys.sorted().map { n in
            let options = byNumber[n]!
            return MergedChapter(id: "n:\(MergedChapter.format(n))", number: n,
                                 title: options.lazy.compactMap(\.title).first, options: options)
        }
        let rest = unnumbered.map { c in
            MergedChapter(id: "u:\(c.sourceID.rawValue):\(c.id)", number: nil, title: c.title ?? c.volume.map { "Volume \($0)" }, options: [c])
        }
        return numbered + rest
    }

    // MARK: Pages

    /// Tries each option in order; skips ones that throw or return no pages.
    public func pages(for chapter: MergedChapter) async throws -> (source: SourceID, pages: [Page]) {
        let report = try await pagesReport(for: chapter)
        return (report.source, report.pages)
    }

    /// Like `pages(for:)`, plus the sources that were tried first and failed (for a "switched source" notice).
    /// `prefer` moves that source to the front when the reader picks one by hand.
    public func pagesReport(for chapter: MergedChapter, prefer: SourceID? = nil,
                            excluding: Set<SourceID> = []) async throws -> PagesReport {
        var options = chapter.options.filter { !excluding.contains($0.sourceID) }
        if let prefer, let i = options.firstIndex(where: { $0.sourceID == prefer }) {
            options.insert(options.remove(at: i), at: 0)
        }
        var skipped: [SourceFailure] = []
        var seen = Set<SourceID>()
        for option in options {
            guard let source = source(option.sourceID) else { continue }
            let result = await Self.run(source.id, timeout: perSourceTimeout * 2) { try await source.pages(option) }
            switch result {
            case .success(let pages) where !pages.isEmpty:
                return PagesReport(source: option.sourceID, chapter: option, pages: pages, skipped: skipped)
            case .success:
                if seen.insert(option.sourceID).inserted {
                    skipped.append(SourceFailure(sourceID: option.sourceID, message: "no pages", isTimeout: false))
                }
            case .failure(let failure):
                if seen.insert(option.sourceID).inserted { skipped.append(failure) }
            }
        }
        throw SourceError.unavailable
    }

    /// Display name for a source id ("MangaPill").
    public func name(of id: SourceID) -> String { source(id)?.name ?? id.rawValue }

    // MARK: Helpers

    /// Runs `operation`, giving up after `timeout`. The losing task is cancelled.
    static func run<T: Sendable>(_ id: SourceID, timeout: Duration,
                                 _ operation: @escaping @Sendable () async throws -> T) async -> Result<T, SourceFailure> {
        do {
            let outcome = try await withThrowingTaskGroup(of: TimedOutcome<T>.self) { group in
                group.addTask { .value(try await operation()) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    return .timedOut
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            switch outcome {
            case .value(let v): return .success(v)
            case .timedOut: return .failure(SourceFailure(sourceID: id, message: "timed out after \(timeout)", isTimeout: true))
            }
        } catch {
            return .failure(SourceFailure(sourceID: id, message: String(describing: error), isTimeout: false))
        }
    }

    private enum TimedOutcome<T: Sendable>: Sendable { case value(T), timedOut }

    /// Grouping key (and `SeriesMatch.id`) for a title. Text series (light novels) get their own key,
    /// so "Classroom of the Elite" the novel never merges with the manga of the same name.
    public static func seriesKey(_ title: String, kind: MediaKind) -> String {
        guard kind.isText else { return normalize(title) }
        let base = normalize(novelTitle(title))
        return base.isEmpty ? "" : base + " ~novel"
    }

    /// Drops the "(LN)" / "(Light Novel)" tags novel sites add to tell their copy from the manga.
    public static func novelTitle(_ title: String) -> String {
        let cleaned = title.replacingOccurrences(of: #"\s*[\(\[](?:LN|Light Novel|Novel)[\)\]]\s*$"#, with: "",
                                                 options: [.regularExpression, .caseInsensitive])
        return cleaned.isEmpty ? title : cleaned
    }

    /// Lowercased, diacritics and punctuation removed, whitespace collapsed, leading "the" dropped.
    public static func normalize(_ title: String) -> String {
        let folded = title.replacingOccurrences(of: "×", with: " x ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        let spaced = String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        var words = spaced.split(separator: " ")
        if words.count > 1, words.first == "the" { words.removeFirst() }
        return words.joined(separator: " ")
    }
}
