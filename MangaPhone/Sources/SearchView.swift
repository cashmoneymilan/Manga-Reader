import SwiftUI
import MangaCore
import MangaKit

@MainActor @Observable
final class SearchModel {
    var query = ""
    var report: SearchReport?
    var loading = false
    /// Kind filter pill (nil = All).
    var kind: MediaKind?
    /// Authors/status/count from the first source, fetched for visible rows.
    var facts: [String: String] = [:]
    var recents: [String] = []
    @ObservationIgnored private let recentsKey = "recentSearches"

    func attach(_ app: AppModel) {
        guard recents.isEmpty else { return }
        recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
    }
    @ObservationIgnored private var factTasks: Set<String> = []

    func run(_ app: AppModel) async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { report = nil; loading = false; return }
        loading = true
        let r = await app.search(q)
        guard !Task.isCancelled, q == query.trimmingCharacters(in: .whitespaces) else { return }
        report = r
        loading = false
        if let k = kind, !r.matches.contains(where: { $0.kind == k }) { kind = nil }
    }

    var matches: [SeriesMatch] {
        guard let report else { return [] }
        let shown = report.matches   // AppModel.search keeps each section to its own titles
        guard let kind else { return shown }
        return shown.filter { $0.kind == kind }
    }

    func remember(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return }
        recents.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        recents.insert(q, at: 0)
        recents = Array(recents.prefix(8))
        UserDefaults.standard.set(recents, forKey: recentsKey)
    }

    func clearRecents() {
        recents = []
        UserDefaults.standard.removeObject(forKey: recentsKey)
    }

    /// "Eiichiro Oda, Publishing, 1197" from what we know, fetching the first source's details if needed.
    func loadFacts(_ s: SeriesMatch, app: AppModel) async {
        if facts[s.id] != nil || factTasks.contains(s.id) { return }
        if let list = app.cachedChapters(s.id) { facts[s.id] = Self.facts(list.details, count: list.chapters.count); return }
        guard let first = s.sources.first,
              let source = app.aggregator.sources.first(where: { $0.id == first.sourceID }) else { return }
        factTasks.insert(s.id)
        if let d = try? await source.details(first) {
            facts[s.id] = Self.facts([d], count: d.chapters.last?.number.map { Int($0) } ?? d.chapters.count)
        }
        factTasks.remove(s.id)
    }

    static func facts(_ details: [MangaDetails], count: Int) -> String {
        var parts: [String] = []
        if let a = details.first(where: { !$0.authors.isEmpty })?.authors.prefix(2) { parts.append(a.joined(separator: ", ")) }
        if let s = details.first(where: { $0.status != .unknown })?.status.label, !s.isEmpty { parts.append(s) }
        if count > 0 { parts.append("\(count)") }
        return parts.joined(separator: ", ")
    }
}

struct SearchView: View {
    @Environment(\.wideLayout) private var wide
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @State private var model = SearchModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(.bottom, 24)
        }
        .fullBleed()
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(Theme.canvas)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Titles on every source")
        .searchSuggestions {
            if model.query.isEmpty {
                ForEach(model.recents.prefix(5), id: \.self) { r in
                    Label(r, systemImage: "clock.arrow.circlepath").searchCompletion(r)
                }
            } else {
                // Titles already in the library that start like the query.
                ForEach(librarySuggestions, id: \.self) { t in
                    Label(t, systemImage: "books.vertical").searchCompletion(t)
                }
            }
        }
        .onSubmit(of: .search) { model.remember(model.query) }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onAppear { model.attach(app) }
        .task(id: model.query) {
            let q = model.query.trimmingCharacters(in: .whitespaces)
            if q.count < 2 { model.report = nil; model.loading = false; return }
            model.loading = true
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await model.run(app)
        }
        .onAppear { takePendingSearch() }
        .onChange(of: router.pendingSearch) { _, _ in takePendingSearch() }
        #if DEBUG
        .onAppear {
            if model.query.isEmpty, let q = UserDefaults.standard.string(forKey: "searchQuery") { model.query = q }
        }
        #endif
    }

    /// Home sends titles it couldn't find on a source here.
    private func takePendingSearch() {
        guard let q = router.pendingSearch else { return }
        router.pendingSearch = nil
        model.query = q
    }

    private var librarySuggestions: [String] {
        let q = model.query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        return app.library.followed.map(\.series.title)
            .filter { $0.localizedCaseInsensitiveContains(q) && $0.caseInsensitiveCompare(q) != .orderedSame }
            .prefix(4).map { $0 }
    }

    @ViewBuilder private var content: some View {
        let q = model.query.trimmingCharacters(in: .whitespaces)
        if q.count < 2 {
            idle
        } else if let report = model.report, !(model.loading && report.query != q) {
            if !report.failures.isEmpty {
                NoticeBar(sourceFailureText(report.failures, total: app.aggregator.sources.count, app: app), action: "Try Again") {
                    Task { await model.run(app) }
                }
                .readableWidth()
                .sidePadding(16).padding(.top, 8).padding(.bottom, 4)
            }
            if report.matches.isEmpty {
                EmptyState(icon: "text.magnifyingglass", title: "No results for \u{201C}\(report.query)\u{201D}",
                           message: "None of the sources have a series with that name. Check the spelling or try the original Japanese title.")
                    .padding(.top, 60)
            } else {
                let kinds = MediaKind.present(in: report.matches)
                if kinds.count > 1 { kindPills(kinds) }
                let matches = model.matches
                Text(matches.count == 1 ? "1 series" : "\(min(matches.count, 40)) series")
                    .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                    .sidePadding(20).padding(.top, 8)
                // A wide iPad lays results out in columns (each row keeps its own 20 pt margins).
                resultsStack {
                    ForEach(matches.prefix(40)) { s in
                        let zoom = "search.\(s.id)"
                        Button {
                            model.remember(report.query)
                            router.show(s, in: .search, zoom: zoom)
                        } label: {
                            ResultRow(series: s, facts: model.facts[s.id], zoomID: zoom)
                        }
                        .buttonStyle(.plain)
                        .seriesMenu(s)
                        .task { await model.loadFacts(s, app: app) }
                    }
                }
                .padding(.top, 4)
            }
        } else {
            if wide {
                resultsStack { ForEach(0..<8, id: \.self) { i in SkeletonResultRow(width: i % 2 == 0 ? 150 : 180) } }
                    .padding(.top, 8)
            } else {
                ForEach(0..<5, id: \.self) { i in SkeletonResultRow(width: i % 2 == 0 ? 150 : 180) }
                    .padding(.top, 8)
            }
        }
    }

    /// One column on a phone; side-by-side columns of result rows on a wide iPad.
    @ViewBuilder private func resultsStack<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if wide {
            // The grid keeps clear of the sidebar once; the rows inside it only add their own 20 pt.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 0, alignment: .top)], spacing: 0, content: content)
                .environment(\.sideInsets, EdgeInsets())
                .sidePadding(0)
        } else {
            LazyVStack(spacing: 0, content: content)
        }
    }

    /// All / Manga / Light Novels / ... (only when the results hold more than one kind).
    private func kindPills(_ kinds: [MediaKind]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach([MediaKind?.none] + kinds.map { Optional($0) }, id: \.self) { k in
                    let on = model.kind == k
                    Button { Haptics.tap(); model.kind = k } label: {
                        Text(k?.shelfLabel ?? "All")
                            .font(Theme.Font.meta).fontWeight(.semibold)
                            .foregroundStyle(on ? Theme.ink : Theme.ink2)
                            .padding(.horizontal, 14).frame(height: 32)
                            .background(Capsule().fill(on ? Theme.selection : Theme.surface2))
                            .overlay(Capsule().strokeBorder(on ? Theme.accent.opacity(0.5) : .clear, lineWidth: 0.5))
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .sidePadding(20)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 4)
    }

    /// Before typing: recent searches, then what's popular, so the tab is never blank.
    @ViewBuilder private var idle: some View {
        if !model.recents.isEmpty {
            HStack {
                Text("Recent").font(Theme.Font.section).foregroundStyle(Theme.ink)
                Spacer()
                Button("Clear") { withAnimation { model.clearRecents() } }
                    .font(Theme.Font.body).foregroundStyle(Theme.accent).frame(minHeight: 44)
            }
            .readableWidth()
            .sidePadding(20).padding(.top, 8)
            VStack(spacing: 0) {
                ForEach(model.recents, id: \.self) { r in
                    Button { model.query = r } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.ink3)
                            Text(r).font(Theme.Font.body).foregroundStyle(Theme.ink)
                            Spacer()
                            Image(systemName: "arrow.up.left").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                        }
                        .readableWidth()
                        .sidePadding(20)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search for \(r)")
                }
            }
        } else {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 22)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Every source at once").font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink)
                    Text("Every manga and light-novel source is searched together.")
                        .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .readableWidth()
            .sidePadding(20).padding(.top, 8)
        }
        if !app.trending.isEmpty {
            Text("Popular This Week").font(Theme.Font.section).foregroundStyle(Theme.ink)
                .sidePadding(20).padding(.top, 24).padding(.bottom, 12)
            LazyVGrid(columns: PadLayout.coverColumns(wide: wide), spacing: 20) {
                ForEach(app.trending.prefix(18)) { s in
                    let series = app.library.entry(s.id)?.series ?? s
                    let zoom = "search.popular.\(s.id)"
                    Button { router.show(series, in: .search, zoom: zoom) } label: {
                        CoverTile(title: series.title, cover: series.coverURL, width: nil, zoomID: zoom)
                    }
                    .buttonStyle(PressableStyle())
                    .seriesMenu(series)
                }
            }
            .sidePadding(20)
        }
    }
}

struct ResultRow: View {
    @Environment(AppModel.self) private var app
    let series: SeriesMatch
    let facts: String?
    var zoomID: String? = nil

    var body: some View {
        HStack(spacing: 16) {
            RemoteImage(series.coverURL)
                .frame(width: 64, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
                .zoomSource(zoomID)
            VStack(alignment: .leading, spacing: 2) {
                Text(series.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(2)
                if series.kind != .manga {
                    Text(series.kind.label).font(Theme.Font.label).foregroundStyle(Theme.accent)
                }
                Text(facts ?? (series.sources.count == 1 ? "On 1 source" : "On \(series.sources.count) sources"))
                    .font(Theme.Font.meta).foregroundStyle(Theme.ink2).lineLimit(1)
                    .padding(.bottom, 6)
                HStack(spacing: 8) {
                    ForEach(series.sources.prefix(2), id: \.sourceID) { s in
                        SourceChip(app.sourceName(s.sourceID), compact: true)
                    }
                    if series.sources.count > 2 {
                        Text("+\(series.sources.count - 2)")
                            .font(Theme.Font.meta).foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 10).frame(height: 24)
                            .background(Capsule().fill(Theme.surface2))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .sidePadding(20)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct SkeletonResultRow: View {
    var width: CGFloat = 150
    var body: some View {
        HStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 8).fill(Theme.surface2).frame(width: 64, height: 96)
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 7).fill(Theme.surface2).frame(width: width, height: 14)
                RoundedRectangle(cornerRadius: 6).fill(Theme.surface).frame(width: 100, height: 11)
            }
            Spacer()
        }
        .sidePadding(20).padding(.vertical, 12)
        .accessibilityHidden(true)
    }
}
