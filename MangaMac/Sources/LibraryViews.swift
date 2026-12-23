import SwiftUI
import AppKit
import MangaCore
import MangaKit

// MARK: Library

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    enum Filter: Hashable { case all, following, reading, downloaded, kind(MediaKind) }
    enum Sort: Hashable { case recent, title }
    @State private var filter: Filter = .all
    @AppStorage("librarySort") private var sortRaw = "recent"

    private var sort: Sort { sortRaw == "title" ? .title : .recent }

    private var entries: [LibraryEntry] {
        let all = app.library.entries.values.filter { $0.followed || $0.progress != nil || app.downloads.hasDownloads(for: $0.id) }
        let filtered = all.filter {
            switch filter {
            case .all: true
            case .following: $0.followed
            case .reading: $0.progress != nil
            case .downloaded: app.downloads.hasDownloads(for: $0.id)
            case .kind(let k): $0.series.kind == k
            }
        }
        switch sort {
        case .title:
            return filtered.sorted { $0.series.title.localizedCaseInsensitiveCompare($1.series.title) == .orderedAscending }
        case .recent:
            func when(_ e: LibraryEntry) -> Date { max(e.progress?.updatedAt ?? .distantPast, e.addedAt) }
            return filtered.sorted { when($0) > when($1) }
        }
    }

    var body: some View {
        let all = app.library.entries.values.filter { $0.followed || $0.progress != nil || app.downloads.hasDownloads(for: $0.id) }
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                Text("Library").font(Theme.Font.title).padding(.bottom, 24)
                if all.isEmpty {
                    EmptyMessage(icon: "books.vertical", title: "Your library is empty",
                                 message: "Series you follow or start reading appear here.",
                                 action: "Search") { nav.go(.search); nav.focusSearch += 1 }
                } else {
                    HStack {
                        // Kind pills (Manga, Light Novels, ...) once the library holds more than one kind.
                        let kinds = MediaKind.present(in: all.map(\.series))
                        SlidingSegmented(options: [(Filter.all, "All"), (.following, "Following"), (.reading, "Reading"), (.downloaded, "Downloaded")]
                                            + (kinds.count > 1 ? kinds.map { (Filter.kind($0), $0.shelfLabel) } : []),
                                         selection: $filter)
                        Spacer()
                        Button { sortRaw = sort == .recent ? "title" : "recent" } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.up.arrow.down")
                                Text(sort == .recent ? "Recent first" : "By title")
                            }
                            .font(Theme.Font.meta).foregroundStyle(Theme.ink2).padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.bottom, 24)
                    if entries.isEmpty {
                        Text(filter == .following ? "You don't follow any series yet."
                             : (filter == .downloaded ? "No downloaded series yet. Download chapters from any series page to read offline."
                                : "Nothing in progress."))
                            .font(Theme.Font.body).foregroundStyle(Theme.ink3)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.coverWidth, maximum: Metrics.coverWidth + 24), spacing: Metrics.rowGap, alignment: .top)],
                                  alignment: .leading, spacing: 28) {
                            ForEach(entries) { e in
                                Button { nav.open(e.series) } label: {
                                    SeriesCard(cover: app.coverURL(for: e.series), title: e.series.title, meta: meta(e), badge: e.newCount, width: nil, kind: e.series.kind)
                                }
                                .buttonStyle(.plain)
                                .rightClickMenu {
                                    let savedCount = app.downloads.downloadedCount(for: e.id)
                                    var items: [MenuItem] = [
                                        .button("Open Series", icon: "rectangle.stack") { nav.open(e.series) },
                                        .button(e.progress == nil ? "Read" : "Continue", icon: "book") { nav.read(e.series) },
                                        .divider,
                                        .button("Download Next 5", icon: "arrow.down.circle") { Task { await app.downloadNext(5, of: e.series) } },
                                        .button("Download Unread", icon: "square.stack.3d.down.right") { Task { await app.downloadUnread(of: e.series) } },
                                    ]
                                    if savedCount > 0 {
                                        items.append(.button("Delete Downloads", icon: "trash", detail: "\(savedCount)", destructive: true) {
                                            app.downloads.deleteAll(series: e.id)
                                        })
                                    }
                                    items.append(.divider)
                                    items.append(.button(e.followed ? "Unfollow" : "Follow", icon: e.followed ? "minus.circle" : "plus.circle") { app.library.follow(e.series, !e.followed) })
                                    if e.progress != nil {
                                        items.append(.button("Remove from Continue Reading", icon: "xmark.circle") { app.library.removeProgress(e.id) })
                                    }
                                    return items
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func meta(_ e: LibraryEntry) -> String {
        let saved = app.downloads.downloadedCount(for: e.id)
        if filter == .downloaded, saved > 0 {
            return saved == 1 ? "1 chapter offline" : "\(saved) chapters offline"
        }
        if let p = e.progress {
            let ch = p.chapterNumber.map { "Ch. \(Fmt.number($0))" } ?? "Reading"
            if let n = e.chapterCount, n > 0 { return "\(ch) of \(n)" }
            return saved > 0 ? "\(ch) · \(saved) saved" : ch
        }
        if saved > 0 { return saved == 1 ? "1 saved" : "\(saved) saved" }
        return HomeView.updateMeta(e)
    }
}

// MARK: Downloads

struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State private var confirmDeleteAll = false

    var body: some View {
        let groups = app.downloads.bySeries
        let active = app.downloads.activeItems
        let failed = app.downloads.failedItems
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Downloads").font(Theme.Font.title)
                    if !groups.isEmpty {
                        Text("\(Fmt.bytes(app.downloads.totalBytes)) on this Mac").font(Theme.Font.body).foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    if !active.isEmpty {
                        Button("Cancel All") { app.downloads.cancelAll() }
                            .buttonStyle(CapsuleButtonStyle(height: 32, padding: 14))
                    }
                    if !groups.isEmpty {
                        Button { MacExport.exportAll(from: app.downloads) } label: { Label("Export All…", systemImage: "square.and.arrow.up") }
                            .buttonStyle(CapsuleButtonStyle(height: 32, padding: 14))
                        Button { confirmDeleteAll = true } label: { Label("Delete All", systemImage: "trash") }
                            .buttonStyle(CapsuleButtonStyle(height: 32, padding: 14))
                    }
                }
                .padding(.bottom, 24)
                if !active.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(active.count == 1 ? "Downloading 1 chapter" : "Downloading \(active.count) chapters")
                                .font(Theme.Font.bodyStrong)
                        }
                        VStack(spacing: 6) {
                            ForEach(active) { item in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.series.title).font(Theme.Font.bodyStrong).lineLimit(1)
                                        Text(activeLabel(item)).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                                    }
                                    Spacer()
                                    if case .downloading(let f) = item.state {
                                        ProgressLine(f).frame(width: 120)
                                    }
                                    Button { app.downloads.cancel(series: item.series.id, chapter: item.chapter.id) } label: {
                                        Image(systemName: "xmark.circle").foregroundStyle(Theme.ink3).frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(.plain).help("Cancel download")
                                }
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03)))
                            }
                        }
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
                    .padding(.bottom, 20)
                }
                if !failed.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("Failed (\(failed.count))", systemImage: "exclamationmark.triangle.fill")
                                .font(Theme.Font.bodyStrong).foregroundStyle(Theme.orange)
                            Spacer()
                            Button("Retry All") { app.downloads.retryFailed() }
                                .buttonStyle(CapsuleButtonStyle(height: 28, padding: 12))
                        }
                        VStack(spacing: 6) {
                            ForEach(failed) { item in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.series.title).font(Theme.Font.bodyStrong).lineLimit(1)
                                        Text(item.chapter.displayTitle).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                                    }
                                    Spacer()
                                    Button("Retry") { app.downloads.retry(series: item.series.id, chapter: item.chapter.id) }
                                        .buttonStyle(CapsuleButtonStyle(height: 26, padding: 10))
                                    Button { app.downloads.dismissFailed(series: item.series.id, chapter: item.chapter.id) } label: {
                                        Image(systemName: "xmark").foregroundStyle(Theme.ink3).frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(.plain).help("Dismiss")
                                }
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03)))
                            }
                        }
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
                    .padding(.bottom, 20)
                }
                if groups.isEmpty && active.isEmpty && failed.isEmpty {
                    EmptyMessage(icon: "arrow.down.circle", title: "Nothing saved yet",
                                 message: "Use the download button on a series page, in the reader menu, or right-click any cover to read offline.")
                } else if !groups.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(groups, id: \.seriesID) { g in group(g) }
                    }
                }
            }
        }
        .confirmationDialog("Delete all downloaded chapters?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete All (\(app.downloads.saved.count))", role: .destructive) { app.downloads.deleteAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Frees \(Fmt.bytes(app.downloads.totalBytes)) on this Mac. Your library and reading progress are kept.")
        }
    }

    private func activeLabel(_ item: QueuedDownload) -> String {
        switch item.state {
        case .downloading(let f): return "\(item.chapter.displayTitle) · \(Int(f * 100))%"
        case .queued: return "\(item.chapter.displayTitle) · Waiting"
        default: return item.chapter.displayTitle
        }
    }

    private func group(_ g: (seriesID: String, title: String, cover: URL?, chapters: [DownloadedChapter])) -> some View {
        let bytes = g.chapters.reduce(Int64(0)) { $0 + $1.bytes }
        let series = app.library.entry(g.seriesID)?.series
            ?? app.cachedChapters(g.seriesID)?.series
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                CoverView(g.cover).frame(width: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(g.title).font(Theme.Font.bodyStrong)
                    Text("\(g.chapters.count) chapter\(g.chapters.count == 1 ? "" : "s"), \(Fmt.bytes(bytes))")
                        .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                }
                Spacer()
                if let series {
                    Button("Open Series") { nav.open(series) }.buttonStyle(CapsuleButtonStyle(height: 32, padding: 14))
                }
                Button { MacExport.exportOne(g.seriesID, from: app.downloads) } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                    .buttonStyle(CapsuleButtonStyle(height: 32, padding: 14))
                Button { app.downloads.deleteAll(series: g.seriesID) } label: { Label("Delete All", systemImage: "trash") }
                    .buttonStyle(CapsuleButtonStyle(height: 32, padding: 14))
            }
            .padding(.bottom, 12)
            VStack(spacing: 0) {
                ForEach(Array(g.chapters.enumerated()), id: \.element.chapter.id) { i, d in
                    Hover { hover in
                        HStack(spacing: 0) {
                            Text(d.chapter.number.map(MergedChapter.format) ?? "–").font(Theme.Font.bodyStrong).monospacedDigit()
                                .foregroundStyle(Theme.ink2).frame(width: 62, alignment: .leading)
                            Text(Fmt.chapterLine(d.chapter)).font(Theme.Font.body.weight(.medium)).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(app.sourceName(d.sourceID)).font(Theme.Font.meta).foregroundStyle(Theme.ink3).frame(width: 150, alignment: .leading)
                            Text("\(d.files.count) pages, \(Fmt.bytes(d.bytes))").font(Theme.Font.meta).foregroundStyle(Theme.ink3).monospacedDigit()
                                .frame(width: 150, alignment: .leading)
                            Button { app.downloads.delete(series: g.seriesID, chapter: d.chapter.id) } label: {
                                Image(systemName: "trash").foregroundStyle(hover ? Theme.ink2 : Theme.ink3).frame(width: 32, height: 32).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help("Delete download").frame(width: 40)
                        }
                        .padding(.horizontal, 16).frame(height: 48)
                        .background(RoundedRectangle(cornerRadius: 12).fill(hover ? Color.white.opacity(0.05) : (i % 2 == 0 ? Color.white.opacity(0.025) : .clear)))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            let s = series ?? SeriesMatch(id: g.seriesID, title: g.title, sources: [])
                            let resumePage: Int = {
                                if let p = app.library.entry(g.seriesID)?.progress, p.chapterID == d.chapter.id, !p.isFinished { return p.page }
                                return 0
                            }()
                            nav.read(s, chapterID: d.chapter.id, page: resumePage)
                        }
                    }
                }
            }
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
    }
}

// MARK: Updates

struct UpdatesView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav

    var body: some View {
        let list = app.library.updates
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Updates").font(Theme.Font.title)
                    if app.library.totalNew > 0 {
                        Text("\(app.library.totalNew) new chapter\(app.library.totalNew == 1 ? "" : "s")").font(Theme.Font.body).foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    if !list.isEmpty {
                        Button { Task { await app.checkUpdates() } } label: {
                            HStack(spacing: 8) {
                                if app.checkingUpdates { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                                Text(app.checkingUpdates ? "Checking \(list.count) series" : "Check Now")
                            }
                        }
                        .buttonStyle(CapsuleButtonStyle(height: 36, padding: 16))
                        .disabled(app.checkingUpdates)
                    }
                }
                .padding(.bottom, 8)
                if let last = list.compactMap(\.lastChecked).max() {
                    Text("Checked \(Fmt.day(last).lowercased() == "today" ? relativeDate(last) : Fmt.day(last).lowercased()). Checks again every 30 minutes while Manga is open.")
                        .font(Theme.Font.meta).foregroundStyle(Theme.ink3).padding(.bottom, 24)
                } else {
                    Spacer().frame(height: 24)
                }
                if list.isEmpty {
                    EmptyMessage(icon: "bell", title: "No series followed",
                                 message: "Follow a series from its page or from Search, and new chapters show up here.",
                                 action: "Search") { nav.go(.search); nav.focusSearch += 1 }
                } else {
                    VStack(spacing: 4) {
                        ForEach(list) { e in row(e) }
                    }
                }
            }
        }
    }

    private func row(_ e: LibraryEntry) -> some View {
        Hover { hover in
            HStack(spacing: 16) {
                CoverView(e.series.coverURL).frame(width: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(e.series.title).font(Theme.Font.bodyStrong).foregroundStyle(e.newCount > 0 ? Theme.ink : Theme.ink2)
                    Text(detail(e)).font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                }
                Spacer()
                if e.newCount > 0 {
                    Text("\(e.newCount) new").font(Theme.Font.label).foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(Theme.accent))
                    Button { Task { await app.downloadNewest(e.newCount, of: e.series) } } label: { Label("Download", systemImage: "arrow.down.circle") }
                        .buttonStyle(CapsuleButtonStyle(height: 32, padding: 14))
                    Button { nav.read(e.series) } label: { Label("Read", systemImage: "book") }
                        .buttonStyle(CapsuleButtonStyle(primary: true, height: 32, padding: 14))
                }
                Image(systemName: "chevron.right").foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12).fill(hover ? Color.white.opacity(0.05) : Theme.surface.opacity(e.newCount > 0 ? 1 : 0.5)))
            .contentShape(Rectangle())
            .onTapGesture { nav.open(e.series) }
            .rightClickMenu {
                var items: [MenuItem] = [.button("Open Series", icon: "rectangle.stack") { nav.open(e.series) }]
                if e.newCount > 0 {
                    items.append(.button("Download New (\(e.newCount))", icon: "arrow.down.circle") {
                        Task { await app.downloadNewest(e.newCount, of: e.series) }
                    })
                }
                items.append(.button("Download Next 5", icon: "square.stack.3d.down.right") {
                    Task { await app.downloadNext(5, of: e.series) }
                })
                items.append(.divider)
                items.append(.button("Unfollow", icon: "minus.circle") { app.library.follow(e.series, false) })
                return items
            }
        }
    }

    private func detail(_ e: LibraryEntry) -> String {
        var parts: [String] = []
        if let latest = e.latest {
            var s = "Latest: Chapter \(Fmt.number(latest))"
            if let found = e.latestFoundAt { s += ", found \(Fmt.day(found).lowercased())" }
            parts.append(s)
        } else {
            parts.append("Not checked yet")
        }
        if e.status == .completed { parts.append("finished") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Mac Folder Export

@MainActor enum MacExport {
    static var downloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    static func pickFolder(prompt: String = "Export Here") -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = downloadsDirectory
        panel.prompt = prompt
        panel.message = "Choose a folder on your Mac (defaults to Downloads)."
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func exportOne(_ seriesID: String, from store: DownloadStore) {
        guard let dest = pickFolder() else { return }
        if let url = try? store.exportSeries(seriesID, to: dest) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    static func exportSeries(_ seriesIDs: [String], subfolder: String, from store: DownloadStore) {
        guard let dest = pickFolder() else { return }
        if let url = try? store.exportSeries(seriesIDs, subfolder: subfolder, to: dest) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    static func exportAll(from store: DownloadStore) {
        guard let dest = pickFolder() else { return }
        if (try? store.exportAll(to: dest)) != nil {
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        }
    }
}
