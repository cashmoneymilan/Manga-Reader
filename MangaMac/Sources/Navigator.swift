import SwiftUI
import Observation
import MangaCore
import MangaKit

enum Section: String, CaseIterable, Identifiable {
    case search = "Search", home = "Home", updates = "Updates", library = "Library", downloads = "Downloads"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .search: "magnifyingglass"
        case .home: "house"
        case .updates: "bell"
        case .library: "books.vertical"
        case .downloads: "arrow.down.to.line"
        }
    }
}

/// What the reader should open: a series, optionally a chapter and page (else AppModel.nextChapter).
struct ReaderRequest: Identifiable, Equatable {
    let id = UUID()
    let series: SeriesMatch
    var chapterID: String?
    var page: Int?
    static func == (a: ReaderRequest, b: ReaderRequest) -> Bool { a.id == b.id }
}

/// App navigation: sidebar section, a stack of series pages pushed over it, and the full-window reader.
@MainActor @Observable
final class Navigator {
    var section: Section = .home { didSet { path = []; feedPage = nil } }
    private(set) var path: [SeriesMatch] = []
    /// A Home list opened full page (See All, a genre, Because You Read). Series open over it.
    private(set) var feedPage: FeedPage?
    var reader: ReaderRequest?
    /// Bumped to focus the search field (⌘F).
    var focusSearch = 0
    let search = SearchState()

    var currentSeries: SeriesMatch? { path.last }

    /// Sidebar shrunk to a 60 pt icon rail (⌘\\). Remembered between launches.
    var sidebarCollapsed = UserDefaults.standard.bool(forKey: "sidebarCollapsed") {
        didSet { UserDefaults.standard.set(sidebarCollapsed, forKey: "sidebarCollapsed") }
    }
    var sidebarWidth: CGFloat { sidebarCollapsed ? Metrics.railWidth : Metrics.sidebarWidth }
    /// Where page content starts for the current sidebar width.
    var leading: CGFloat { sidebarWidth + Metrics.margin * 2 + 32 }

    func go(_ s: Section) { section = s }
    func open(_ series: SeriesMatch) { path.append(series) }
    func back() {
        if !path.isEmpty {
            _ = path.popLast()
        } else {
            feedPage = nil
        }
    }
    func openFeed(_ page: FeedPage) { path = []; feedPage = page }
    func resetAll() { path = []; feedPage = nil; reader = nil; section = .home }
    var canGoBack: Bool { !path.isEmpty || feedPage != nil }
    func read(_ series: SeriesMatch, chapterID: String? = nil, page: Int? = nil) {
        MenuPresenter.shared.dismiss()
        reader = ReaderRequest(series: series, chapterID: chapterID, page: page)
    }
    func closeReader() { reader = nil }
}

/// Search keeps its query and results while you open a series and come back.
@MainActor @Observable
final class SearchState {
    var query = ""
    var report: SearchReport?
    var loading = false
    /// Kind filter pill (nil = All).
    var kind: MediaKind?
    /// The chapter list of the top result (facts, description, per-source counts).
    var topList: MergedChapterList?
    @ObservationIgnored private var task: Task<Void, Never>?

    func run(_ app: AppModel, query raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        guard !q.isEmpty else { report = nil; loading = false; topList = nil; return }
        if report?.query == q, !loading { return }
        loading = true
        task = Task {
            let r = await app.search(q)
            guard !Task.isCancelled else { return }
            report = r
            loading = false
            if let k = kind, !r.matches.contains(where: { $0.kind == k }) { kind = nil }
            await loadTop(app)
        }
    }

    /// Results for the chosen kind.
    var matches: [SeriesMatch] {
        guard let report else { return [] }
        let shown = report.matches   // AppModel.search keeps each section to its own titles
        guard let kind else { return shown }
        return shown.filter { $0.kind == kind }
    }

    func setKind(_ k: MediaKind?, _ app: AppModel) {
        guard k != kind else { return }
        kind = k
        task?.cancel()
        task = Task { await loadTop(app) }
    }

    private func loadTop(_ app: AppModel) async {
        topList = nil
        guard let top = matches.first else { return }
        let list = await app.chapters(for: top)
        guard !Task.isCancelled else { return }
        topList = list
    }

    func retry(_ app: AppModel) {
        let q = query
        report = nil
        run(app, query: q)
    }
}
