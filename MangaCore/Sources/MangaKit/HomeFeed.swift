import Foundation
import Observation
import MangaCore

/// A row or full page of discovery content on Home. Codable so it can sit in a navigation path.
public enum FeedPage: Hashable, Codable, Sendable {
    case shelf(DiscoveryShelf)
    case genre(String)
    /// "Because you read X": the library series id of X.
    case because(String)
    case forYou
    case comics
    case latest
    case popular

    public var title: String {
        switch self {
        case .shelf(let s): s.title
        case .genre(let g): DiscoveryGenre.named(g).map { $0.displayName } ?? g
        case .because: "Because You Read"
        case .forYou: "For You"
        case .comics: "Popular Comics"
        case .latest: "Latest Releases"
        case .popular: "Popular This Week"
        }
    }
}

public extension DiscoveryShelf {
    var title: String {
        switch self {
        case .trending: "Trending Now"
        case .popular: "Popular Right Now"
        case .topRated: "All-Time Greats"
        case .webtoons: "Webtoons"
        case .novels: "Light Novels"
        case .completed: "Completed, Ready to Binge"
        case .newSeries: "New Series"
        case .sports: "Sports Manga"
        case .delinquents: "Delinquents and Yankii"
        }
    }

    /// Grey note next to the heading: where the list comes from.
    var note: String {
        switch self {
        case .trending: "this week on AniList"
        case .popular: "ongoing, most read on AniList"
        case .topRated: "highest rated on AniList"
        case .webtoons: "Korean webtoons trending on AniList"
        case .novels: "trending on AniList"
        case .completed: "finished series, most read on AniList"
        case .newSeries: "started in the last 18 months"
        case .sports: "most read on AniList"
        case .delinquents: "most read on AniList"
        }
    }
}

public extension DiscoveryGenre {
    /// "Delinquents" reads better on a tile as "Delinquents / Yankii".
    var displayName: String { name == "Delinquents" ? "Delinquents and Yankii" : name }
}

/// One cover on a Home row: either a series already on the reading sources, or an AniList title
/// that still has to be found on them when opened.
public struct FeedItem: Identifiable, Hashable, Sendable {
    public enum Target: Hashable, Sendable { case series(SeriesMatch), discovery(DiscoveryTitle) }
    public let target: Target
    public var meta: String

    public init(_ s: SeriesMatch, meta: String = "") { target = .series(s); self.meta = meta }
    public init(_ d: DiscoveryTitle, meta: String) { target = .discovery(d); self.meta = meta }

    public var id: String {
        switch target { case .series(let s): s.id; case .discovery(let d): d.id }
    }
    public var title: String {
        switch target { case .series(let s): s.title; case .discovery(let d): d.title }
    }
    public var coverURL: URL? {
        switch target { case .series(let s): s.coverURL; case .discovery(let d): d.coverURL }
    }
    public var kind: MediaKind {
        switch target { case .series(let s): s.kind; case .discovery(let d): d.kind }
    }
    public var discovery: DiscoveryTitle? { if case .discovery(let d) = target { d } else { nil } }
    public var series: SeriesMatch? { if case .series(let s) = target { s } else { nil } }
    /// Series ids this item would have in the library.
    public var seriesKeys: Set<String> {
        switch target { case .series(let s): [s.id]; case .discovery(let d): d.seriesKeys }
    }
}

public enum FeedLoad: Sendable, Equatable { case idle, loading, loaded, failed }

/// AniList recommendations for one series in the library.
public struct FeedRecommendation: Codable, Hashable, Sendable, Identifiable {
    public let seedID: String
    public let seedTitle: String
    public let titles: [DiscoveryTitle]
    public var id: String { seedID }
}

/// Home's discovery rows: AniList lists, recommendations from the library, genre pages, popular comics.
/// Everything is cached on disk for a day, so Home is full straight away and AniList's rate limit holds.
@MainActor @Observable
public final class HomeFeed {
    public static let shared = HomeFeed()

    public private(set) var shelves: [DiscoveryShelf: [DiscoveryTitle]] = [:]
    public private(set) var shelvesLoad: FeedLoad = .idle
    public private(set) var recommendations: [FeedRecommendation] = []
    public private(set) var recommendationsLoad: FeedLoad = .idle
    public private(set) var genreCovers: [String: [URL]] = [:]
    public private(set) var comics: [SeriesMatch] = []
    public private(set) var comicsLoad: FeedLoad = .idle
    /// Full pages (See All, genre pages), 50 titles each.
    public private(set) var pages: [FeedPage: [DiscoveryTitle]] = [:]
    public private(set) var pageLoad: [FeedPage: FeedLoad] = [:]
    /// The item being looked up on the reading sources (shows a spinner on its cover).
    public private(set) var resolving: String?

    @ObservationIgnored private let anilist = AniListClient()
    @ObservationIgnored private let oce = OceComicSource()
    @ObservationIgnored private var resolved: [String: SeriesMatch] = [:]
    @ObservationIgnored private var loading = false
    private static let day: TimeInterval = 24 * 3600

    public init() {
        if let c: Cached<[DiscoveryShelf: [DiscoveryTitle]]> = Self.read("shelves-v2") { shelves = c.value; shelvesLoad = .loaded }
        if let c: Cached<[FeedRecommendation]> = Self.read("recommendations") { recommendations = c.value; recommendationsLoad = .loaded }
        if let c: Cached<[String: [URL]]> = Self.read("genre-covers") { genreCovers = c.value }
        if let c: Cached<[SeriesMatch]> = Self.read("comics") { comics = c.value; comicsLoad = .loaded }
    }

    // MARK: Loading

    /// Loads whatever is missing or older than a day (everything when `force`). AniList calls go one at a time.
    public func load(_ app: AppModel, force: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        async let comicsDone: Void = loadComics(force: force)
        await loadShelves(force: force, loader: app.imageLoader)
        await loadRecommendations(app.library, force: force)
        await loadGenreCovers(force: force)
        await comicsDone
    }

    private func loadShelves(force: Bool, loader: ImageLoader) async {
        if !force, let c: Cached<[DiscoveryShelf: [DiscoveryTitle]]> = Self.read("shelves-v2"), c.isFresh(Self.day), !c.value.isEmpty { return }
        if shelves.isEmpty { shelvesLoad = .loading }
        do {
            var requested = DiscoveryShelf.allCases
            #if os(macOS)
            // On a cold Mac home, reveal the banner before fetching the other eight shelves.
            if shelves.isEmpty, let first = try? await anilist.shelves([.trending]),
               let featured = first[.trending], !featured.isEmpty {
                try Task.checkCancellation()
                let artwork = featured.prefix(2).flatMap { [$0.coverURL, $0.bannerURL] }
                Task(priority: .userInitiated) { await loader.primeArtwork(artwork) }
                shelves[.trending] = featured
                requested.removeAll { $0 == .trending }
            }
            #endif
            try Task.checkCancellation()
            var fresh = try await anilist.shelves(requested)
            if !requested.contains(.trending) { fresh[.trending] = shelves[.trending] }
            shelves = fresh
            shelvesLoad = .loaded
            Self.write("shelves-v2", fresh)
        } catch {
            if shelvesLoad == .loading { shelvesLoad = Task.isCancelled ? .idle : .failed }
        }
    }

    private func loadGenreCovers(force: Bool) async {
        if !force, let c: Cached<[String: [URL]]> = Self.read("genre-covers"), c.isFresh(7 * Self.day), !c.value.isEmpty { return }
        if let covers = try? await anilist.genreCovers(DiscoveryGenre.all), !covers.isEmpty {
            genreCovers = covers
            Self.write("genre-covers", covers)
        }
    }

    private func loadComics(force: Bool) async {
        if !force, let c: Cached<[SeriesMatch]> = Self.read("comics"), c.isFresh(Self.day), !c.value.isEmpty { return }
        if comics.isEmpty { comicsLoad = .loading }
        do {
            let list = try await oce.popular().map { SeriesMatch(id: Aggregator.normalize($0.title), title: $0.title, sources: [$0]) }
            comics = list
            comicsLoad = .loaded
            Self.write("comics", comics)
        } catch {
            if comics.isEmpty { comicsLoad = .failed }
        }
    }

    /// The library series recommendations are based on: what was read most recently, then recent follows.
    /// Western comics are left out (AniList only covers manga, webtoons and novels).
    public func seeds(_ library: LibraryStore, limit: Int = 6) -> [LibraryEntry] {
        let reading = library.continueReading
        let followed = library.followed.sorted { ($0.progress?.updatedAt ?? $0.addedAt) > ($1.progress?.updatedAt ?? $1.addedAt) }
        var seen = Set<String>()
        return (reading + followed).filter { e in
            e.series.kind != .comic && e.series.kind != .doujinshi && seen.insert(e.id).inserted
        }.prefix(limit).map { $0 }
    }

    private func loadRecommendations(_ library: LibraryStore, force: Bool) async {
        let seeds = seeds(library)
        guard !seeds.isEmpty else { recommendations = []; recommendationsLoad = .loaded; return }
        let key = seeds.map(\.id).joined(separator: "|")
        if !force, let c: Cached<[FeedRecommendation]> = Self.read("recommendations"), c.key == key, c.isFresh(Self.day) {
            recommendations = c.value; recommendationsLoad = .loaded; return
        }
        if recommendations.isEmpty { recommendationsLoad = .loading }
        do {
            let titles = seeds.map { Aggregator.novelTitle($0.series.title) }
            let found = try await anilist.recommendations(for: titles)
            let recs = zip(seeds, titles).compactMap { e, t in
                found[t].map { FeedRecommendation(seedID: e.id, seedTitle: e.series.title, titles: $0) }
            }
            recommendations = recs
            recommendationsLoad = .loaded
            Self.write("recommendations", recs, key: key)
        } catch {
            if recommendations.isEmpty { recommendationsLoad = .failed }
        }
    }

    /// Fetches a full page (See All for an AniList shelf, a genre page). Other pages use what Home already has.
    public func loadPage(_ page: FeedPage) async {
        let state = pageLoad[page] ?? .idle
        guard state != .loading, state != .loaded else { return }
        let cacheKey = "page-" + Self.cacheName(page)
        if let c: Cached<[DiscoveryTitle]> = Self.read(cacheKey), c.isFresh(Self.day), !c.value.isEmpty {
            pages[page] = c.value; pageLoad[page] = .loaded; return
        }
        pageLoad[page] = .loading
        do {
            let titles: [DiscoveryTitle]
            switch page {
            case .shelf(let s): titles = try await anilist.shelves([s], perPage: 50)[s] ?? []
            case .genre(let g):
                guard let genre = DiscoveryGenre.named(g) else { pageLoad[page] = .failed; return }
                titles = try await anilist.genre(genre)
            default: pageLoad[page] = .loaded; return
            }
            pages[page] = titles
            pageLoad[page] = titles.isEmpty ? .failed : .loaded
            if !titles.isEmpty { Self.write(cacheKey, titles) }
        } catch {
            pageLoad[page] = .failed
        }
    }

    public func retryPage(_ page: FeedPage) async {
        pageLoad[page] = .idle
        await loadPage(page)
    }

    // MARK: Rows for the views

    /// One shelf as cover items (hiding titles whose genres match Main's blocked tags).
    public func items(_ shelf: DiscoveryShelf, limit: Int = 20, filter: ContentFilter? = nil) -> [FeedItem] {
        (shelves[shelf] ?? [])
            .filter { filter?.hasBlockedTag(in: $0.genres) != true }
            .prefix(limit).map { FeedItem($0, meta: Self.meta($0, for: shelf)) }
    }

    /// Merged "For You": titles recommended for several of your series first, then by score; nothing you already have.
    public func forYou(_ library: LibraryStore, limit: Int = 30, filter: ContentFilter? = nil) -> [FeedItem] {
        var tally: [String: (title: DiscoveryTitle, count: Int, because: String)] = [:]
        var order: [String] = []
        for rec in recommendations {
            for t in Self.unique(rec.titles)
            where !inLibrary(t.seriesKeys, library) && !Self.isSame(t, as: rec) && filter?.hasBlockedTag(in: t.genres) != true {
                if var e = tally[t.id] { e.count += 1; tally[t.id] = e }
                else { tally[t.id] = (t, 1, rec.seedTitle); order.append(t.id) }
            }
        }
        let ranked = order.compactMap { tally[$0] }.enumerated().sorted { a, b in
            if a.element.count != b.element.count { return a.element.count > b.element.count }
            return a.offset < b.offset
        }.map(\.element)
        return ranked.prefix(limit).map { FeedItem($0.title, meta: "Like \($0.because)") }
    }

    /// "Because you read X" rows, one per seed, without titles already in the library,
    /// the seed's own manga/novel version, or the same title twice.
    public func becauseRows(_ library: LibraryStore) -> [(rec: FeedRecommendation, items: [FeedItem])] {
        recommendations.compactMap { rec in
            let items = Self.unique(rec.titles.filter { !inLibrary($0.seriesKeys, library) && !Self.isSame($0, as: rec) })
                .map { FeedItem($0, meta: Self.genreLine($0)) }
            return items.count >= 3 ? (rec, items) : nil
        }
    }

    /// The recommendation is the seed itself in another format (Mushoku Tensei the novel for the manga).
    static func isSame(_ t: DiscoveryTitle, as rec: FeedRecommendation) -> Bool {
        let seed = compact(Aggregator.normalize(Aggregator.novelTitle(rec.seedTitle)))
        return t.searchTitles.contains { compact(Aggregator.normalize($0)) == seed || compact(Aggregator.normalize($0)).hasPrefix(seed) && seed.count >= 6 }
    }

    /// Drops repeats of the same title (AniList lists a novel and its short-story volumes separately).
    static func unique(_ titles: [DiscoveryTitle]) -> [DiscoveryTitle] {
        var seen = Set<String>()
        return titles.filter { t in
            let key = compact(Aggregator.normalize(t.title).split(separator: " ").prefix(3).joined(separator: " ")) + "|\(t.kind.rawValue)"
            return seen.insert(key).inserted
        }
    }

    public func comicItems(limit: Int = 30) -> [FeedItem] {
        comics.prefix(limit).map { FeedItem($0, meta: "On OceComic") }
    }

    /// Items for a full page.
    public func pageItems(_ page: FeedPage, app: AppModel) -> [FeedItem] {
        switch page {
        case .shelf(let s):
            let full = pages[page] ?? shelves[s] ?? []
            return full.map { FeedItem($0, meta: Self.meta($0, for: s)) }
        case .genre:
            return (pages[page] ?? []).map { FeedItem($0, meta: Self.genreLine($0)) }
        case .because(let id):
            return becauseRows(app.library).first { $0.rec.seedID == id }?.items ?? []
        case .forYou: return forYou(app.library, limit: 100)
        case .comics: return comicItems(limit: 100)
        case .latest:
            return app.latest.map { r in
                FeedItem(SeriesMatch(id: Aggregator.normalize(r.manga.title), title: r.manga.title, sources: [r.manga]),
                         meta: r.chapterNumber.map { "Ch. \(MergedChapter.format($0))" } ?? "New chapter")
            }
        case .popular:
            return app.trending.enumerated().map { i, s in FeedItem(s, meta: "No. \(i + 1) this week") }
        }
    }

    public func pageNote(_ page: FeedPage, app: AppModel) -> String {
        switch page {
        case .shelf(let s): s.note.prefix(1).uppercased() + s.note.dropFirst()
        case .genre: "Most read on AniList"
        case .because(let id): "AniList readers who liked \(recommendations.first { $0.seedID == id }?.seedTitle ?? "it") also liked these"
        case .forYou: "From AniList recommendations for what you read"
        case .comics: "Most read on OceComic"
        case .latest: "New English chapters across MangaPill"
        case .popular: "MangaPill's trending list"
        }
    }

    public func pageState(_ page: FeedPage) -> FeedLoad {
        switch page {
        case .shelf, .genre: pageLoad[page] ?? .idle
        case .because, .forYou: recommendationsLoad
        case .comics: comicsLoad
        case .latest, .popular: .loaded
        }
    }

    /// Followed or started. Spaces don't count ("Aoashi" on AniList is "Ao Ashi" on the sources).
    public func inLibrary(_ keys: Set<String>, _ library: LibraryStore) -> Bool {
        if keys.contains(where: { k in library.entry(k).map { $0.followed || $0.progress != nil } ?? false }) { return true }
        let owned = compactLibraryKeys(library)
        return keys.contains { owned.contains(Self.compact($0)) }
    }

    @ObservationIgnored private var compactCache: (signature: Int, keys: Set<String>) = (-1, [])

    private func compactLibraryKeys(_ library: LibraryStore) -> Set<String> {
        let entries = library.entries.values.filter { $0.followed || $0.progress != nil }
        let signature = entries.count &* 31 &+ library.entries.count
        if compactCache.signature == signature { return compactCache.keys }
        let keys = Set(entries.map { Self.compact($0.id) })
        compactCache = (signature, keys)
        return keys
    }

    static func compact(_ key: String) -> String { key.filter { !$0.isWhitespace && $0 != "-" } }

    public func inLibrary(_ item: FeedItem, _ library: LibraryStore) -> Bool { inLibrary(item.seriesKeys, library) }

    // MARK: Opening

    /// The series to open for an item. AniList titles are looked up on every source (library first);
    /// nil when no source has it, so the caller can fall back to a search.
    public func resolve(_ item: FeedItem, app: AppModel) async -> SeriesMatch? {
        switch item.target {
        case .series(let s): return app.library.entry(s.id)?.series ?? s
        case .discovery(let d): return await resolve(d, app: app)
        }
    }

    public func resolve(_ d: DiscoveryTitle, app: AppModel) async -> SeriesMatch? {
        if let r = resolved[d.id] { return r }
        for key in d.seriesKeys { if let e = app.library.entry(key) { resolved[d.id] = e.series; return e.series } }
        resolving = d.id
        defer { if resolving == d.id { resolving = nil } }
        let keys = d.seriesKeys
        let compactKeys = Set(keys.map(Self.compact))
        var loose: SeriesMatch?
        for query in d.searchTitles {
            let enabled = app.aggregator.sources.filter { app.contentFilter.isSourceEnabled($0.id) }
            let found = await Self.firstExact(query, sources: enabled, keys: keys, compactKeys: compactKeys, text: d.kind.isText)
            if let exact = found.exact { resolved[d.id] = exact; return exact }
            if loose == nil { loose = found.loose }
        }
        if let loose { resolved[d.id] = loose }
        return loose
    }

    /// Searches every source at once and answers with the first exact title match, without waiting for slow
    /// (Cloudflare) sources. The series page widens a one-source match to every source afterwards.
    private static func firstExact(_ query: String, sources: [any MangaSource], keys: Set<String>, compactKeys: Set<String>,
                                   text: Bool) async -> (exact: SeriesMatch?, loose: SeriesMatch?) {
        await withTaskGroup(of: [MangaSummary].self) { group in
            for source in sources {
                group.addTask {
                    await withTaskGroup(of: [MangaSummary]?.self) { race in
                        race.addTask { try? await source.search(query) }
                        race.addTask { try? await Task.sleep(for: .seconds(12 * source.timeoutMultiplier)); return nil }
                        let first = await race.next() ?? nil
                        race.cancelAll()
                        return first ?? []
                    }
                }
            }
            var loose: SeriesMatch?
            for await hits in group {
                for h in hits where h.mediaKind.isText == text {
                    let key = Aggregator.seriesKey(h.title, kind: h.mediaKind)
                    let match = SeriesMatch(id: key, title: text ? Aggregator.novelTitle(h.title) : h.title, sources: [h])
                    if keys.contains(key) || compactKeys.contains(compact(key)) {
                        group.cancelAll()
                        return (match, loose)
                    }
                    if loose == nil, keys.contains(where: { k in
                        let a = compact(k.replacingOccurrences(of: " ~novel", with: "")), b = compact(key.replacingOccurrences(of: " ~novel", with: ""))
                        return !b.isEmpty && (a.hasPrefix(b) || b.hasPrefix(a))
                    }) { loose = match }
                }
            }
            return (nil, loose)
        }
    }

    // MARK: Meta lines

    static func meta(_ t: DiscoveryTitle, for shelf: DiscoveryShelf) -> String {
        switch shelf {
        case .topRated: return t.score.map { "Rated \($0)%" } ?? genreLine(t)
        case .completed:
            if let c = t.chapters { return "Finished, \(c) chapter\(c == 1 ? "" : "s")" }
            return t.volumes.map { "Finished, \($0) volumes" } ?? "Finished"
        case .newSeries: return t.year.map { "Started \($0)" } ?? genreLine(t)
        case .novels: return t.volumes.map { "\($0) volumes" } ?? genreLine(t)
        default: return genreLine(t)
        }
    }

    public static func genreLine(_ t: DiscoveryTitle) -> String { t.genres.prefix(2).joined(separator: ", ") }

    // MARK: Disk cache

    struct Cached<Value: Codable>: Codable {
        let fetchedAt: Date
        let key: String
        let value: Value
        func isFresh(_ age: TimeInterval) -> Bool { Date.now.timeIntervalSince(fetchedAt) < age }
    }

    private static let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let dir = base.appending(path: "HomeFeed", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func cacheName(_ page: FeedPage) -> String {
        switch page {
        case .shelf(let s): "shelf-\(s.rawValue)"
        case .genre(let g): "genre-\(g.lowercased().replacingOccurrences(of: " ", with: "-"))"
        default: "other"
        }
    }

    private static func read<Value: Codable>(_ name: String) -> Cached<Value>? {
        guard let data = try? Data(contentsOf: folder.appending(path: name + ".json")) else { return nil }
        return try? JSONDecoder().decode(Cached<Value>.self, from: data)
    }

    private static func write<Value: Codable>(_ name: String, _ value: Value, key: String = "") {
        let c = Cached(fetchedAt: .now, key: key, value: value)
        if let data = try? JSONEncoder().encode(c) { try? data.write(to: folder.appending(path: name + ".json"), options: .atomic) }
    }
}
