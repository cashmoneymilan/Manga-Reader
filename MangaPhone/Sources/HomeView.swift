import SwiftUI
import MangaCore
import MangaKit

/// Featured pages at the top (your Continue Reading, then Popular), then rows:
/// Continue Reading, New Chapters, Latest Releases, Your Library, Popular This Week.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @State private var heroID: String?
    @State private var latestLoaded = false
    @State private var showSettings = false
    /// The iPhone Duo side column: hero cards stay clear of it while the row scrolls under it.
    @Environment(\.screenSideInsets) private var sideColumn
    @Environment(\.wideLayout) private var wide

    var body: some View {
      ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                hero
                continueReading
                newChapters
                FeedRow(title: "For You", note: forYouNote, items: feed.forYou(app.library, filter: app.contentFilter),
                        loading: feed.recommendationsLoad == .loading, page: .forYou, zone: "foryou")
                GenreStrip().id("genres")
                latestReleases
                shelf(.trending).id("trending")
                becauseRow(0)
                popular
                RankedRow(title: DiscoveryShelf.topRated.title, note: "Highest rated on AniList",
                          items: feed.items(.topRated), loading: feed.shelvesLoad == .loading, page: .shelf(.topRated))
                    .id("topRated")
                shelf(.webtoons)
                becauseRow(1)
                shelf(.sports).id("sports")
                FeedRow(title: "Comics", note: "Most read on OceComic", items: feed.comicItems(),
                        loading: feed.comicsLoad == .loading, page: .comics, zone: "comics")
                    .id("comics")
                shelf(.novels)
                lightNovels
                shelf(.completed).id("completed")
                becauseRow(2)
                shelf(.delinquents)
                shelf(.popular)
                shelf(.newSeries).id("newSeries")
                becauseRow(3)
                yourLibrary.id("library")
                if feed.shelvesLoad == .failed {
                    FailedCard(text: "AniList didn't answer, so recommendations and genres are missing.") { Task { await refresh() } }
                        .readableWidth()
                        .sidePadding(20)
                }
                if app.library.followed.isEmpty && app.library.continueReading.isEmpty { startCard }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .fullBleed()
        .scrollIndicators(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .principal) { AppModeToggle() }
            // On iPad the open sidebar has Settings at the bottom (the sidebar is the leading safe-area inset).
            if !(PadLayout.isPad && sideColumn.leading > 0) {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            if app.checkingUpdates {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking for new chapters")
                }
            }
        }
        .sheet(isPresented: $showSettings) { PhoneSettingsView() }
        .refreshable { await refresh() }
        .task {
            guard app.latest.isEmpty else { latestLoaded = true; return }
            await app.loadLatest()
            latestLoaded = true
        }
        .task { await feed.load(app) }
        .task(id: heroItems.prefix(4).map { $0.series.coverURL }, priority: .userInitiated) {
            await app.imageLoader.primeArtwork(heroItems.prefix(4).map { $0.series.coverURL })
        }
        #if DEBUG
        .task { await debugHooks(proxy) }
        #endif
      }
    }

    #if DEBUG
    /// Simulator checks (launch arguments): -homeScrollTo genres|trending|topRated|sports|comics|completed|newSeries|library,
    /// -feedPage forYou|genre:Sports|shelf:topRated|comics, -openForYou 0 (opens the nth For You title).
    private func debugHooks(_ proxy: ScrollViewProxy) async {
        let d = UserDefaults.standard
        try? await Task.sleep(for: .seconds(5))
        if let anchor = d.string(forKey: "homeScrollTo") { proxy.scrollTo(anchor, anchor: .top) }
        //   -openSettings YES   opens the Settings sheet (screenshots of the iCloud Sync row)
        if d.bool(forKey: "openSettings") { showSettings = true }
        if let p = d.string(forKey: "feedPage") {
            let parts = p.split(separator: ":", maxSplits: 1).map(String.init)
            switch parts[0] {
            case "forYou": router.showPage(.forYou)
            case "comics": router.showPage(.comics)
            case "latest": router.showPage(.latest)
            case "genre" where parts.count == 2: router.showPage(.genre(parts[1]))
            case "shelf" where parts.count == 2: if let s = DiscoveryShelf(rawValue: parts[1]) { router.showPage(.shelf(s)) }
            default: break
            }
        }
        if d.object(forKey: "openForYou") != nil {
            let items = feed.forYou(app.library)
            let n = d.integer(forKey: "openForYou")
            if n < items.count { FeedActions.open(items[n], app: app, router: router) }
        }
    }
    #endif

    private var feed: HomeFeed { HomeFeed.shared }

    private var forYouNote: String? {
        let seeds = feed.recommendations.map(\.seedTitle)
        guard let first = seeds.first else { return nil }
        if seeds.count == 1 { return "Because you read \(first)" }
        return seeds.count > 2 ? "Based on \(first), \(seeds[1]) and \(seeds.count - 2) more" : "Based on \(first) and \(seeds[1])"
    }

    private func shelf(_ s: DiscoveryShelf) -> some View {
        FeedRow(title: s.title, note: s.note.prefix(1).uppercased() + s.note.dropFirst(), items: feed.items(s, filter: app.contentFilter),
                loading: feed.shelvesLoad == .loading, page: .shelf(s), zone: s.rawValue)
    }

    @ViewBuilder private func becauseRow(_ n: Int) -> some View {
        let rows = feed.becauseRows(app.library)
        if n < rows.count {
            let r = rows[n]
            FeedRow(title: "Because You Read \(r.rec.seedTitle)", note: "AniList recommendations",
                    items: Array(r.items.prefix(20)), page: .because(r.rec.seedID), zone: "because\(n)")
        }
    }

    private func refresh() async {
        async let updates: Void = app.checkUpdates()
        async let trending: Void = app.loadTrending()
        async let latest: Void = app.loadLatest()
        await feed.load(app, force: true)
        _ = await (updates, trending, latest)
        latestLoaded = true
    }

    // MARK: Hero

    private var heroItems: [HeroItem] {
        let reading = app.library.continueReading.prefix(4).map { HeroItem(series: $0.series, entry: $0) }
        let taken = Set(reading.map(\.id))
        let popular = app.trending.filter { !taken.contains($0.id) }.prefix(8 - reading.count)
            .map { s in HeroItem(series: app.library.entry(s.id)?.series ?? s, entry: nil) }
        return reading + popular
    }

    @ViewBuilder private var hero: some View {
        let items = heroItems
        if items.isEmpty {
            if app.trendingFailed {
                FailedCard(text: "Couldn't load what's popular.") { Task { await app.loadTrending() } }
                    .readableWidth()
                    .sidePadding(20)
            } else {
                RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous)
                    .fill(Theme.surface)
                    .frame(height: HeroCard.height)
                    .overlay(alignment: .top) {
                        RoundedRectangle(cornerRadius: Theme.coverRadius).fill(Theme.surface2)
                            .frame(width: 150, height: 225).padding(.top, 28)
                    }
                    .shimmer()
                    .frame(maxWidth: wide ? 420 : .infinity)
                    .sidePadding(20)
                    .accessibilityLabel("Loading")
            }
        } else {
            VStack(spacing: 14) {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(items) { item in
                            HeroCard(item: item, latest: latest(for: item.series))
                                .containerRelativeFrame(.horizontal) { w, _ in PadLayout.heroWidth(container: w, side: sideColumn, wide: wide) }
                                .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .sideMargins(20)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $heroID)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                if items.count > 1 {
                    PageDots(count: items.count, current: items.firstIndex { $0.id == heroID } ?? 0)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func latest(for series: SeriesMatch) -> LatestRelease? {
        app.latest.first { Aggregator.normalize($0.manga.title) == series.id }
    }

    // MARK: Continue Reading

    @ViewBuilder private var continueReading: some View {
        let items = Array(app.library.continueReading.prefix(12))
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Continue Reading")
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(items) { entry in
                            Button { Task { await router.resume(entry.series, app: app) } } label: {
                                ContinueCard(entry: entry, opening: router.opening == entry.id)
                            }
                            .buttonStyle(PressableStyle())
                            .seriesMenu(entry.series)
                        }
                    }
                    .scrollTargetLayout()
                }
                .sideMargins(20)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
    }

    // MARK: New Chapters

    private var newEntries: [LibraryEntry] {
        app.library.followed.filter { $0.newCount > 0 }
            .sorted { ($0.latestFoundAt ?? .distantPast) > ($1.latestFoundAt ?? .distantPast) }
    }

    @ViewBuilder private var newChapters: some View {
        let followed = app.library.followed
        if !followed.isEmpty {
            let items = newEntries
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "New Chapters", action: items.isEmpty ? nil : "See All") { router.tab = .updates }
                if items.isEmpty {
                    StatusRow(icon: app.checkingUpdates ? nil : "checkmark.circle.fill",
                              title: app.checkingUpdates ? "Checking \(followed.count) series" : "You're up to date",
                              detail: app.checkingUpdates ? "New chapters show up here as they're found." : "Nothing new in the \(followed.count) series you follow.")
                        .readableWidth()
                        .sidePadding(20)
                } else {
                    coverRow(items.prefix(20).map { e in
                        CoverRowItem(series: e.series, meta: newMeta(e), badge: e.newCount)
                    }, zone: "new")
                }
            }
        }
    }

    private func newMeta(_ e: LibraryEntry) -> String {
        guard let n = e.latest else { return "" }
        let when = Formatters.short(e.latestFoundAt)
        return when == "Today" ? "Ch. \(MergedChapter.format(n)), today" : "Ch. \(MergedChapter.format(n))"
    }

    // MARK: Latest Releases

    @ViewBuilder private var latestReleases: some View {
        let items = Array(app.latest.prefix(24))
        if !items.isEmpty || !latestLoaded {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Latest Releases", action: items.isEmpty ? nil : "See All") { router.showPage(.latest) }
                ScrollView(.horizontal) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(LatestRow.height), spacing: 0), count: 3), spacing: 16) {
                        if items.isEmpty {
                            ForEach(0..<6, id: \.self) { _ in LatestRow.Skeleton() }
                        } else {
                            ForEach(Array(items.enumerated()), id: \.offset) { i, r in
                                let series = r.series(in: app)
                                Button { router.show(series, zoom: "home.latest.\(i)") } label: {
                                    LatestRow(release: r, followed: app.library.isFollowed(series.id),
                                              divider: i % 3 != 2, zoomID: "home.latest.\(i)")
                                }
                                .buttonStyle(.plain)
                                .seriesMenu(series)
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .sideMargins(20)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
            }
        }
    }

    // MARK: Your Library

    @ViewBuilder private var yourLibrary: some View {
        let followed = app.library.followed
        if !followed.isEmpty {
            let recent = followed.sorted {
                ($0.progress?.updatedAt ?? $0.addedAt) > ($1.progress?.updatedAt ?? $1.addedAt)
            }.prefix(16)
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Your Library", action: "See All") { router.tab = .library }
                coverRow(recent.map { e in
                    CoverRowItem(series: e.series, meta: libraryMeta(e), badge: e.newCount)
                }, zone: "library")
            }
        }
    }

    /// Only once the user follows a light novel.
    @ViewBuilder private var lightNovels: some View {
        let novels = app.library.followed.filter { $0.series.kind.isText }
            .sorted { ($0.progress?.updatedAt ?? $0.addedAt) > ($1.progress?.updatedAt ?? $1.addedAt) }
        if !novels.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Your Light Novels")
                coverRow(novels.prefix(16).map { e in
                    CoverRowItem(series: e.series, meta: e.progress.map { p in
                        "\(p.chapterNumber.map { "Ch. \(MergedChapter.format($0))" } ?? "Reading"), \(p.positionLabel)"
                    } ?? libraryMeta(e), badge: e.newCount)
                }, zone: "novels")
            }
        }
    }

    private func libraryMeta(_ e: LibraryEntry) -> String {
        if let p = e.progress { return p.chapterNumber.map { "Ch. \(MergedChapter.format($0))" } ?? p.chapterTitle }
        if let c = e.chapterCount, c > 0 { return "\(c) chapter\(c == 1 ? "" : "s")" }
        return ""
    }

    // MARK: Popular

    @ViewBuilder private var popular: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Popular This Week", action: app.trending.isEmpty ? nil : "See All") { router.showPage(.popular) }
            if app.trending.isEmpty {
                if app.trendingFailed {
                    FailedCard(text: "Couldn't load what's popular.") { Task { await app.loadTrending() } }
                        .readableWidth()
                        .sidePadding(20)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 14) { ForEach(0..<4, id: \.self) { _ in SkeletonTile() } }
                            .sidePadding(20)
                    }
                    .scrollDisabled(true)
                }
            } else {
                coverRow(app.trending.prefix(20).enumerated().map { i, s in
                    CoverRowItem(series: app.library.entry(s.id)?.series ?? s, meta: "No. \(i + 1) this week", badge: 0)
                }, zone: "popular")
            }
        }
    }

    // MARK: Nothing followed yet

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("Build your library").font(Theme.Font.section).foregroundStyle(Theme.ink)
            Text("Search MangaPill, MangaDex, MangaTown and MangaKatana at once. Follow a series and its new chapters land here.")
                .font(Theme.Font.body).foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Button("Search for a Series") { router.tab = .search }
                .buttonStyle(PillButtonStyle(primary: true))
                .padding(.top, 6)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Theme.accent.opacity(0.22), Theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .cardChrome()
        .readableWidth()
        .sidePadding(20)
    }

    // MARK: Shared row

    private struct CoverRowItem: Identifiable {
        let series: SeriesMatch
        let meta: String
        let badge: Int
        var id: String { series.id }
    }

    private func coverRow(_ items: [CoverRowItem], zone: String) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(items) { item in
                    let zoom = "home.\(zone).\(item.id)"
                    Button { router.show(item.series, zoom: zoom) } label: {
                        CoverTile(title: item.series.title, cover: item.series.coverURL, meta: item.meta,
                                  badge: item.badge, zoomID: zoom)
                    }
                    .buttonStyle(PressableStyle())
                    .seriesMenu(item.series)
                }
            }
            .scrollTargetLayout()
        }
        .sideMargins(20)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }
}

// MARK: - Hero card

struct HeroItem: Identifiable {
    let series: SeriesMatch
    let entry: LibraryEntry?
    var id: String { series.id }
}

/// Big featured card: blurred cover backdrop, sharp cover, title, where you are, and Continue/Read.
struct HeroCard: View {
    static let height: CGFloat = 500
    let item: HeroItem
    let latest: LatestRelease?
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    private var zoomID: String { "home.hero.\(item.id)" }
    private var progress: ReadingProgress? { item.entry?.progress }

    var body: some View {
        let followed = app.library.isFollowed(item.id)
        // Full-bleed cover art fills the card; the text and buttons sit on a dark fade at the bottom.
        Color.clear
            .frame(height: Self.height)
            .overlay(alignment: .top) {
                RemoteImage(item.series.coverURL)
                    .frame(height: Self.height, alignment: .top)
                    .clipped()
                    .zoomSource(zoomID)
            }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .clear, location: 0.42),
                                       .init(color: Theme.canvas.opacity(0.75), location: 0.66),
                                       .init(color: Theme.canvas.opacity(0.97), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    Text(eyebrow)
                        .font(Theme.Font.label).kerning(0.8)
                        .foregroundStyle(progress != nil ? Theme.accent : Theme.ink2)
                    Text(item.series.title)
                        .font(item.series.title.count > 22 ? Theme.Font.section : Theme.Font.title)
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .padding(.top, 4)
                    Text(subtitle)
                        .font(Theme.Font.body).foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .padding(.top, 4)
                    if let p = progress, !p.isFinished, p.pageCount > 0 {
                        ProgressLine(p.fraction).frame(width: 140).padding(.top, 10)
                    }
                    HStack(spacing: 10) {
                        Button { Task { await router.resume(item.series, app: app) } } label: {
                            HStack(spacing: 8) {
                                if router.opening == item.id {
                                    ProgressView().tint(.black).controlSize(.small)
                                } else {
                                    Image(systemName: "book.fill")
                                }
                                Text(progress != nil && !(progress?.isFinished ?? false) ? "Continue" : "Read")
                            }
                            .font(Theme.Font.bodyStrong)
                            .foregroundStyle(.black)
                            .frame(maxWidth: 220).frame(height: 46)
                            .background(Capsule().fill(.white))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(PressableStyle())
                        Button { Actions.toggleFollow(item.series, app: app) } label: {
                            Image(systemName: followed ? "checkmark" : "plus")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 46, height: 46)
                                .background(Circle().fill(.ultraThinMaterial))
                                .overlay(Circle().strokeBorder(Theme.hair2, lineWidth: 0.5))
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel(followed ? "Following" : "Follow")
                    }
                    .padding(.top, 16)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous))
            .cardChrome(radius: Theme.heroRadius)
            .contentShape(RoundedRectangle(cornerRadius: Theme.heroRadius))
            .onTapGesture { router.show(item.series, zoom: zoomID) }
            .seriesMenu(item.series)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(item.series.title)
    }

    private var eyebrow: String {
        if progress != nil { return "CONTINUE READING" }
        if let i = app.trending.firstIndex(where: { $0.id == item.id }) { return "NO. \(i + 1) THIS WEEK" }
        return "POPULAR THIS WEEK"
    }

    private var subtitle: String {
        if let p = progress { return p.placeLabel }
        if let l = latest, let n = l.chapterNumber {
            let when = Formatters.ago(l.releasedAt)
            return when.isEmpty ? "Chapter \(MergedChapter.format(n)) is out" : "Chapter \(MergedChapter.format(n)), \(when.lowercased())"
        }
        if let c = app.library.entry(item.id)?.chapterCount, c > 0 { return "\(c) chapter\(c == 1 ? "" : "s")" }
        if let s = item.series.sources.first { return "On \(app.sourceName(s.sourceID))" }
        return ""
    }
}

// MARK: - Continue card

/// 300×148 card: blurred cover wash, cover, CHAPTER N, title, page x of y, progress line.
struct ContinueCard: View {
    @Environment(\.sectionAccent) private var accent
    let entry: LibraryEntry
    var opening = false

    var body: some View {
        let p = entry.progress
        HStack(spacing: 14) {
            CoverView(entry.series.coverURL)
                .frame(width: 82)
            VStack(alignment: .leading, spacing: 3) {
                Text((p?.chapterLabel ?? "").uppercased())
                    .font(Theme.Font.label).kerning(0.5)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                Text(entry.series.title)
                    .font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if opening {
                        ProgressView().controlSize(.mini).tint(Theme.ink2)
                    } else {
                        Image(systemName: p?.isFinished == true ? "forward.fill" : "book.fill").font(.system(size: 10))
                    }
                    Text(pageText(p)).lineLimit(1)
                }
                .font(Theme.Font.meta).foregroundStyle(Theme.ink2)
                ProgressLine(p?.fraction ?? 0).padding(.top, 4)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(width: 300, height: 148)
        .background {
            ZStack {
                Theme.surface
                RemoteImage(entry.series.coverURL).blur(radius: 30, opaque: true).opacity(0.45)
                LinearGradient(colors: [Theme.surface.opacity(0.35), Theme.surface.opacity(0.85)], startPoint: .leading, endPoint: .trailing)
            }
        }
        .cardChrome()
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the reader")
    }

    private func pageText(_ p: ReadingProgress?) -> String {
        guard let p else { return "" }
        if p.isFinished { return "Finished, next chapter" }
        return p.positionLabel
    }
}

// MARK: - Latest release row

private struct LatestRow: View {
    static let height: CGFloat = 78
    let release: LatestRelease
    let followed: Bool
    let divider: Bool
    let zoomID: String

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(release.manga.coverURL)
                .frame(width: 46, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
                .zoomSource(zoomID)
            VStack(alignment: .leading, spacing: 3) {
                Text(release.manga.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                HStack(spacing: 6) {
                    if let n = release.chapterNumber {
                        Text("Ch. \(MergedChapter.format(n))").foregroundStyle(Theme.ink2)
                    }
                    Text(Formatters.ago(release.releasedAt)).foregroundStyle(Theme.ink3)
                }
                .font(Theme.Font.meta)
                if followed {
                    Label("Following", systemImage: "checkmark.circle.fill")
                        .font(Theme.Font.meta).foregroundStyle(Theme.accent)
                        .labelStyle(.titleAndIcon)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: 300, height: Self.height)
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Theme.hair).frame(height: 0.5).padding(.leading, 58) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    struct Skeleton: View {
        var body: some View {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 7).fill(Theme.surface2).frame(width: 46, height: 66)
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.surface2).frame(width: 150, height: 12)
                    RoundedRectangle(cornerRadius: 5).fill(Theme.surface).frame(width: 90, height: 10)
                }
                Spacer()
            }
            .frame(width: 300, height: LatestRow.height)
            .shimmer()
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Small status cards

/// One-line status in a rounded card ("You're up to date").
struct StatusRow: View {
    let icon: String?
    let title: String
    let detail: String
    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let icon { Image(systemName: icon).foregroundStyle(Theme.green) } else { ProgressView().controlSize(.small) }
            }
            .font(.system(size: 22))
            .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink)
                Text(detail).font(Theme.Font.meta).foregroundStyle(Theme.ink3)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}

struct FailedCard: View {
    let text: String
    let retry: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 20)).foregroundStyle(Theme.orange)
            Text(text).font(Theme.Font.body).foregroundStyle(Theme.ink2)
            Spacer(minLength: 0)
            Button("Try Again", action: retry).buttonStyle(PillButtonStyle(height: 36))
        }
        .padding(16)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}
