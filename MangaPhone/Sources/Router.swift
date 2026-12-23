import SwiftUI
import MangaCore
import MangaKit

enum AppTab: String, CaseIterable, Hashable {
    /// `downloads` is iPad only: a sidebar item under Library (like the Mac sidebar), never in the tab bar.
    case home, updates, library, downloads, search

    var title: String {
        switch self {
        case .home: "Home"; case .updates: "Updates"; case .library: "Library"; case .downloads: "Downloads"; case .search: "Search"
        }
    }
    var icon: String {
        switch self {
        case .home: "house.fill"; case .updates: "bell.fill"; case .library: "books.vertical.fill"
        case .downloads: "arrow.down.circle.fill"; case .search: "magnifyingglass"
        }
    }
}

/// A pushed series page. `zoomID` names the cover it grew out of (for the zoom transition);
/// it includes where the cover sits ("home.hero.one piece"), since one series can show up in several rows.
struct SeriesRoute: Hashable {
    let series: SeriesMatch
    var zoomID: String?
    /// Set for a full Home list (See All, a genre, Because You Read) instead of a series page.
    var page: FeedPage? = nil

    static func feed(_ page: FeedPage) -> SeriesRoute {
        SeriesRoute(series: SeriesMatch(id: "feed:\(page)", title: page.title, sources: []), zoomID: nil, page: page)
    }

}

/// What the reader opens with.
struct ReaderRequest: Identifiable {
    let id = UUID()
    let series: SeriesMatch
    let chapters: [MergedChapter]
    let start: MergedChapter
    let page: Int
    /// Source the user was reading this chapter on, so a resumed page shows the same image.
    let source: SourceID?
    /// Cached pages when restoring an interrupted session, so the chapter appears without waiting on the network.
    var initialPages: [Page] = []
}

/// Tabs, per-tab navigation paths and the full-screen reader.
@MainActor @Observable
final class Router {
    var tab: AppTab = .home
    var paths: [AppTab: [SeriesRoute]] = [:]
    var reader: ReaderRequest?
    /// Series id being opened from a Continue/Read button (shows a spinner on that button).
    var opening: String?
    /// A title Home couldn't find on any source; the Search tab picks it up and searches for it.
    var pendingSearch: String?

    init() {
        // Restore the active chapter if iOS terminated the app in the background while reading.
        if let saved = ActiveReaderSession.load() {
            reader = ReaderRequest(series: saved.series, chapters: saved.chapters, start: saved.chapter,
                                   page: saved.page, source: saved.source, initialPages: saved.pages)
        }
    }

    func closeReader() {
        ActiveReaderSession.clear()
        reader = nil
    }

    func path(_ tab: AppTab) -> Binding<[SeriesRoute]> {
        Binding(get: { self.paths[tab] ?? [] }, set: { self.paths[tab] = $0 })
    }

    func show(_ series: SeriesMatch, in tab: AppTab? = nil, zoom: String? = nil) {
        let t = tab ?? self.tab
        self.tab = t
        paths[t, default: []].append(SeriesRoute(series: series, zoomID: zoom))
    }

    func showPage(_ page: FeedPage) {
        paths[tab, default: []].append(.feed(page))
    }

    func resetAll() {
        closeReader()
        paths = [:]
        tab = .home
    }

    func search(_ title: String) {
        pendingSearch = title
        tab = .search
    }

    func read(_ series: SeriesMatch, list: MergedChapterList, chapter: MergedChapter, page: Int = 0, app: AppModel? = nil) {
        var source: SourceID?
        if let p = app?.library.entry(list.series.id)?.progress, p.chapterID == chapter.id, page > 0 { source = p.sourceID }
        ActiveReaderSession.save(ActiveReaderSession(series: list.series, chapters: list.chapters, chapter: chapter, page: page, source: source))
        reader = ReaderRequest(series: list.series, chapters: list.chapters, start: chapter, page: page, source: source)
    }

    /// Opens a downloaded chapter. Works without a connection: the chapter list comes from the cache
    /// or, failing that, from the other downloaded chapters of the series.
    func readDownloaded(_ d: DownloadedChapter, app: AppModel) {
        let entry = app.library.entry(d.seriesID)
        let series = entry?.series ?? SeriesMatch(id: d.seriesID, title: d.seriesTitle, sources: [])
        let chapters = app.cachedChapters(d.seriesID)?.chapters ?? app.downloads.chapters(for: d.seriesID).map(\.chapter)
        let page: Int = {
            if let p = entry?.progress, p.chapterID == d.chapter.id, !p.isFinished { return p.page }
            return 0
        }()
        ActiveReaderSession.save(ActiveReaderSession(series: series, chapters: chapters, chapter: d.chapter, page: page, source: nil))
        reader = ReaderRequest(series: series, chapters: chapters, start: d.chapter, page: page, source: nil)
    }

    /// Opens the reader where the user left off (or the next chapter), loading the chapter list first.
    func resume(_ series: SeriesMatch, app: AppModel) async {
        opening = series.id
        defer { opening = nil }
        let list = await app.chapters(for: series)
        guard let next = app.nextChapter(in: list) else { show(series); return }
        read(series, list: list, chapter: next.chapter, page: next.page, app: app)
    }
}

// MARK: - Zoom transitions

extension EnvironmentValues {
    @Entry var zoomNamespace: Namespace.ID? = nil
}

private struct ZoomSource: ViewModifier {
    let id: String?
    @Environment(\.zoomNamespace) private var ns
    func body(content: Content) -> some View {
        if let ns, let id { content.matchedTransitionSource(id: id, in: ns) } else { content }
    }
}

private struct ZoomDestination: ViewModifier {
    let id: String?
    @Environment(\.zoomNamespace) private var ns
    func body(content: Content) -> some View {
        if let ns, let id { content.navigationTransition(.zoom(sourceID: id, in: ns)) } else { content }
    }
}

extension View {
    /// Marks the view a series page zooms out of.
    func zoomSource(_ id: String?) -> some View { modifier(ZoomSource(id: id)) }
    func zoomDestination(_ id: String?) -> some View { modifier(ZoomDestination(id: id)) }
}
