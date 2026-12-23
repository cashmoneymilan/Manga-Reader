import SwiftUI
import MangaCore
import MangaKit

// MARK: Opening feed items

/// Opens a Home item: series straight away, AniList titles after finding them on the sources;
/// when no source has one, Search opens with its title so nothing is a dead end.
@MainActor enum FeedActions {
    static func open(_ item: FeedItem, app: AppModel, nav: Navigator) {
        Task {
            if let s = await HomeFeed.shared.resolve(item, app: app) { nav.open(s) } else { search(item.title, app: app, nav: nav) }
        }
    }

    static func read(_ item: FeedItem, app: AppModel, nav: Navigator) {
        Task {
            if let s = await HomeFeed.shared.resolve(item, app: app) { nav.read(s) } else { search(item.title, app: app, nav: nav) }
        }
    }

    static func follow(_ item: FeedItem, app: AppModel, nav: Navigator) {
        Task {
            guard let s = await HomeFeed.shared.resolve(item, app: app) else { search(item.title, app: app, nav: nav); return }
            app.library.follow(s, !app.library.isFollowed(s.id))
        }
    }

    static func search(_ title: String, app: AppModel, nav: Navigator) {
        nav.go(.search)
        nav.search.query = title
        nav.search.run(app, query: title)
    }

    static func menu(_ item: FeedItem, app: AppModel, nav: Navigator) -> [MenuItem] {
        let inLibrary = HomeFeed.shared.inLibrary(item, app.library)
        return [.button("Open Series", icon: "rectangle.stack") { open(item, app: app, nav: nav) },
                .button("Read", icon: "book") { read(item, app: app, nav: nav) },
                .button("Search All Sources", icon: "magnifyingglass") { search(item.title, app: app, nav: nav) },
                .divider,
                .button(inLibrary ? "Unfollow" : "Follow", icon: inLibrary ? "minus.circle" : "plus.circle") { follow(item, app: app, nav: nav) }]
    }
}

// MARK: Cards

/// 148 pt cover card for discovery rows: kind tag, "in your library" tick, spinner while it's looked up.
struct FeedCard: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let item: FeedItem
    var width: CGFloat = Metrics.coverWidth
    @State private var hover = false

    var body: some View {
        let feed = HomeFeed.shared
        let owned = feed.inLibrary(item, app.library)
        let busy = feed.resolving == item.id
        Button { FeedActions.open(item, app: app, nav: nav) } label: {
            VStack(alignment: .leading, spacing: 0) {
                CoverView(item.coverURL)
                    .overlay(alignment: .bottomLeading) { KindBadge(item.kind) }
                    .overlay(alignment: .topTrailing) { if owned { LibraryTick().padding(8) } }
                    .overlay {
                        if busy {
                            RoundedRectangle(cornerRadius: Theme.coverRadius, style: .continuous).fill(.black.opacity(0.55))
                                .overlay { VStack(spacing: 8) { ProgressView().controlSize(.small); Text("Finding it").font(Theme.Font.meta).foregroundStyle(Theme.ink2) } }
                        }
                    }
                    .scaleEffect(hover ? 1.02 : 1)
                    .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hover)
                Text(item.title).font(Theme.Font.bodyStrong).lineLimit(1).truncationMode(.tail).padding(.top, 8)
                Text(item.meta.isEmpty ? " " : item.meta).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1).padding(.top, 2)
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(item.title)
        .rightClickMenu { FeedActions.menu(item, app: app, nav: nav) }
        .accessibilityElement(children: .combine)
        .accessibilityValue(owned ? "In your library" : "")
    }
}

/// Blue tick on covers of series already in the library.
struct LibraryTick: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(Circle().fill(Theme.accent))
            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
            .accessibilityLabel("In your library")
    }
}

// MARK: Rows

/// Heading plus a scrolling row of feed cards. Grey cards while loading; hides itself when empty or failed.
struct FeedRow: View {
    @Environment(Navigator.self) private var nav
    let title: String
    var note: String?
    let items: [FeedItem]
    var loading = false
    var page: FeedPage?

    var body: some View {
        if !items.isEmpty || loading {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: title, note: note, link: page == nil || items.isEmpty ? nil : "See All",
                              onLink: page.map { p in { nav.openFeed(p) } })
                CardRow {
                    if items.isEmpty {
                        ForEach(0..<7, id: \.self) { _ in SkeletonCard() }
                    } else {
                        ForEach(items) { FeedCard(item: $0) }
                    }
                }
                .padding(.top, 16)
            }
            .padding(.bottom, Metrics.rhythm)
        }
    }
}

/// Chart-style list (rank, small cover, title, rating), three rows tall, scrolling sideways.
struct RankedRow: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let title: String
    var note: String?
    let items: [FeedItem]
    var loading = false
    var page: FeedPage?

    var body: some View {
        if !items.isEmpty || loading {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: title, note: note, link: page == nil || items.isEmpty ? nil : "See All",
                              onLink: page.map { p in { nav.openFeed(p) } })
                ScrollView(.horizontal) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(96), spacing: 12), count: 3), spacing: 28) {
                        if items.isEmpty {
                            ForEach(0..<9, id: \.self) { _ in RankedCell.Skeleton() }
                        } else {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                RankedCell(rank: i + 1, item: item, divider: i % 3 != 2)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .scrollIndicators(.never)
                .padding(.top, 16)
            }
            .padding(.bottom, Metrics.rhythm)
        }
    }
}

private struct RankedCell: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let rank: Int
    let item: FeedItem
    let divider: Bool
    @State private var hover = false

    var body: some View {
        let owned = HomeFeed.shared.inLibrary(item, app.library)
        let busy = HomeFeed.shared.resolving == item.id
        Button { FeedActions.open(item, app: app, nav: nav) } label: {
            HStack(spacing: 14) {
                Text("\(rank)").font(Theme.Font.section).monospacedDigit().foregroundStyle(Theme.ink3).frame(width: 30, alignment: .trailing)
                RemoteImage(item.coverURL)
                    .frame(width: 60, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
                    .overlay { if busy { RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.55)).overlay { ProgressView().controlSize(.small) } } }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(Theme.Font.bodyStrong).lineLimit(2)
                    Text(item.meta).font(Theme.Font.meta).foregroundStyle(Theme.ink2).lineLimit(1)
                    if let g = item.discovery?.genres.prefix(3).joined(separator: ", "), !g.isEmpty {
                        Text(g).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                    }
                    if owned {
                        Label("In your library", systemImage: "checkmark.circle.fill").font(Theme.Font.meta).foregroundStyle(Theme.accent)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(width: 340, height: 96)
            .background(RoundedRectangle(cornerRadius: 10).fill(hover ? Color.white.opacity(0.04) : .clear).padding(-4))
            .overlay(alignment: .bottom) { if divider { Rectangle().fill(Theme.hair).frame(height: 0.5).padding(.leading, 118).offset(y: 6) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .rightClickMenu { FeedActions.menu(item, app: app, nav: nav) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Number \(rank), \(item.title)")
    }

    struct Skeleton: View {
        var body: some View {
            HStack(spacing: 14) {
                SkeletonBar(width: 22, height: 16).frame(width: 30, alignment: .trailing)
                RoundedRectangle(cornerRadius: 8).fill(Theme.surface2).frame(width: 60, height: 90)
                VStack(alignment: .leading, spacing: 8) { SkeletonBar(width: 160, height: 12); SkeletonBar(width: 90, height: 10, color: Theme.surface) }
                Spacer(minLength: 0)
            }
            .frame(width: 340, height: 96)
        }
    }
}

// MARK: Genres

/// Coloured genre tiles with a few real covers fanned on the right.
struct GenreStrip: View {
    @Environment(Navigator.self) private var nav
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Browse by Genre", note: "from AniList")
            ScrollView(.horizontal) {
                LazyHGrid(rows: [GridItem(.fixed(104), spacing: 14), GridItem(.fixed(104), spacing: 14)], spacing: 14) {
                    ForEach(DiscoveryGenre.all) { g in GenreTile(genre: g) }
                }
                .padding(.vertical, 2).padding(.horizontal, 2)
            }
            .scrollIndicators(.never)
            .padding(.top, 16)
        }
        .padding(.bottom, Metrics.rhythm)
    }
}

struct GenreTile: View {
    @Environment(Navigator.self) private var nav
    let genre: DiscoveryGenre
    @State private var hover = false

    var body: some View {
        let covers = HomeFeed.shared.genreCovers[genre.name] ?? []
        let base = Color(hex: genre.color)
        Button { nav.openFeed(.genre(genre.name)) } label: {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [base.opacity(0.95), base.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                // Fanned covers on the right, cropped by the tile.
                ZStack {
                    ForEach(Array(covers.prefix(3).enumerated().reversed()), id: \.offset) { i, url in
                        RemoteImage(url)
                            .frame(width: 58, height: 87)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                            .rotationEffect(.degrees(Double(i) * 9 - 4))
                            .offset(x: CGFloat(i) * 26, y: CGFloat(i) * 4)
                    }
                }
                .frame(width: 130, height: 104, alignment: .leading)
                .offset(x: 128, y: 14)
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: genre.icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                    Spacer(minLength: 0)
                    Text(genre.displayName).font(Theme.Font.bodyStrong).foregroundStyle(.white).lineLimit(2)
                        .frame(maxWidth: 120, alignment: .leading)
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                }
                .padding(14)
            }
            .frame(width: 236, height: 104)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(.white.opacity(hover ? 0.3 : 0.12), lineWidth: 0.5))
            .scaleEffect(hover ? 1.02 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hover)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(genre.displayName)
        .accessibilityHint("Opens the genre")
    }
}

// MARK: Hero

/// One featured slide: something you're reading, or a trending AniList title.
struct HeroSlide: Identifiable {
    let item: FeedItem
    let entry: LibraryEntry?
    let eyebrow: String
    var id: String { item.id }
}

/// Big featured banner at the top of Mac Home: wide art (or the blurred cover), cover, title,
/// description and Read / Follow. Moves on every 9 seconds unless the pointer is over it.
struct MacHero: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let slides: [HeroSlide]
    @State private var index = 0
    @State private var hover = false
    static let height: CGFloat = 340

    var body: some View {
        let i = slides.isEmpty ? 0 : min(index, slides.count - 1)
        ZStack {
            if slides.isEmpty {
                RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous).fill(Theme.surface)
            } else {
                HeroSlideView(slide: slides[i]).id(slides[i].id).transition(.opacity)
            }
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous).strokeBorder(Theme.hair2, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
        .overlay(alignment: .bottomTrailing) {
            if slides.count > 1 {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        ForEach(slides.indices, id: \.self) { n in
                            Capsule().fill(n == i ? Color.white : Color.white.opacity(0.3))
                                .frame(width: n == i ? 18 : 6, height: 6)
                                .onTapGesture { withAnimation(.easeInOut(duration: 0.35)) { index = n } }
                        }
                    }
                    Button { step(-1) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(RoundButtonStyle(size: 30, fill: Color.black.opacity(0.35))).help("Previous")
                    Button { step(1) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(RoundButtonStyle(size: 30, fill: Color.black.opacity(0.35))).help("Next")
                }
                .padding(.horizontal, 20).padding(.bottom, 14)
            }
        }
        .onHover { hover = $0 }
        .task(id: slides.map(\.id).joined()) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(9))
                if !hover && slides.count > 1 { withAnimation(.easeInOut(duration: 0.6)) { index = (index + 1) % slides.count } }
            }
        }
    }

    private func step(_ d: Int) {
        guard !slides.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.35)) { index = (index + d + slides.count) % slides.count }
    }
}

private struct HeroSlideView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let slide: HeroSlide

    var body: some View {
        let item = slide.item
        let d = item.discovery
        let owned = HomeFeed.shared.inLibrary(item, app.library)
        let busy = HomeFeed.shared.resolving == item.id
        ZStack(alignment: .leading) {
            Theme.surface
            // Wide banner art when AniList has it, else the cover blurred across the whole slide.
            if let banner = d?.bannerURL {
                // Color.clear takes the slide's size; the art fills it and is clipped, so a wide banner
                // can never widen the page (it pushed the sidebar off-screen).
                Color.clear.overlay { RemoteImage(banner).opacity(0.85) }.clipped()
            } else {
                Color.clear.overlay { RemoteImage(item.coverURL).blur(radius: 40, opaque: true).opacity(0.6) }.clipped()
            }
            LinearGradient(stops: [.init(color: Theme.canvas.opacity(0.96), location: 0),
                                   .init(color: Theme.canvas.opacity(0.82), location: 0.42),
                                   .init(color: Theme.canvas.opacity(0.25), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, Theme.canvas.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            HStack(alignment: .center, spacing: 36) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(slide.eyebrow.uppercased()).font(Theme.Font.label).tracking(0.8)
                        .foregroundStyle(slide.entry != nil ? Theme.accent : Theme.ink2)
                    Text(item.title).font(Theme.Font.title).lineLimit(2).minimumScaleFactor(0.8).padding(.top, 6)
                    Text(factLine).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink2).lineLimit(1).padding(.top, 8)
                    if let text = description {
                        Text(text).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(3)
                            .frame(maxWidth: 520, alignment: .leading).padding(.top, 12)
                    }
                    if let p = slide.entry?.progress, !p.isFinished, p.pageCount > 0 {
                        ProgressLine(p.fraction).frame(width: 220).padding(.top, 14)
                    }
                    HStack(spacing: 10) {
                        Button { primary() } label: {
                            HStack(spacing: 8) {
                                if busy { ProgressView().controlSize(.small) } else { Image(systemName: "book.fill") }
                                Text(primaryTitle)
                            }
                        }
                        .buttonStyle(CapsuleButtonStyle(primary: true, height: 40, padding: 22))
                        Button { FeedActions.open(item, app: app, nav: nav) } label: { Label("Details", systemImage: "info.circle") }
                            .buttonStyle(CapsuleButtonStyle(height: 40, padding: 18))
                        Button { FeedActions.follow(item, app: app, nav: nav) } label: {
                            Image(systemName: owned ? "checkmark" : "plus").font(.system(size: 15, weight: .semibold))
                        }
                        .buttonStyle(RoundButtonStyle(size: 40, fill: Theme.surface3))
                        .help(owned ? "In your library" : "Follow")
                        .accessibilityLabel(owned ? "In your library" : "Follow")
                    }
                    .padding(.top, 22)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                RemoteImage(item.coverURL)
                    .frame(width: 180, height: 270)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.coverRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.coverRadius, style: .continuous).strokeBorder(Theme.hair2, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 12)
                    .overlay(alignment: .bottomLeading) { KindBadge(item.kind) }
                    .onTapGesture { FeedActions.open(item, app: app, nav: nav) }
            }
            .padding(.horizontal, 44).padding(.bottom, 18)
        }
        .contentShape(Rectangle())
        .rightClickMenu { FeedActions.menu(item, app: app, nav: nav) }
    }

    private var primaryTitle: String {
        if let p = slide.entry?.progress { return p.isFinished ? "Next Chapter" : "Continue" }
        return "Read Now"
    }

    private func primary() {
        if let e = slide.entry, let p = e.progress {
            if p.isFinished { nav.read(e.series) } else { nav.read(e.series, chapterID: p.chapterID, page: p.page) }
        } else {
            FeedActions.read(slide.item, app: app, nav: nav)
        }
    }

    private var factLine: String {
        if let e = slide.entry, let p = e.progress {
            let ch = p.chapterNumber.map { "Chapter \(Fmt.number($0))" } ?? "Reading"
            return p.isFinished ? "\(ch) finished, next one is ready" : "\(ch), \(p.positionLabel)"
        }
        guard let d = slide.item.discovery else {
            let source = app.sourceName(slide.item.series?.sources.first?.sourceID)
            return [slide.item.meta, source.isEmpty ? "" : "on \(source)"].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        var parts = Array(d.genres.prefix(3))
        if let s = d.score { parts.append("\(s)% on AniList") }
        if let c = d.chapters { parts.append("\(c) chapter\(c == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }

    private var description: String? {
        if let s = slide.item.discovery?.summary { return s.replacingOccurrences(of: "\n", with: " ") }
        if let e = slide.entry, let d = app.cachedChapters(e.id)?.details.compactMap(\.description).first { return d }
        return nil
    }
}

// MARK: Full pages (See All, genres, Because you read)

struct FeedPageView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let page: FeedPage

    var body: some View {
        mainPage
    }

    @ViewBuilder private var mainPage: some View {
        let feed = HomeFeed.shared
        let items = feed.pageItems(page, app: app)
        let state = feed.pageState(page)
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                BackButton().padding(.bottom, 24)
                HStack(alignment: .center, spacing: 14) {
                    if case .genre(let g) = page, let genre = DiscoveryGenre.named(g) {
                        Image(systemName: genre.icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: genre.color)))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(Theme.Font.title)
                        Text(feed.pageNote(page, app: app) + (items.isEmpty ? "" : ", \(items.count) titles"))
                            .font(Theme.Font.body).foregroundStyle(Theme.ink3)
                    }
                }
                .padding(.bottom, 28)
                if items.isEmpty {
                    if state == .failed {
                        EmptyMessage(icon: "wifi.exclamationmark", title: "Couldn't load this list",
                                     message: "AniList didn't answer. It allows about 30 requests a minute, so wait a moment and try again.",
                                     action: "Try Again") { Task { await feed.retryPage(page) } }
                    } else if state == .loaded {
                        EmptyMessage(icon: "square.stack", title: "Nothing here yet", message: "This list is empty right now.")
                    } else {
                        grid { ForEach(0..<18, id: \.self) { _ in SkeletonCard() } }
                    }
                } else {
                    grid { ForEach(items) { FeedCard(item: $0) } }
                }
            }
        }
        .task { await feed.loadPage(page) }
    }

    private var title: String {
        if case .because(let id) = page, let rec = HomeFeed.shared.recommendations.first(where: { $0.seedID == id }) {
            return "Because You Read \(rec.seedTitle)"
        }
        return page.title
    }

    private func grid<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.coverWidth, maximum: Metrics.coverWidth), spacing: Metrics.rowGap, alignment: .top)],
                  alignment: .leading, spacing: 28, content: content)
    }
}
