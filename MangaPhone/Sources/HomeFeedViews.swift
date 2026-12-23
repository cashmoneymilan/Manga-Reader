import SwiftUI
import MangaCore
import MangaKit

// MARK: Opening feed items

/// Series open straight away; AniList titles are found on the sources first. When no source has one,
/// the Search tab opens with its title so the tap is never a dead end.
@MainActor enum FeedActions {
    static func open(_ item: FeedItem, app: AppModel, router: Router, zoom: String? = nil) {
        Task {
            if let s = await HomeFeed.shared.resolve(item, app: app) { router.show(s, zoom: item.discovery == nil ? zoom : nil) }
            else { router.search(item.title) }
        }
    }

    static func follow(_ item: FeedItem, app: AppModel, router: Router) {
        Task {
            guard let s = await HomeFeed.shared.resolve(item, app: app) else { router.search(item.title); return }
            Actions.toggleFollow(s, app: app)
        }
    }
}

private struct FeedMenu: ViewModifier {
    let item: FeedItem
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    func body(content: Content) -> some View {
        if let s = item.series {
            content.seriesMenu(s)
        } else {
            content.contextMenu {
                let owned = HomeFeed.shared.inLibrary(item, app.library)
                Button("Open", systemImage: "rectangle.stack") { FeedActions.open(item, app: app, router: router) }
                Button(owned ? "Unfollow" : "Follow", systemImage: owned ? "minus.circle" : "plus.circle") {
                    FeedActions.follow(item, app: app, router: router)
                }
                Button("Search All Sources", systemImage: "magnifyingglass") { router.search(item.title) }
            }
        }
    }
}

extension View {
    func feedMenu(_ item: FeedItem) -> some View { modifier(FeedMenu(item: item)) }
}

// MARK: Tiles

/// Cover tile for discovery rows: kind tag, "in your library" tick, spinner while it's looked up.
struct FeedTile: View {
    @Environment(AppModel.self) private var app
    let item: FeedItem
    var width: TileWidth = .row
    var zoomID: String?
    @Environment(\.wideLayout) private var wide

    var body: some View {
        let feed = HomeFeed.shared
        let owned = feed.inLibrary(item, app.library)
        let busy = feed.resolving == item.id
        VStack(alignment: .leading, spacing: 0) {
            CoverView(item.coverURL)
                .overlay(alignment: .bottomLeading) { KindBadge(item.kind).scaleEffect(0.9, anchor: .bottomLeading) }
                .overlay(alignment: .topTrailing) { if owned { LibraryTick().padding(6) } }
                .overlay {
                    if busy {
                        RoundedRectangle(cornerRadius: Theme.coverRadius, style: .continuous).fill(.black.opacity(0.55))
                            .overlay {
                                VStack(spacing: 6) {
                                    ProgressView().tint(.white)
                                    Text("Finding it").font(Theme.Font.meta).foregroundStyle(.white)
                                }
                            }
                    }
                }
                .zoomSource(zoomID)
            Text(item.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(1).padding(.top, 8)
            if !item.meta.isEmpty {
                Text(item.meta).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
            }
        }
        .frame(width: width.points(wide: wide))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(owned ? "In your library" : "")
    }
}

struct LibraryTick: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(Theme.accent))
            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            .accessibilityLabel("In your library")
    }
}

/// Heading (one line, truncates) with a grey source note under it and See All.
struct FeedHeader: View {
    let title: String
    var note: String?
    var onSeeAll: (() -> Void)?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Font.section).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
                if let note {
                    Text(note).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let onSeeAll {
                Button("See All", action: onSeeAll).font(Theme.Font.body).foregroundStyle(Theme.accent).frame(minHeight: 44)
            }
        }
        .sidePadding(20)
    }
}

// MARK: Rows

/// A scrolling row of feed tiles. Grey tiles while loading; hides itself when empty or failed.
struct FeedRow: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    let title: String
    var note: String?
    let items: [FeedItem]
    var loading = false
    var page: FeedPage?
    var zone: String = "feed"

    var body: some View {
        if !items.isEmpty || loading {
            VStack(alignment: .leading, spacing: 12) {
                FeedHeader(title: title, note: note, onSeeAll: page == nil || items.isEmpty ? nil : { router.showPage(page!) })
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        if items.isEmpty {
                            ForEach(0..<4, id: \.self) { _ in SkeletonTile() }
                        } else {
                            ForEach(items) { item in
                                let zoom = "home.\(zone).\(item.id)"
                                Button { FeedActions.open(item, app: app, router: router, zoom: zoom) } label: {
                                    FeedTile(item: item, zoomID: item.discovery == nil ? zoom : nil)
                                }
                                .buttonStyle(PressableStyle())
                                .feedMenu(item)
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .sideMargins(20)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .scrollDisabled(items.isEmpty)
            }
        }
    }
}

/// Chart list (rank, cover, title, rating), three rows tall, paging sideways.
struct RankedRow: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    let title: String
    var note: String?
    let items: [FeedItem]
    var loading = false
    var page: FeedPage?

    var body: some View {
        if !items.isEmpty || loading {
            VStack(alignment: .leading, spacing: 12) {
                FeedHeader(title: title, note: note, onSeeAll: page == nil || items.isEmpty ? nil : { router.showPage(page!) })
                ScrollView(.horizontal) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(84), spacing: 0), count: 3), spacing: 16) {
                        if items.isEmpty {
                            ForEach(0..<6, id: \.self) { _ in
                                HStack(spacing: 12) {
                                    RoundedRectangle(cornerRadius: 7).fill(Theme.surface2).frame(width: 48, height: 72)
                                    RoundedRectangle(cornerRadius: 6).fill(Theme.surface2).frame(width: 150, height: 12)
                                    Spacer()
                                }
                                .padding(.leading, 30)
                                .frame(width: 310, height: 84).shimmer()
                            }
                        } else {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                Button { FeedActions.open(item, app: app, router: router) } label: {
                                    RankedCell(rank: i + 1, item: item, divider: i % 3 != 2)
                                }
                                .buttonStyle(.plain)
                                .feedMenu(item)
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
}

private struct RankedCell: View {
    @Environment(AppModel.self) private var app
    let rank: Int
    let item: FeedItem
    let divider: Bool

    var body: some View {
        let owned = HomeFeed.shared.inLibrary(item, app.library)
        let busy = HomeFeed.shared.resolving == item.id
        HStack(spacing: 12) {
            Text("\(rank)").font(Theme.Font.section).monospacedDigit().foregroundStyle(Theme.ink3).frame(width: 26, alignment: .trailing)
            RemoteImage(item.coverURL)
                .frame(width: 48, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
                .overlay { if busy { RoundedRectangle(cornerRadius: 7).fill(.black.opacity(0.55)).overlay { ProgressView().tint(.white) } } }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                Text(item.meta).font(Theme.Font.meta).foregroundStyle(Theme.ink2).lineLimit(1)
                if owned {
                    Label("In your library", systemImage: "checkmark.circle.fill").font(Theme.Font.meta).foregroundStyle(Theme.accent)
                } else if let g = item.discovery?.genres.prefix(2).joined(separator: ", "), !g.isEmpty {
                    Text(g).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: 310, height: 84)
        .overlay(alignment: .bottom) { if divider { Rectangle().fill(Theme.hair).frame(height: 0.5).padding(.leading, 98) } }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Number \(rank), \(item.title)")
    }
}

// MARK: Genres

/// Two rows of coloured genre tiles with real covers fanned on the right.
struct GenreStrip: View {
    @Environment(Router.self) private var router
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FeedHeader(title: "Browse by Genre", note: "Most read on AniList")
            ScrollView(.horizontal) {
                LazyHGrid(rows: [GridItem(.fixed(88), spacing: 12), GridItem(.fixed(88), spacing: 12)], spacing: 12) {
                    ForEach(DiscoveryGenre.all) { g in
                        Button { router.showPage(.genre(g.name)) } label: { GenreTile(genre: g) }
                            .buttonStyle(PressableStyle())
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

struct GenreTile: View {
    let genre: DiscoveryGenre
    var body: some View {
        let covers = HomeFeed.shared.genreCovers[genre.name] ?? []
        let base = Color(hex: genre.color)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [base.opacity(0.95), base.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
            ZStack {
                ForEach(Array(covers.prefix(3).enumerated().reversed()), id: \.offset) { i, url in
                    RemoteImage(url)
                        .frame(width: 48, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 5, y: 3)
                        .rotationEffect(.degrees(Double(i) * 9 - 4))
                        .offset(x: CGFloat(i) * 20, y: CGFloat(i) * 3)
                }
            }
            .frame(width: 100, height: 88, alignment: .leading)
            .offset(x: 92, y: 12)
            VStack(alignment: .leading) {
                Image(systemName: genre.icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                Spacer(minLength: 0)
                Text(genre.displayName).font(Theme.Font.bodyStrong).foregroundStyle(.white).lineLimit(2)
                    .frame(maxWidth: 96, alignment: .leading)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            }
            .padding(12)
        }
        .frame(width: 180, height: 88)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(genre.displayName)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: Full pages

/// See All, a genre, Because You Read: a three-column grid.
struct FeedPageView: View {
    @Environment(\.wideLayout) private var wide
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    let page: FeedPage

    var body: some View {
        mainPage
    }

    @ViewBuilder private var mainPage: some View {
        let feed = HomeFeed.shared
        let items = feed.pageItems(page, app: app)
        let state = feed.pageState(page)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    if case .genre(let g) = page, let genre = DiscoveryGenre.named(g) {
                        Image(systemName: genre.icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(hex: genre.color)))
                    }
                    Text(feed.pageNote(page, app: app) + (items.isEmpty ? "" : ", \(items.count) titles"))
                        .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if items.isEmpty {
                    if state == .failed {
                        FailedCard(text: "AniList didn't answer. Try again in a moment.") { Task { await feed.retryPage(page) } }
                    } else if state == .loaded {
                        Text("Nothing here right now.").font(Theme.Font.body).foregroundStyle(Theme.ink3)
                    } else {
                        grid { ForEach(0..<12, id: \.self) { _ in SkeletonTile(width: nil) } }
                    }
                } else {
                    grid {
                        ForEach(items) { item in
                            Button { FeedActions.open(item, app: app, router: router) } label: { FeedTile(item: item, width: nil) }
                                .buttonStyle(PressableStyle())
                                .feedMenu(item)
                        }
                    }
                }
            }
            .sidePadding(20)
            .padding(.bottom, 24)
        }
        .fullBleed()
        .scrollIndicators(.hidden)
        .background(Theme.canvas)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .task { await feed.loadPage(page) }
    }

    private var title: String {
        if case .because(let id) = page, let rec = HomeFeed.shared.recommendations.first(where: { $0.seedID == id }) {
            return "Like \(rec.seedTitle)"
        }
        return page.title
    }

    private func grid<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: PadLayout.coverColumns(wide: wide), spacing: 20, content: content)
    }
}
