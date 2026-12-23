import SwiftUI
import MangaCore
import MangaKit

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State private var refreshing = false

    var body: some View {
        PageScroll {
          ScrollViewReader { proxy in
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Home").font(Theme.Font.title)
                    Spacer()
                    Button { Task { await refresh() } } label: {
                        HStack(spacing: 6) {
                            if refreshing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                            Text("Refresh")
                        }
                    }
                    .buttonStyle(CapsuleButtonStyle(height: 32, padding: 14))
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Refresh Home (⌘R)")
                    .disabled(refreshing)
                }
                .padding(.bottom, 24)
                let slides = heroSlides
                let artwork = slides.prefix(2).flatMap { [$0.item.coverURL, $0.item.discovery?.bannerURL] }
                MacHero(slides: slides).padding(.bottom, 36)
                    .task(id: artwork, priority: .userInitiated) { await app.imageLoader.primeArtwork(artwork) }
                if let notice = app.importNotice {
                    HStack(spacing: 12) {
                        Image(systemName: "books.vertical.fill").foregroundStyle(Theme.accent)
                        Text(notice).font(Theme.Font.bodyStrong)
                        Text("They're in Library, and new chapters show up below.").font(Theme.Font.body).foregroundStyle(Theme.ink2)
                        Spacer(minLength: 12)
                        Button("Open Library") { nav.go(.library); app.importNotice = nil }
                            .buttonStyle(CapsuleButtonStyle(primary: true, height: 32, padding: 14))
                        Button { app.importNotice = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).foregroundStyle(Theme.ink3).frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.accent.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.accent.opacity(0.35), lineWidth: 0.5))
                    .padding(.bottom, 24)
                }
                VStack(alignment: .leading, spacing: 0) { continueSection }.padding(.bottom, Metrics.rhythm)
                VStack(alignment: .leading, spacing: 0) { newChaptersSection }.padding(.bottom, Metrics.rhythm)
                FeedRow(title: "For You", note: forYouNote, items: feed.forYou(app.library, filter: app.contentFilter),
                        loading: feed.recommendationsLoad == .loading, page: .forYou)
                GenreStrip().id("genres")
                VStack(alignment: .leading, spacing: 0) { latestSection }.padding(.bottom, Metrics.rhythm)
                shelf(.trending).id("trending")
                becauseRow(0)
                VStack(alignment: .leading, spacing: 0) { popularSection }.padding(.bottom, Metrics.rhythm)
                RankedRow(title: DiscoveryShelf.topRated.title, note: DiscoveryShelf.topRated.note,
                          items: feed.items(.topRated), loading: feed.shelvesLoad == .loading, page: .shelf(.topRated))
                    .id("topRated")
                shelf(.webtoons)
                becauseRow(1)
                shelf(.sports).id("sports")
                FeedRow(title: "Comics", note: "most read on OceComic", items: feed.comicItems(),
                        loading: feed.comicsLoad == .loading, page: .comics)
                shelf(.novels)
                if !followedNovels.isEmpty {
                    VStack(alignment: .leading, spacing: 0) { novelsSection }.padding(.bottom, Metrics.rhythm)
                }
                shelf(.completed).id("completed")
                becauseRow(2)
                shelf(.delinquents)
                shelf(.popular)
                shelf(.newSeries).id("newSeries")
                becauseRow(3)
                libraryShelf
                if feed.shelvesLoad == .failed {
                    HStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark").foregroundStyle(Theme.orange)
                        Text("AniList didn't answer, so recommendations and genre lists are missing.").font(Theme.Font.body).foregroundStyle(Theme.ink2)
                        Button("Try Again") { Task { await refresh() } }.buttonStyle(LinkButtonStyle()).font(Theme.Font.bodyStrong)
                    }
                }
            }
            .task {
                // `open Manga.app --args -homeScrollTo sports` jumps to a row (screenshots of the whole Home).
                guard let anchor = UserDefaults.standard.string(forKey: "homeScrollTo") else { return }
                try? await Task.sleep(for: .seconds(6))
                proxy.scrollTo(anchor, anchor: .top)
            }
          }
        }
        .task { await feed.load(app) }
    }

    private var feed: HomeFeed { HomeFeed.shared }

    private func refresh() async {
        refreshing = true
        defer { refreshing = false }
        async let updates: Void = app.checkUpdates()
        async let trending: Void = app.loadTrending()
        async let latest: Void = app.loadLatest()
        await feed.load(app, force: true)
        _ = await (updates, trending, latest)
    }

    // MARK: Hero

    /// Up to three series you're reading, then AniList's trending titles (with their banner art).
    private var heroSlides: [HeroSlide] {
        let reading = app.library.continueReading.prefix(3).map { e in
            HeroSlide(item: FeedItem(e.series), entry: e, eyebrow: "Continue reading")
        }
        let taken = Set(reading.flatMap { $0.item.seriesKeys })
        let trending = feed.items(.trending, limit: 12)
            .filter { feed.inLibrary($0, app.library) == false && $0.seriesKeys.isDisjoint(with: taken) }
            .prefix(8 - reading.count)
            .enumerated().map { i, item in HeroSlide(item: item, entry: nil, eyebrow: "No. \(i + 1) trending on AniList") }
        return reading + trending
    }

    // MARK: Discovery rows

    private var forYouNote: String? {
        let seeds = feed.recommendations.map(\.seedTitle)
        guard let first = seeds.first else { return nil }
        if seeds.count == 1 { return "because you read \(first)" }
        return "based on \(first), \(seeds.count > 2 ? "\(seeds[1]) and \(seeds.count - 2) more" : seeds[1])"
    }

    private func shelf(_ s: DiscoveryShelf) -> some View {
        FeedRow(title: s.title, note: s.note, items: feed.items(s, filter: app.contentFilter), loading: feed.shelvesLoad == .loading, page: .shelf(s))
    }

    @ViewBuilder private func becauseRow(_ n: Int) -> some View {
        let rows = feed.becauseRows(app.library)
        if n < rows.count {
            let r = rows[n]
            FeedRow(title: "Because You Read \(r.rec.seedTitle)", note: "AniList recommendations",
                    items: Array(r.items.prefix(20)), page: .because(r.rec.seedID))
        }
    }

    /// Your followed series, most recently read first.
    @ViewBuilder private var libraryShelf: some View {
        let followed = app.library.followed
            .sorted { ($0.progress?.updatedAt ?? $0.addedAt) > ($1.progress?.updatedAt ?? $1.addedAt) }
        if !followed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "Your Library", note: "\(followed.count) series", link: "See All", onLink: { nav.go(.library) })
                CardRow {
                    ForEach(followed.prefix(20)) { e in
                        Button { nav.open(e.series) } label: {
                            SeriesCard(cover: e.series.coverURL, title: e.series.title, meta: Self.updateMeta(e), badge: e.newCount, kind: e.series.kind)
                        }
                        .buttonStyle(.plain)
                        .rightClickMenu { seriesMenu(e.series) }
                    }
                }
                .padding(.top, 16)
            }
            .padding(.bottom, Metrics.rhythm)
        }
    }

    // MARK: Continue Reading

    @ViewBuilder private var continueSection: some View {
        SectionHeader(title: "Continue Reading")
        let entries = app.library.continueReading
        if entries.isEmpty {
            HStack(spacing: 16) {
                Image(systemName: "book").font(.system(size: 24, weight: .light)).foregroundStyle(Theme.ink3)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nothing in progress yet").font(Theme.Font.bodyStrong)
                    Text("Search every source at once and start a series. It will wait for you here.")
                        .font(Theme.Font.body).foregroundStyle(Theme.ink2)
                }
                Spacer(minLength: 16)
                Button { nav.go(.search); nav.focusSearch += 1 } label: { Label("Search", systemImage: "magnifyingglass") }
                    .buttonStyle(CapsuleButtonStyle(primary: true, height: 36, padding: 18))
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.top, 16)
        } else {
            CardRow {
                ForEach(entries.prefix(8)) { entry in ContinueCard(entry: entry) }
            }
            .padding(.top, 16)
        }
    }

    // MARK: New Chapters

    @ViewBuilder private var newChaptersSection: some View {
        let followed = app.library.updates
        SectionHeader(title: "New Chapters",
                      note: followed.isEmpty ? nil : "from the \(followed.count) series you follow",
                      link: followed.isEmpty ? nil : "See All", onLink: { nav.go(.updates) })
        if followed.isEmpty {
            Text("Follow a series and its new chapters show up here, checked every 30 minutes.")
                .font(Theme.Font.body).foregroundStyle(Theme.ink3).padding(.top, 12)
        } else {
            CardRow {
                ForEach(followed.prefix(12)) { e in
                    Button { nav.open(e.series) } label: {
                        SeriesCard(cover: e.series.coverURL, title: e.series.title, meta: Self.updateMeta(e), badge: e.newCount, dim: e.newCount == 0)
                    }
                    .buttonStyle(.plain)
                    .rightClickMenu { seriesMenu(e.series) }
                }
            }
            .padding(.top, 16)
        }
    }

    // MARK: Light Novels (only once the user follows one)

    private var followedNovels: [LibraryEntry] {
        app.library.followed.filter { $0.series.kind.isText }
            .sorted { ($0.progress?.updatedAt ?? $0.addedAt) > ($1.progress?.updatedAt ?? $1.addedAt) }
    }

    @ViewBuilder private var novelsSection: some View {
        SectionHeader(title: "Your Light Novels", note: "\(followedNovels.count) followed")
        CardRow {
            ForEach(followedNovels.prefix(12)) { e in
                Button { nav.open(e.series) } label: {
                    SeriesCard(cover: e.series.coverURL, title: e.series.title,
                               meta: e.progress.map { "\($0.chapterNumber.map { "Ch. \(Fmt.number($0))" } ?? "Reading"), \(Int(($0.fraction * 100).rounded()))%" } ?? Self.updateMeta(e),
                               badge: e.newCount)
                }
                .buttonStyle(.plain)
                .rightClickMenu { seriesMenu(e.series) }
            }
        }
        .padding(.top, 16)
    }

    static func updateMeta(_ e: LibraryEntry) -> String {
        if e.newCount > 0, let latest = e.latest {
            let when = Fmt.day(e.latestFoundAt)
            return when.isEmpty ? "Ch. \(Fmt.number(latest))" : "Ch. \(Fmt.number(latest)), \(when)"
        }
        if e.status == .completed {
            if let n = e.chapterCount, n > 0, e.readChapters.count >= n { return "Finished, read" }
            return e.chapterCount.map { "Finished, \($0)" } ?? "Finished"
        }
        if let latest = e.latest { return "Ch. \(Fmt.number(latest))" }
        return e.lastChecked == nil ? "Not checked yet" : "Up to date"
    }

    private func seriesMenu(_ s: SeriesMatch) -> [MenuItem] {
        [.button("Open Series", icon: "rectangle.stack") { nav.open(s) },
         .button("Read", icon: "book") { nav.read(s) },
         .divider,
         .button("Unfollow", icon: "minus.circle") { app.library.follow(s, false) }]
    }

    // MARK: Latest Releases

    @ViewBuilder private var latestSection: some View {
        SectionHeader(title: "Latest Releases", note: "new English chapters across MangaPill", link: "See All", onLink: { nav.openFeed(.latest) })
        if app.latest.isEmpty {
            CardRow { ForEach(0..<7, id: \.self) { _ in SkeletonCard() } }.padding(.top, 16)
        } else {
            CardRow {
                ForEach(app.latest, id: \.manga.id) { r in
                    let s = SeriesMatch(id: Aggregator.normalize(r.manga.title), title: r.manga.title, sources: [r.manga])
                    Button { nav.open(s) } label: {
                        SeriesCard(cover: r.manga.coverURL, title: r.manga.title, meta: Self.releaseMeta(r),
                                   badge: app.library.isFollowed(s.id) ? 1 : 0)
                    }
                    .buttonStyle(.plain)
                    .rightClickMenu {
                        [.button("Open Series", icon: "rectangle.stack") { nav.open(s) },
                         .button(app.library.isFollowed(s.id) ? "Unfollow" : "Follow", icon: "plus.circle") {
                             app.library.follow(s, !app.library.isFollowed(s.id))
                         }]
                    }
                }
            }
            .padding(.top, 16)
        }
    }

    static func releaseMeta(_ r: LatestRelease) -> String {
        let ch = r.chapterNumber.map { "Ch. \(Fmt.number($0))" } ?? "New chapter"
        let when = r.releasedAt.map { relativeDate($0) } ?? ""
        return when.isEmpty ? ch : "\(ch), \(when)"
    }

    // MARK: Popular

    @ViewBuilder private var popularSection: some View {
        SectionHeader(title: "Popular This Week", note: "on MangaPill", link: app.trending.isEmpty ? nil : "See All", onLink: { nav.openFeed(.popular) })
        if app.trending.isEmpty {
            if app.trendingFailed {
                HStack(spacing: 12) {
                    Text("MangaPill didn't answer, so the popular list isn't here yet.").font(Theme.Font.body).foregroundStyle(Theme.ink3)
                    Button("Try Again") { Task { await app.loadTrending() } }.buttonStyle(LinkButtonStyle()).font(Theme.Font.bodyStrong)
                }
                .padding(.top, 12)
            } else {
                CardRow { ForEach(0..<7, id: \.self) { _ in SkeletonCard() } }.padding(.top, 16)
            }
        } else {
            CardRow {
                ForEach(app.trending) { s in
                    Button { nav.open(s) } label: {
                        SeriesCard(cover: s.coverURL, title: s.title, meta: app.library.isFollowed(s.id) ? "Following" : "")
                    }
                    .buttonStyle(.plain)
                    .rightClickMenu {
                        [.button("Open Series", icon: "rectangle.stack") { nav.open(s) },
                         .button("Read Chapter 1", icon: "book") { nav.read(s) },
                         .button(app.library.isFollowed(s.id) ? "Unfollow" : "Follow", icon: "plus.circle") {
                             app.library.follow(s, !app.library.isFollowed(s.id))
                         }]
                    }
                }
            }
            .padding(.top, 16)
        }
    }
}

/// Continue Reading card, 300 × 150 (mockup .cont).
struct ContinueCard: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.sectionAccent) private var accent
    let entry: LibraryEntry
    @State private var hover = false

    private struct Info { var pill: String; var subtitle: String; var left: String; var right: String; var fraction: Double; var upNext: Bool }

    private var info: Info {
        guard let p = entry.progress else { return Info(pill: "", subtitle: "", left: "", right: "", fraction: 0, upNext: false) }
        let chapterNo = p.chapterNumber.map { "Chapter \(Fmt.number($0))" } ?? "Chapter"
        if p.isFinished {
            // Finished this chapter: point at the next one if there is one.
            if let list = app.cachedChapters(entry.id), let i = list.chapters.firstIndex(where: { $0.id == p.chapterID }), i + 1 < list.chapters.count {
                let next = list.chapters[i + 1]
                let date = next.options.compactMap(\.uploadedAt).first
                return Info(pill: entry.newCount > 0 ? "New, up next" : "Up next", subtitle: next.shortLabel,
                            left: date.map { "Out \(Fmt.day($0).lowercased())" } ?? "Ready to read", right: "", fraction: 0, upNext: true)
            }
            if let latest = entry.latest, let n = p.chapterNumber, latest > n {
                return Info(pill: entry.newCount > 0 ? "New, up next" : "Up next", subtitle: "Chapter \(Fmt.number(n + 1))",
                            left: "Ready to read", right: "", fraction: 0, upNext: true)
            }
            return Info(pill: chapterNo, subtitle: Fmt.chapterSubtitle(p.chapterTitle), left: "Finished", right: "All caught up", fraction: 1, upNext: false)
        }
        let saved = app.downloads.state(series: entry.id, chapter: p.chapterID) == .done
        return Info(pill: chapterNo, subtitle: Fmt.chapterSubtitle(p.chapterTitle),
                    left: p.positionLabel,
                    right: saved ? "Saved" : Fmt.day(p.updatedAt),
                    fraction: p.fraction, upNext: false)
    }

    var body: some View {
        let i = info
        Button {
            if i.upNext || entry.progress == nil { nav.read(entry.series) }
            else if let p = entry.progress { nav.read(entry.series, chapterID: p.chapterID, page: p.page) }
        } label: {
            HStack(spacing: 0) {
                RemoteImage(entry.series.coverURL).frame(width: 100, height: 150).clipped()
                VStack(alignment: .leading, spacing: 0) {
                    Text(i.pill.uppercased()).font(Theme.Font.label).tracking(0.5).foregroundStyle(accent).lineLimit(1)
                    Text(entry.series.title).font(Theme.Font.bodyStrong).lineLimit(1).padding(.top, 2)
                    Text(i.subtitle).font(Theme.Font.meta).foregroundStyle(Theme.ink2).lineLimit(1).padding(.top, 4)
                    Spacer(minLength: 8)
                    ProgressLine(i.fraction)
                    HStack {
                        Text(i.left)
                        Spacer(minLength: 4)
                        Text(i.right)
                    }
                    .font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1).padding(.top, 8)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 300, height: 150)
            .background(Theme.surface)
            .overlay(Color.white.opacity(hover ? 0.03 : 0))
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(i.upNext ? accent.opacity(0.5) : Theme.hair, lineWidth: i.upNext ? 1 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .rightClickMenu {
            [.button("Open Series", icon: "rectangle.stack") { nav.open(entry.series) },
             .divider,
             .button("Remove from Continue Reading", icon: "xmark.circle") { app.library.removeProgress(entry.id) }]
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the reader")
    }
}
