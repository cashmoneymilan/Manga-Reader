import SwiftUI
import MangaCore
import MangaKit

/// One series, every source merged (mockup #s2).
struct SeriesView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.sectionAccent) private var accent
    let series: SeriesMatch

    enum Filter: Hashable { case all, unread, downloaded }
    @State private var list: MergedChapterList?
    @State private var loading = true
    @State private var filter: Filter = .all
    @State private var newestFirst = true
    @State private var reload = 0

    private var current: SeriesMatch { list?.series ?? series }
    private var entry: LibraryEntry? { app.library.entry(current.id) }
    private var failed: Bool { !loading && (list?.chapters.isEmpty ?? true) }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                // Top block: the blurred cover grows with it, so long descriptions never hit a hard edge.
                VStack(alignment: .leading, spacing: 0) {
                    BackButton().padding(.bottom, 24)
                    header
                    if !failed { sourcesRow.padding(.top, 28) }
                }
                .padding(.leading, nav.leading).padding(.trailing, Metrics.trailing)
                .padding(.top, 24).padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .top) { hero }

                VStack(alignment: .leading, spacing: 0) {
                    if failed {
                        errorState
                    } else {
                        if list?.isOfflineFallback == true {
                            HStack(spacing: 10) {
                                Image(systemName: "wifi.slash").foregroundStyle(accent)
                                Text("Offline — showing \(chapters.count) downloaded \(chapters.count == 1 ? current.kind.chapterWord.lowercased() : current.kind.chaptersWord.lowercased())")
                                    .font(Theme.Font.meta).foregroundStyle(Theme.ink2)
                                Spacer()
                                Button("Try Again") { reload += 1 }
                                    .buttonStyle(CapsuleButtonStyle(height: 28, padding: 12))
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
                            .padding(.bottom, 12)
                        }
                        controls.padding(.vertical, 8)
                        chapterRows
                    }
                }
                .padding(.leading, nav.leading).padding(.trailing, Metrics.trailing)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: reload) {
            await load(refresh: reload > 0)
            if let list { await app.prepareReading(list) }
        }
    }

    private func load(refresh: Bool) async {
        if !refresh, let cached = app.cachedChapters(series.id) {
            list = cached
            loading = false
            app.library.recordChapters(cached, markSeen: true)
            return
        }
        loading = true
        let result = await app.chapters(for: series, refresh: refresh) { preview in
            list = preview
            loading = false
        }
        guard !Task.isCancelled else { return }
        list = result
        loading = false
    }

    // MARK: Hero

    private var hero: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                RemoteImage(app.coverURL(for: current))
                    .scaleEffect(1.2)
                    .blur(radius: 38, opaque: true)
                    .saturation(1.2)
                    .brightness(-0.2)
            }
            .overlay {
                LinearGradient(stops: [.init(color: Theme.canvas.opacity(0.1), location: 0),
                                       .init(color: Theme.canvas.opacity(0.6), location: 0.5),
                                       .init(color: Theme.canvas, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Header

    private var detailsWithText: MangaDetails? {
        list?.details.first { !($0.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    private var genres: [String] {
        return list?.details.first { !$0.genres.isEmpty }?.genres ?? []
    }
    private var hasBlockedTag: Bool {
        guard let details = list?.details else { return false }
        return app.contentFilter.hasBlockedTag(in: details)
    }
    private var header: some View {
        HStack(alignment: .bottom, spacing: 32) {
            CoverView(app.coverURL(for: current)).frame(width: 220)
            VStack(alignment: .leading, spacing: 0) {
                if loading && list == nil {
                    SkeletonBar(width: 260, height: 12).padding(.bottom, 12)
                } else {
                    Text(Fmt.facts(list)).font(Theme.Font.meta).foregroundStyle(Theme.ink2).padding(.bottom, 8)
                }
                Text(current.title).font(Theme.Font.title).lineLimit(2).padding(.bottom, hasBlockedTag ? 8 : 12)
                    .textSelection(.enabled)
                if hasBlockedTag {
                    HStack(spacing: 6) {
                        Image(systemName: "eye.slash").font(.system(size: 11))
                        Text("Has a blocked tag")
                    }
                    .font(Theme.Font.meta).foregroundStyle(Theme.orange)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Capsule().fill(Theme.orange.opacity(0.14)))
                    .padding(.bottom, 12)
                }
                if let text = detailsWithText?.description {
                    Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(Theme.Font.body).foregroundStyle(Theme.ink2).lineSpacing(4).lineLimit(4)
                        .frame(maxWidth: 640, alignment: .leading).padding(.bottom, 16)
                        .help(text)
                } else if loading {
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(width: 560, height: 12); SkeletonBar(width: 600, height: 12); SkeletonBar(width: 380, height: 12)
                    }
                    .padding(.bottom, 16)
                }
                if !genres.isEmpty {
                    HStack(spacing: 8) { ForEach(genres.prefix(6), id: \.self) { GenreChip(text: $0) } }.padding(.bottom, 16)
                }
                actions
            }
            .padding(.bottom, 4)
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            mainButton
            followButton
            MenuButton(help: "Download", width: 260, items: downloadItems) { _ in
                Image(systemName: "arrow.down.to.line").font(.system(size: 15, weight: .medium))
                    .frame(width: 40, height: 40).background(Circle().fill(Theme.surface3)).contentShape(Circle())
            }
            .disabled(list == nil)
            .accessibilityLabel("Download")
            MenuButton(help: "More", width: 260, items: moreItems) { open in
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40).background(Circle().fill(open ? Theme.surface3.opacity(1.4) : Theme.surface3)).contentShape(Circle())
            }
            .accessibilityLabel("More")
        }
    }

    @ViewBuilder private var mainButton: some View {
        if let list, let next = app.nextChapter(in: list) {
            let resuming = entry?.progress.map { $0.chapterID == next.chapter.id && !$0.isFinished } ?? false
            Button {
                nav.read(list.series, chapterID: next.chapter.id, page: next.page)
            } label: {
                Label((resuming ? "Continue " : "Read ") + next.chapter.shortLabel(for: current.kind), systemImage: "book")
            }
            .buttonStyle(CapsuleButtonStyle(primary: true, height: 40, padding: 24))
            .keyboardShortcut(.return, modifiers: .command)
        } else {
            Button {} label: { Label(loading ? "Loading chapters" : "No chapters", systemImage: "book") }
                .buttonStyle(CapsuleButtonStyle(primary: true, height: 40, padding: 24))
                .disabled(true).opacity(0.5)
        }
    }

    private var followButton: some View {
        let on = app.library.isFollowed(current.id)
        return Button {
            app.library.follow(current, !on)
            // A fresh entry has no "seen" baseline yet; record it so new-chapter badges work from now on.
            if !on, let list, !list.chapters.isEmpty { app.library.recordChapters(list, markSeen: true) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.circle" : "plus").foregroundStyle(on ? accent : .white)
                Text(on ? "Following" : "Follow")
            }
        }
        .buttonStyle(CapsuleButtonStyle(height: 40, padding: 20))
    }

    // MARK: Menus

    private var chapters: [MergedChapter] { list?.chapters ?? [] }
    private func isRead(_ c: MergedChapter) -> Bool { entry?.readChapters.contains(c.id) ?? false }
    private var unread: [MergedChapter] { chapters.filter { !isRead($0) } }
    private var downloaded: [DownloadedChapter] { app.downloads.chapters(for: current.id) }

    private func downloadItems() -> [MenuItem] {
        guard let list else { return [] }
        let notSaved = { (cs: [MergedChapter]) in cs.filter { app.downloads.state(series: list.series.id, chapter: $0.id) != .done } }
        var nextFive: [MergedChapter] = []
        if let start = app.nextChapter(in: list), let i = list.chapters.firstIndex(where: { $0.id == start.chapter.id }) {
            nextFive = Array(list.chapters[i..<min(i + 5, list.chapters.count)])
        }
        var items: [MenuItem] = [
            .header("Download"),
            .button("Next 5 Chapters", icon: "arrow.down.circle", detail: nextFive.first.map { "from \(Fmt.number($0.number))" }, enabled: !notSaved(nextFive).isEmpty) {
                app.downloads.enqueue(list.series, notSaved(nextFive))
            },
            .button("Unread Chapters", icon: "circle.dashed", detail: "\(notSaved(unread).count)", enabled: !notSaved(unread).isEmpty) {
                app.downloads.enqueue(list.series, notSaved(unread))
            },
            .button("All Chapters", icon: "square.stack.3d.down.right", detail: "\(notSaved(list.chapters).count)", enabled: !notSaved(list.chapters).isEmpty) {
                app.downloads.enqueue(list.series, notSaved(list.chapters))
            },
        ]
        if !downloaded.isEmpty {
            items += [
                .divider,
                .button("Export…", icon: "square.and.arrow.up") { MacExport.exportOne(list.series.id, from: app.downloads) },
                .button("Delete Downloads", icon: "trash", detail: "\(downloaded.count)", destructive: true) {
                    app.downloads.deleteAll(series: list.series.id)
                },
            ]
        }
        return items
    }

    private func moreItems() -> [MenuItem] {
        var items: [MenuItem] = []
        if let list {
            items.append(.button("Mark All as Read", icon: "checkmark.circle") { app.library.setRead(list.chapters.map(\.id), in: list.series, read: true) })
            items.append(.button("Mark All as Unread", icon: "circle") { app.library.setRead(list.chapters.map(\.id), in: list.series, read: false) })
        }
        items.append(.button("Refresh Chapters", icon: "arrow.clockwise") { reload += 1 })
        if entry?.progress != nil {
            items += [.divider, .button("Remove from Continue Reading", icon: "xmark.circle") { app.library.removeProgress(current.id) }]
        }
        return items
    }

    // MARK: Sources and list controls

    private var sourcesRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Reading from").foregroundStyle(Theme.ink2).fontWeight(.semibold)
                Text("If a chapter fails, the next one takes over").foregroundStyle(Theme.ink3)
            }
            .font(Theme.Font.meta)
            SourceChipsRow(series: current, list: list)
        }
    }

    private var controls: some View {
        HStack {
            SlidingSegmented(options: [(Filter.all, "All \(chapters.count)"),
                                       (.unread, "Unread \(unread.count)"),
                                       (.downloaded, "Downloaded \(downloaded.count)")],
                             selection: $filter)
            Spacer()
            Button { newestFirst.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.arrow.down")
                    Text(newestFirst ? "Newest first" : "Oldest first")
                }
                .font(Theme.Font.meta).foregroundStyle(Theme.ink2)
                .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Change sort order")
        }
    }

    // MARK: Chapter list

    private var visible: [MergedChapter] {
        let base: [MergedChapter]
        switch filter {
        case .all: base = chapters
        case .unread: base = unread
        case .downloaded:
            let saved = Set(downloaded.map(\.chapter.id))
            base = chapters.filter { saved.contains($0.id) }
        }
        return newestFirst ? base.reversed() : base
    }

    @State private var showAllUnread = false

    private struct Fold { let after: String; let count: Int; let from: String; let to: String }

    /// Newest first with a reading position further down: keep the two newest chapters, fold the
    /// unread run between them and where you are into one row (mockup: "13 more unread").
    private func foldedRows(_ rows: [MergedChapter], progress: ReadingProgress?) -> ([MergedChapter], Fold?) {
        guard !showAllUnread, filter == .all, newestFirst, let progress,
              let cur = rows.firstIndex(where: { $0.id == progress.chapterID }) else { return (rows, nil) }
        let keepTop = 2, keepAbove = 1                       // newest two, and the one right above where you are
        let hiddenRange = keepTop..<max(keepTop, cur - keepAbove)
        guard hiddenRange.count >= 4 else { return (rows, nil) }
        let hidden = Array(rows[hiddenRange])
        let fold = Fold(after: rows[hiddenRange.upperBound].id, count: hidden.count,
                        from: Fmt.number(hidden.first?.number), to: Fmt.number(hidden.last?.number))
        return (Array(rows[..<hiddenRange.lowerBound]) + Array(rows[hiddenRange.upperBound...]), fold)
    }

    private func foldRow(_ f: Fold) -> some View {
        Hover { hover in
            Button { withAnimation(.easeOut(duration: 0.2)) { showAllUnread = true } } label: {
                HStack(spacing: 0) {
                    Image(systemName: "ellipsis").foregroundStyle(Theme.ink3).frame(width: 62, alignment: .leading)
                    Text("\(f.count) more unread, \(f.from) to \(f.to)").foregroundStyle(hover ? Theme.ink : Theme.ink2)
                    Spacer()
                    Text("Show").foregroundStyle(Theme.accent)
                }
                .font(Theme.Font.body)
                .padding(.horizontal, 16).frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var chapterRows: some View {
        if loading && list == nil {
            VStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { i in
                    HStack(spacing: 0) {
                        SkeletonBar(width: 30, height: 12).frame(width: 62, alignment: .leading)
                        SkeletonBar(width: CGFloat([180, 140, 220, 160][i % 4]), height: 12)
                        Spacer()
                        SkeletonBar(width: 80, height: 10, color: Theme.surface)
                    }
                    .padding(.horizontal, 16).frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 12).fill(i % 2 == 0 ? Color.white.opacity(0.025) : .clear))
                }
            }
        } else if visible.isEmpty {
            Text(filter == .downloaded ? "No chapters saved on this Mac yet. Use the download button to read offline."
                                        : "You've read every chapter.")
                .font(Theme.Font.body).foregroundStyle(Theme.ink3).padding(.vertical, 24).padding(.horizontal, 16)
        } else if let list {
            let progress = entry?.progress
            let (rows, folded) = foldedRows(visible, progress: progress)
            LazyVStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, c in
                    if let folded, c.id == folded.after {
                        foldRow(folded)
                    }
                    ChapterRow(chapter: c, series: list.series, odd: i % 2 == 0,
                               read: isRead(c), progress: progress?.chapterID == c.id ? progress : nil) {
                        let page = (progress?.chapterID == c.id && !(progress?.isFinished ?? true)) ? progress?.page : 0
                        nav.read(list.series, chapterID: c.id, page: page)
                    }
                    .rightClickMenu { rowMenu(c, in: list) }
                }
            }
        }
    }

    private func rowMenu(_ c: MergedChapter, in list: MergedChapterList) -> [MenuItem] {
        let read = isRead(c)
        let state = app.downloads.state(series: list.series.id, chapter: c.id)
        var items: [MenuItem] = [
            .button("Read", icon: "book") { nav.read(list.series, chapterID: c.id, page: 0) },
            .divider,
            .button(read ? "Mark as Unread" : "Mark as Read", icon: read ? "circle" : "checkmark.circle") {
                app.library.setRead([c.id], in: list.series, read: !read)
            },
        ]
        if let i = list.chapters.firstIndex(where: { $0.id == c.id }), i > 0 {
            items.append(.button("Mark All Before as Read", icon: "checkmark.circle.badge.questionmark") {
                app.library.setRead(list.chapters[..<i].map(\.id), in: list.series, read: true)
            })
        }
        items.append(.divider)
        switch state {
        case .done:
            items.append(.button("Delete Download", icon: "trash", destructive: true) { app.downloads.delete(series: list.series.id, chapter: c.id) })
        case .queued, .downloading:
            items.append(.button("Stop Download", icon: "stop.circle") { app.downloads.cancel(series: list.series.id, chapter: c.id) })
        default:
            items.append(.button("Download", icon: "arrow.down.circle") { app.downloads.enqueue(list.series, [c]) })
        }
        return items
    }

    // MARK: Error

    private var errorState: some View {
        let names = (list?.failures ?? []).map { app.sourceName($0.sourceID) }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Couldn't load the chapters").font(Theme.Font.section)
            Text(names.isEmpty ? "None of the sources returned a chapter list for this series."
                               : "\(ListFormatter.localizedString(byJoining: names)) didn't answer. Check your connection and try again.")
                .font(Theme.Font.body).foregroundStyle(Theme.ink2)
            Button { reload += 1 } label: { Label("Try Again", systemImage: "arrow.clockwise") }
                .buttonStyle(CapsuleButtonStyle(primary: true, height: 36, padding: 18))
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.surface))
        .padding(.top, 32)
    }
}

/// One chapter: number, title, sources, date / state, download button or read tick (mockup .ch).
struct ChapterRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.sectionAccent) private var accent
    let chapter: MergedChapter
    let series: SeriesMatch
    let odd: Bool
    let read: Bool
    let progress: ReadingProgress?
    let open: () -> Void
    @State private var hover = false

    private var state: DownloadState { app.downloads.state(series: series.id, chapter: chapter.id) }
    private var isCurrent: Bool { progress != nil && !(progress?.isFinished ?? true) }

    var body: some View {
        HStack(spacing: 0) {
            Text(chapter.number.map(MergedChapter.format) ?? "–")
                .font(Theme.Font.bodyStrong).monospacedDigit()
                .foregroundStyle(isCurrent ? Theme.ink : (read ? Theme.ink3 : Theme.ink2))
                .frame(width: 62, alignment: .leading)
            HStack(spacing: 0) {
                Text(Fmt.chapterLine(chapter, kind: series.kind)).foregroundStyle(read && !isCurrent ? Theme.ink3 : Theme.ink)
                if isCurrent, let p = progress {
                    Text(", ").foregroundStyle(Theme.ink)
                    Text(p.positionLabel).foregroundStyle(accent)
                }
            }
            .font(Theme.Font.body.weight(.medium)).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Fmt.sources(chapter, app)).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                .frame(width: 150, alignment: .leading)
            Text(dateText).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1).monospacedDigit()
                .frame(width: 120, alignment: .leading)
            trailing.frame(width: 40)
        }
        .padding(.horizontal, 16).frame(height: 52)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrent ? accent.opacity(0.18) : (hover ? Color.white.opacity(0.05) : (odd ? Color.white.opacity(0.025) : .clear)))
            if isCurrent {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(accent.opacity(0.5), lineWidth: 0.5)
                    .shadow(color: accent.opacity(0.22), radius: 9)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hover = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([Fmt.chapterLine(chapter, kind: series.kind), Fmt.sources(chapter, app), dateText].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .accessibilityAction(named: "Download") { app.downloads.enqueue(series, [chapter]) }
    }

    private var dateText: String {
        switch state {
        case .done: return "Downloaded"
        case .downloading(let p): return "Saving \(Int(p * 100))%"
        case .queued: return "Waiting"
        case .failed: return "Didn't save"
        case .none: break
        }
        if read { return "Read" }
        return Fmt.date(chapter.options.compactMap(\.uploadedAt).first)
    }

    @ViewBuilder private var trailing: some View {
        switch state {
        case .none:
            if read {
                Image(systemName: "checkmark.circle").font(.system(size: 17)).foregroundStyle(Theme.green).accessibilityLabel("Read")
            } else {
                Button { app.downloads.enqueue(series, [chapter]) } label: {
                    Image(systemName: "arrow.down.circle").font(.system(size: 17)).foregroundStyle(hover ? Theme.ink2 : Theme.ink3)
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Download").accessibilityLabel("Download chapter")
            }
        case .queued, .downloading:
            Button { app.downloads.cancel(series: series.id, chapter: chapter.id) } label: {
                ProgressRing(fraction: { if case .downloading(let p) = state { return p }; return 0 }())
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Stop download")
        case .done:
            Image(systemName: "arrow.down.circle").font(.system(size: 17)).foregroundStyle(accent).help("Saved on this Mac")
        case .failed:
            Button { app.downloads.enqueue(series, [chapter]) } label: {
                Image(systemName: "exclamationmark.circle").font(.system(size: 17)).foregroundStyle(Theme.orange)
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("No source could save this chapter. Click to try again.")
        }
    }
}
