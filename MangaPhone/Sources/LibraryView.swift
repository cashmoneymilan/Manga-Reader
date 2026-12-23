import SwiftUI
import MangaCore
import MangaKit

struct LibraryView: View {
    enum Segment: String, CaseIterable { case library = "Library", downloads = "Downloads" }

    @Environment(AppModel.self) private var app
    @State private var segment: Segment = .library

    var body: some View {
        Group {
            switch segment {
            case .library: LibraryGrid(segment: $segment)
            case .downloads: DownloadsList(segment: $segment)
            }
        }
        .background(Theme.canvas)
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.large)
        #if DEBUG
        .onAppear {
            guard !DebugHooks.librarySegmentApplied else { return }
            DebugHooks.librarySegmentApplied = true
            if UserDefaults.standard.string(forKey: "librarySegment") == "downloads" { segment = .downloads }
        }
        #endif
    }
}

private struct SegmentPicker: View {
    @Binding var segment: LibraryView.Segment
    var body: some View {
        Picker("Section", selection: $segment) {
            ForEach(LibraryView.Segment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
    }
}

// MARK: - Library grid

private struct LibraryGrid: View {
    @Environment(\.wideLayout) private var wide
    enum Filter: String, CaseIterable { case all = "All", following = "Following", reading = "Reading", downloaded = "Downloaded", new = "New" }
    enum Sort: String, CaseIterable {
        case recent = "Recently Read", title = "Title", new = "New Chapters"
        var icon: String {
            switch self { case .recent: "clock"; case .title: "textformat"; case .new: "sparkles" }
        }
    }

    @Binding var segment: LibraryView.Segment
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.sectionAccent) private var accent
    @State private var filter: Filter = .all
    /// Kind shelf (Manga, Light Novels, ...); nil = every kind. Pills show once the library holds two kinds.
    @State private var kind: MediaKind?
    @State private var query = ""
    @AppStorage("librarySort") private var sort: Sort = .recent

    private var all: [LibraryEntry] {
        app.library.entries.values.filter { $0.followed || $0.progress != nil || app.downloads.hasDownloads(for: $0.id) }
    }

    private func count(_ f: Filter) -> Int { all.filter { matches($0, f) }.count }

    private func matches(_ e: LibraryEntry, _ f: Filter) -> Bool {
        switch f {
        case .all: true
        case .following: e.followed
        case .reading: e.progress != nil
        case .downloaded: app.downloads.hasDownloads(for: e.id)
        case .new: e.newCount > 0
        }
    }

    private var entries: [LibraryEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let filtered = all.filter { matches($0, filter) && (kind == nil || $0.series.kind == kind)
            && (q.isEmpty || $0.series.title.localizedCaseInsensitiveContains(q)) }
        let byTitle: (LibraryEntry, LibraryEntry) -> Bool = {
            $0.series.title.localizedCaseInsensitiveCompare($1.series.title) == .orderedAscending
        }
        switch sort {
        case .title:
            return filtered.sorted(by: byTitle)
        case .recent:
            return filtered.sorted {
                let a = $0.progress?.updatedAt ?? .distantPast, b = $1.progress?.updatedAt ?? .distantPast
                if a != b { return a > b }
                if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
                return byTitle($0, $1)
            }
        case .new:
            return filtered.sorted {
                if $0.newCount != $1.newCount { return $0.newCount > $1.newCount }
                let a = $0.latestFoundAt ?? .distantPast, b = $1.latestFoundAt ?? .distantPast
                if a != b { return a > b }
                return byTitle($0, $1)
            }
        }
    }

    var body: some View {
        let items = entries
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // A wide iPad has Downloads in the sidebar instead.
                if !wide { SegmentPicker(segment: $segment).sidePadding(20) }
                filters
                if items.isEmpty {
                    emptyState.padding(.top, 50)
                } else {
                    Text(summary(items.count))
                        .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                        .sidePadding(20)
                    LazyVGrid(columns: PadLayout.coverColumns(wide: wide), spacing: 20) {
                        ForEach(items) { e in
                            let zoom = "library.\(e.id)"
                            Button { router.show(e.series, zoom: zoom) } label: {
                                CoverTile(title: e.series.title, cover: app.coverURL(for: e.series), meta: meta(e),
                                          badge: e.newCount, width: nil, zoomID: zoom)
                            }
                            .buttonStyle(PressableStyle())
                            .seriesMenu(e.series)
                        }
                    }
                    .sidePadding(20)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .fullBleed()
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search your library")
        .toolbar {
                ToolbarItem(placement: .principal) { AppModeToggle() }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort, \(sort.rawValue)")
            }
        }
        .refreshable { await app.checkUpdates() }
        .animation(.snappy(duration: 0.25), value: filter)
        .animation(.snappy(duration: 0.25), value: sort)
    }

    private func summary(_ n: Int) -> String {
        query.isEmpty ? "\(n) series, sorted by \(sort.rawValue.lowercased())" : "\(n) series matching \u{201C}\(query)\u{201D}"
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases, id: \.self) { f in
                    let n = count(f)
                    Button {
                        Haptics.tap()
                        filter = f
                    } label: {
                        HStack(spacing: 5) {
                            Text(f.rawValue)
                            Text("\(n)").monospacedDigit().foregroundStyle(filter == f ? Theme.ink2 : Theme.ink3)
                        }
                        .font(Theme.Font.meta).fontWeight(.semibold)
                        .foregroundStyle(filter == f ? Theme.ink : Theme.ink2)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Capsule().fill(filter == f ? accent.opacity(0.18) : Theme.surface2))
                        .overlay(Capsule().strokeBorder(filter == f ? accent.opacity(0.5) : .clear, lineWidth: 0.5))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(f.rawValue), \(n)")
                    .accessibilityAddTraits(filter == f ? .isSelected : [])
                }
                let kinds = MediaKind.present(in: all.map(\.series))
                if kinds.count > 1 {
                    Divider().frame(height: 20).overlay(Theme.hair2)
                    ForEach(kinds, id: \.self) { k in
                        let on = kind == k
                        Button { Haptics.tap(); kind = on ? nil : k } label: {
                            Text(k.shelfLabel)
                                .font(Theme.Font.meta).fontWeight(.semibold)
                                .foregroundStyle(on ? Theme.ink : Theme.ink2)
                                .padding(.horizontal, 14).frame(height: 32)
                                .background(Capsule().fill(on ? accent.opacity(0.18) : Theme.surface2))
                                .overlay(Capsule().strokeBorder(on ? accent.opacity(0.5) : .clear, lineWidth: 0.5))
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            .sidePadding(20)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private var emptyState: some View {
        if !query.isEmpty {
            EmptyState(icon: "magnifyingglass", title: "Nothing called \u{201C}\(query)\u{201D}",
                       message: "That isn't in your library yet. Search every source instead.",
                       action: "Search All Sources") { router.tab = .search }
        } else {
            switch filter {
            case .all, .following:
                EmptyState(icon: "books.vertical", title: filter == .all ? "Your library is empty" : "Not following anything yet",
                           message: "Follow a series or start reading one and it appears here.",
                           action: "Find a Series") { router.tab = .search }
            case .reading:
                EmptyState(icon: "book", title: "Nothing in progress", message: "Open any chapter and it shows up here.")
            case .downloaded:
                EmptyState(icon: "arrow.down.circle", title: "No downloaded series",
                           message: "Download chapters from a series page or long-press any cover to read offline.")
            case .new:
                EmptyState(icon: "checkmark.circle", title: "You're up to date",
                           message: app.checkingUpdates ? "Checking your series for new chapters…" : "No new chapters in the series you follow.")
            }
        }
    }

    private func meta(_ e: LibraryEntry) -> String {
        let saved = app.downloads.downloadedCount(for: e.id)
        if filter == .downloaded, saved > 0 {
            return saved == 1 ? "1 chapter offline" : "\(saved) chapters offline"
        }
        if let p = e.progress {
            let ch = p.chapterNumber.map { "Ch. \(MergedChapter.format($0))" } ?? p.chapterTitle
            return saved > 0 ? "\(ch) · \(saved) saved" : ch
        }
        if e.newCount > 0, let n = e.latest { return "New: Ch. \(MergedChapter.format(n))" }
        if saved > 0 { return saved == 1 ? "1 saved" : "\(saved) saved" }
        if let c = e.chapterCount, c > 0 { return "\(c) chapter\(c == 1 ? "" : "s")" }
        return "Following"
    }
}

// MARK: - Downloads

/// iPad sidebar item: the downloads list on its own page.
struct DownloadsView: View {
    var body: some View {
        DownloadsList()
            .background(Theme.canvas)
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.large)
    }
}

private struct DownloadsList: View {
    /// The Library/Downloads picker; nil on the iPad's own Downloads page.
    var segment: Binding<LibraryView.Segment>? = nil
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.sectionAccent) private var accent
    @State private var confirmDeleteAll = false

    var body: some View {
        let groups = app.downloads.bySeries
        let active = app.downloads.activeItems
        let failed = app.downloads.failedItems
        List {
            if let segment {
                SegmentPicker(segment: segment)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if !active.isEmpty {
                Section {
                    ForEach(active) { item in
                        HStack(spacing: 12) {
                            ProgressView().controlSize(.small)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.series.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                                Text(activeLabel(item)).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                                if case .downloading(let f) = item.state {
                                    ProgressLine(f)
                                }
                            }
                            Spacer(minLength: 8)
                            Button {
                                app.downloads.cancel(series: item.series.id, chapter: item.chapter.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3).font(.system(size: 18))
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Cancel download")
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(Theme.surface)
                    }
                } header: {
                    HStack {
                        Text(active.count == 1 ? "Downloading 1 chapter" : "Downloading \(active.count) chapters")
                            .font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink2)
                        Spacer()
                        Button("Cancel All") { app.downloads.cancelAll() }
                            .font(Theme.Font.meta).foregroundStyle(Theme.accent)
                    }
                    .textCase(nil)
                }
            }
            if !failed.isEmpty {
                Section {
                    ForEach(failed) { item in
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.orange).font(.system(size: 18))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.series.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                                Text("\(item.chapter.displayTitle) · Couldn't download").font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Button("Retry") {
                                app.downloads.retry(series: item.series.id, chapter: item.chapter.id)
                            }
                            .font(Theme.Font.meta).fontWeight(.semibold).foregroundStyle(Theme.accent)
                            .buttonStyle(.plain)
                        }
                        .frame(minHeight: 44)
                        .listRowBackground(Theme.surface)
                        .swipeActions {
                            Button("Dismiss", role: .destructive) {
                                app.downloads.dismissFailed(series: item.series.id, chapter: item.chapter.id)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Failed (\(failed.count))").font(Theme.Font.bodyStrong).foregroundStyle(Theme.orange)
                        Spacer()
                        Button("Retry All") { app.downloads.retryFailed() }
                            .font(Theme.Font.meta).foregroundStyle(Theme.accent)
                    }
                    .textCase(nil)
                }
            }
            if groups.isEmpty && active.isEmpty && failed.isEmpty {
                EmptyState(icon: "arrow.down.circle", title: "No downloads",
                           message: "Download chapters from a series page, the reader menu, or by long-pressing any cover. Saved chapters open without a connection.")
                    .padding(.top, 50)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else if !groups.isEmpty {
                HStack(spacing: 14) {
                    Label("\(Formatters.bytes(app.downloads.totalBytes)) · \(app.downloads.saved.count == 1 ? "1 chapter" : "\(app.downloads.saved.count) chapters")", systemImage: "internaldrive")
                        .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                    Spacer()
                    Button("Export All") {
                        Haptics.tap()
                        PhoneExport.exportAll(from: app.downloads, name: "Manga Downloads")
                    }
                    .font(Theme.Font.meta).fontWeight(.semibold).foregroundStyle(accent)
                    .buttonStyle(.plain)
                    Button("Delete All", role: .destructive) { confirmDeleteAll = true }
                        .font(Theme.Font.meta).foregroundStyle(Theme.red)
                        .buttonStyle(.plain)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                ForEach(groups, id: \.seriesID) { g in
                    Section {
                        ForEach(g.chapters, id: \.chapter.id) { d in
                            Button { router.readDownloaded(d, app: app) } label: { row(d) }
                                .listRowBackground(Theme.surface)
                                .swipeActions {
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        withAnimation { app.downloads.delete(series: d.seriesID, chapter: d.chapter.id) }
                                    }
                                    .tint(Theme.red)
                                }
                                .contextMenu {
                                    Button("Read", systemImage: "book") { router.readDownloaded(d, app: app) }
                                    Button("Delete Download", systemImage: "trash", role: .destructive) {
                                        withAnimation { app.downloads.delete(series: d.seriesID, chapter: d.chapter.id) }
                                    }
                                }
                        }
                    } header: {
                        header(g)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(16)
        .readableListMargins()
        .confirmationDialog("Delete all downloaded chapters?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete All (\(app.downloads.saved.count))", role: .destructive) {
                withAnimation { app.downloads.deleteAll() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Frees \(Formatters.bytes(app.downloads.totalBytes)) on this device. Your library and reading progress are kept.")
        }
    }

    private func activeLabel(_ item: QueuedDownload) -> String {
        switch item.state {
        case .downloading(let f): return "\(item.chapter.displayTitle) · \(Int(f * 100))%"
        case .queued: return "\(item.chapter.displayTitle) · Waiting"
        default: return item.chapter.displayTitle
        }
    }

    private func row(_ d: DownloadedChapter) -> some View {
        let read = app.library.entry(d.seriesID)?.readChapters.contains(d.chapter.id) ?? false
        return HStack(spacing: 12) {
            Image(systemName: read ? "checkmark.circle" : "arrow.down.circle.fill")
                .foregroundStyle(read ? Theme.green : accent)
                .font(.system(size: 18))
            VStack(alignment: .leading, spacing: 2) {
                Text(d.chapter.displayTitle).font(Theme.Font.body).foregroundStyle(Theme.ink).lineLimit(1)
                Text("\(d.files.count) pages, \(app.sourceName(d.sourceID))").font(Theme.Font.meta).foregroundStyle(Theme.ink3)
            }
            Spacer()
            Text(Formatters.bytes(d.bytes)).font(Theme.Font.meta).monospacedDigit().foregroundStyle(Theme.ink3)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func header(_ g: (seriesID: String, title: String, cover: URL?, chapters: [DownloadedChapter])) -> some View {
        HStack(spacing: 12) {
            RemoteImage(g.cover).frame(width: 34, height: 51)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(g.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                Text("\(g.chapters.count) \(g.chapters.count == 1 ? "chapter" : "chapters"), \(Formatters.bytes(g.chapters.reduce(0) { $0 + $1.bytes }))")
                    .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
            }
            Spacer()
            Menu {
                if let series = app.library.entry(g.seriesID)?.series {
                    Button("Open Series", systemImage: "book.closed") { router.show(series) }
                }
                Button("Export to Files", systemImage: "square.and.arrow.up") {
                    Haptics.tap()
                    PhoneExport.exportOne(g.seriesID, from: app.downloads)
                }
                Button("Delete All", systemImage: "trash", role: .destructive) {
                    withAnimation { app.downloads.deleteAll(series: g.seriesID) }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 18)).foregroundStyle(Theme.ink2)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("More for \(g.title)")
        }
        .textCase(nil)
        .padding(.leading, -12)
    }
}

// MARK: - Updates

struct UpdatesView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        let items = app.library.updates
        let fresh = items.filter { $0.newCount > 0 }
        let rest = items.filter { $0.newCount == 0 }
        List {
            if app.checkingUpdates {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking \(app.library.followed.count) series for new chapters…")
                        .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if items.isEmpty {
                EmptyState(icon: "bell", title: "No followed series",
                           message: "Tap Follow on a series page and its new chapters appear here.",
                           action: "Find a Series") { router.tab = .search }
                    .padding(.top, 60)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else if !items.isEmpty {
                if !fresh.isEmpty {
                    Section {
                        ForEach(fresh) { e in row(e) }
                    } header: {
                        sectionHeader(fresh.count == 1 ? "1 Series with New Chapters" : "\(fresh.count) Series with New Chapters")
                    }
                }
                Section {
                    ForEach(rest) { e in row(e) }
                } header: {
                    sectionHeader(fresh.isEmpty ? "Following, All Caught Up" : "Following")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .readableListMargins()
        .background(Theme.canvas)
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await app.checkUpdates() }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink2).textCase(nil)
    }

    private func row(_ e: LibraryEntry) -> some View {
        NavigationLink(value: SeriesRoute(series: e.series, zoomID: "updates.\(e.id)")) {
            UpdateRow(entry: e)
        }
        .listRowBackground(Theme.canvas)
        .listRowSeparatorTint(Theme.hair)
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
        .swipeActions(edge: .trailing) {
            if e.newCount > 0 {
                Button("Download", systemImage: "arrow.down.circle") {
                    Haptics.tap()
                    Task { await app.downloadNewest(e.newCount, of: e.series) }
                }
                .tint(Theme.accent)
            }
            if e.newCount > 0, let list = app.cachedChapters(e.id) {
                Button("Seen", systemImage: "eye") {
                    withAnimation { app.library.recordChapters(list, markSeen: true) }
                    Haptics.tap()
                }
                .tint(Theme.surface3)
            }
            Button("Unfollow", systemImage: "minus.circle", role: .destructive) {
                withAnimation { app.library.follow(e.series, false) }
            }
            .tint(Theme.red)
        }
        .seriesMenu(e.series)
    }
}

private struct UpdateRow: View {
    let entry: LibraryEntry

    var body: some View {
        HStack(spacing: 14) {
            RemoteImage(entry.series.coverURL)
                .frame(width: 52, height: 78)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
                .zoomSource("updates.\(entry.id)")
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.series.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                Text(entry.latestTitle ?? "Not checked yet").font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(1)
                Text(detail).font(Theme.Font.meta).foregroundStyle(entry.newCount > 0 ? Theme.accent : Theme.ink3).lineLimit(1)
            }
            Spacer(minLength: 8)
            if entry.newCount > 0 { CountBadge(entry.newCount) }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(entry.newCount > 0 ? "\(entry.newCount) new" : "")
    }

    private var detail: String {
        var parts: [String] = []
        if entry.newCount > 0 { parts.append(entry.newCount == 1 ? "1 new chapter" : "\(entry.newCount) new chapters") }
        if let d = entry.latestFoundAt {
            let s = Formatters.short(d)
            parts.append("found " + (s == "Today" || s == "Yesterday" ? s.lowercased() : s))
        }
        if let p = entry.progress { parts.append("you're on \(p.chapterLabel.lowercased())") }
        if parts.isEmpty, let c = entry.chapterCount { parts.append("\(c) chapter\(c == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }
}
