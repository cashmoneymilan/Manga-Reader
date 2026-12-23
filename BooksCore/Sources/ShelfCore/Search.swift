import Foundation

/// How one source did on a search ("Searched" chips in the design).
public struct SourceReport: Sendable, Hashable, Identifiable {
    public enum Status: Sendable, Hashable { case answered(Int), failed(String), timedOut }
    public var source: SourceID
    public var status: Status
    public var id: SourceID { source }

    public var answered: Bool { if case .answered = status { true } else { false } }
}

public struct SearchResult: Sendable {
    public var books: [Book]
    public var reports: [SourceReport]
    public var failedSources: [SourceID] { reports.filter { !$0.answered }.map(\.source) }
}

/// Searches every source at once, gives each one `timeout` seconds, merges the same work found in several
/// sources into one result with several editions, English first.
public struct SearchHub: Sendable {
    public let sources: [BookSource]
    public let timeout: Duration

    public init(sources: [BookSource], timeout: Duration = .seconds(15)) {
        self.sources = sources; self.timeout = timeout
    }

    public static func standard(http: HTTPClient = URLSessionHTTPClient()) -> SearchHub {
        SearchHub(sources: [StandardEbooks(http: http), Gutenberg(http: http),
                            LibriVox(http: http), InternetArchive(http: http)])
    }

    public func source(_ id: SourceID) -> BookSource? { sources.first { $0.id == id } }

    public func search(_ query: String, kind: SearchKind = .all, scope: SearchScope = .any, only: Set<SourceID>? = nil,
                       englishOnly: Bool = true) async -> SearchResult {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return SearchResult(books: [], reports: []) }
        let chosen = sources.filter { s in
            (only == nil || only!.contains(s.id)) &&
            (kind == .all || (kind == .ebooks && s.kinds.contains(.ebook)) || (kind == .audiobooks && s.kinds.contains(.audiobook)))
        }
        var perSource: [(SourceID, [Book])] = []
        var reports: [SourceReport] = []
        let byAuthor = scope == .author
        await withTaskGroup(of: (SourceID, Result<[Book], Error>?).self) { group in
            for s in chosen {
                group.addTask {
                    await withTaskGroup(of: Result<[Book], Error>?.self) { inner in
                        inner.addTask {
                            do { return .success(byAuthor ? try await s.search(author: q) : try await s.search(q)) } catch { return .failure(error) }
                        }
                        inner.addTask { try? await Task.sleep(for: timeout); return nil }
                        let first = await inner.next() ?? nil
                        inner.cancelAll()
                        return (s.id, first)
                    }
                }
            }
            for await (id, result) in group {
                switch result {
                case .success(let books)?: perSource.append((id, books)); reports.append(SourceReport(source: id, status: .answered(books.count)))
                case .failure(let e)?: reports.append(SourceReport(source: id, status: .failed(Self.describe(e))))
                case nil: reports.append(SourceReport(source: id, status: .timedOut))
                }
            }
        }
        let order = chosen.map(\.id)
        perSource.sort { order.firstIndex(of: $0.0)! < order.firstIndex(of: $1.0)! }
        reports.sort { order.firstIndex(of: $0.source)! < order.firstIndex(of: $1.source)! }
        var books = Self.merge(perSource.map(\.1), query: q, englishOnly: englishOnly)
        if byAuthor {
            // Keep only books whose author really matches (sources do fuzzy matching).
            let words = q.split(separator: " ").map { BookText.fold(String($0)) }.filter { $0.count > 1 }
            books = books.filter { b in words.allSatisfy { w in b.authors.contains { BookText.fold($0).contains(w) } } }
        }
        return SearchResult(books: books, reports: reports)
    }

    static func describe(_ e: Error) -> String {
        if let s = e as? SourceError { return s.description }
        if let u = e as? URLError { return u.code == .timedOut ? "timed out" : u.localizedDescription }
        return e.localizedDescription
    }

    /// Groups by work (title + author's last name) per media type, keeps the richest metadata, unions editions.
    public static func merge(_ lists: [[Book]], query: String, englishOnly: Bool) -> [Book] {
        var byKey: [String: Book] = [:]
        var order: [String] = []
        for list in lists {
            for var b in list {
                if englishOnly { b.editions = b.editions.filter { $0.language.map(BookText.isEnglish) ?? true } }
                if englishOnly, !b.isEnglish, b.editions.isEmpty { continue }
                if b.editions.isEmpty { continue }
                let key = b.mediaType.rawValue + "|" + b.matchKey
                if var existing = byKey[key] {
                    for e in b.editions where !existing.editions.contains(where: { $0.id == e.id || Self.sameRecording($0, e) }) {
                        existing.editions.append(e)
                    }
                    if existing.coverURL == nil || existing.id.hasPrefix("gutenberg") && b.id.hasPrefix("se:") { existing.coverURL = b.coverURL ?? existing.coverURL }
                    existing.summary = existing.summary ?? b.summary
                    existing.year = [existing.year, b.year].compactMap { $0 }.min()
                    existing.narrator = existing.narrator ?? b.narrator
                    existing.duration = existing.duration ?? b.duration
                    existing.pages = existing.pages ?? b.pages
                    existing.rating = existing.rating ?? b.rating
                    existing.ratingCount = existing.ratingCount ?? b.ratingCount
                    if existing.subjects.isEmpty { existing.subjects = b.subjects }
                    byKey[key] = existing
                } else {
                    byKey[key] = b
                    order.append(key)
                }
            }
        }
        let ranked = order.compactMap { byKey[$0] }
        return Self.rank(ranked, query: query).map { b -> Book in
            var b = b
            b.editions.sort { rank($0) < rank($1) }
            return b
        }
    }

    /// Relevance: exact title first, then title starting with the query, then author matches, then word overlap.
    /// Free copies, more editions and popularity break ties; summaries and non-English sink.
    public static func rank(_ books: [Book], query: String) -> [Book] {
        let fq = BookText.fold(query)
        let nq = BookText.normalizedTitle(query)
        let words = query.lowercased().split(separator: " ").map { BookText.fold(String($0)) }.filter { $0.count > 1 }
        func score(_ b: Book) -> Int {
            let t = BookText.fold(b.title), nt = BookText.normalizedTitle(b.title)
            let authors = b.authors.map(BookText.fold)
            let a = authors.joined(separator: " ")
            var s = 0
            if t == fq || nt == nq { s += 120 }
            else if t.hasPrefix(fq) || nt.hasPrefix(nq) { s += 70 }
            else if t.contains(fq) { s += 45 }
            // "Title Author" queries: the title part matches and the rest names the author.
            let titleWords = words.filter { t.contains($0) }, authorWords = words.filter { a.contains($0) }
            if !titleWords.isEmpty, !authorWords.isEmpty, Set(titleWords + authorWords).count == words.count { s += 60 }
            if authors.contains(fq) || (!words.isEmpty && words.allSatisfy { a.contains($0) }) { s += 55 }
            s += words.filter { t.contains($0) || a.contains($0) }.count * 8
            if !words.isEmpty, words.filter({ t.contains($0) || a.contains($0) }).isEmpty { s -= 40 }
            s += b.hasFreeCopy ? 15 : 0
            s += min(b.editions.count, 4) * 3
            if let n = b.ratingCount { s += min(12, Int(log2(Double(max(n, 1))))) }
            if b.isSummary { s -= 90 }
            if !b.isEnglish { s -= 30 }
            return s
        }
        return books.enumerated().sorted { a, b in
            let sa = score(a.element), sb = score(b.element)
            return sa != sb ? sa > sb : a.offset < b.offset
        }.map(\.element)
    }

    /// A LibriVox recording and its own Internet Archive upload are the same files.
    static func sameRecording(_ a: Edition, _ b: Edition) -> Bool {
        func ia(_ e: Edition) -> String? {
            if e.source == .librivox { return e.id.split(separator: ":").last.map(String.init) }
            if case .resolve(let id) = e.access, e.source == .internetArchive { return id }
            return nil
        }
        guard let x = ia(a), let y = ia(b), !x.isEmpty else { return false }
        return x == y
    }

    /// Editions order: EPUB downloads first, then PDF, then audio, then loans, then catalogue-only.
    public static func rank(_ e: Edition) -> Int {
        switch e.access {
        case .download, .resolve:
            switch e.format { case .epub?: return 0; case .pdf?: return 2; case nil: return 3; default: return e.format!.isAudio ? 4 : 1 }
        case .borrow: return 6
        case .unavailable: return 8
        }
    }
}
