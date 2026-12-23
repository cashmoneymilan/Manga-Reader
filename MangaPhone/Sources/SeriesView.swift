import SwiftUI
import MangaCore
import MangaKit

@MainActor @Observable
final class SeriesPageModel {
    var series: SeriesMatch
    var list: MergedChapterList?
    var loading = false

    init(series: SeriesMatch) { self.series = series }

    var failed: Bool { !loading && list != nil && list!.chapters.isEmpty }

    func load(_ app: AppModel, refresh: Bool = false) async {
        if !refresh, list == nil, let cached = app.cachedChapters(series.id) {
            list = cached
            series = cached.series
            app.library.recordChapters(cached, markSeen: true)
            return
        }
        guard !loading else { return }
        loading = true
        let result = await app.chapters(for: series, refresh: refresh || list?.chapters.isEmpty == true) { preview in
            self.list = preview
        }
        if !result.chapters.isEmpty || list == nil || refresh { list = result }
        if !result.chapters.isEmpty { series = result.series }
        loading = false
    }
}

struct SeriesView: View {
    enum ChapterFilter: String, CaseIterable { case all = "All", unread = "Unread", downloaded = "Downloaded" }

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.sectionAccent) private var accent
    @State private var model: SeriesPageModel
    @State private var chapterFilter: ChapterFilter = .all
    @State private var newestFirst = true
    @State private var expanded = false
    @State private var scrollY: CGFloat = 0
    @State private var askDownload = false
    @Environment(\.wideLayout) private var wide
    /// Page width, for the details column on a wide iPad.
    @State private var pageWidth: CGFloat = 0

    init(series: SeriesMatch) { _model = State(initialValue: SeriesPageModel(series: series)) }

    private var series: SeriesMatch { model.series }
    private var coverURL: URL? { app.coverURL(for: series) }
    private var entry: LibraryEntry? { app.library.entry(series.id) }
    private var downloadedChapters: [DownloadedChapter] { app.downloads.chapters(for: series.id) }
    private var chapters: [MergedChapter] {
        let base = model.list?.chapters ?? []
        let filtered: [MergedChapter]
        switch chapterFilter {
        case .all:
            filtered = base
        case .unread:
            let read = entry?.readChapters ?? []
            filtered = base.filter { !read.contains($0.id) }
        case .downloaded:
            let saved = Set(downloadedChapters.map(\.chapter.id))
            filtered = base.filter { saved.contains($0.id) }
        }
        return newestFirst ? filtered.reversed() : filtered
    }

    var body: some View {
        Group {
            if wide {
                // Wide iPad: cover and details in a column beside the chapter list (like an album page in Music).
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        wideDetails
                    }
                    .scrollIndicators(.hidden)
                    // 320 pt on an iPad mini in portrait, up to 360 pt on bigger screens.
                    .frame(width: min(360, max(320, pageWidth * 0.42)))
                    chapterList(header: chapterHeading.padding(.top, 8))
                }
            } else {
                chapterList(header: header)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .background(alignment: .top) { backdrop }
        .background(Theme.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(series.title).font(.headline).lineLimit(1)
                    .opacity(scrolled && !wide ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: scrolled)
            }
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        .toolbarBackgroundVisibility(scrolled ? .automatic : .hidden, for: .navigationBar)
        .sensoryFeedback(.success, trigger: app.library.isFollowed(series.id))
        .refreshable { await model.load(app, refresh: true) }
        .task {
            await model.load(app)
            if let list = model.list { await app.prepareReading(list) }
        }
        .confirmationDialog("Download chapters", isPresented: $askDownload, titleVisibility: .visible) {
            downloadChoices
        } message: {
            Text("Saved chapters open without a connection.")
        }
    }

    private func chapterList(header: some View) -> some View {
        List {
            header
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if let list = model.list, !list.chapters.isEmpty {
                if list.isOfflineFallback {
                    HStack(spacing: 10) {
                        Image(systemName: "wifi.slash").foregroundStyle(Theme.accent)
                        Text("Offline — showing \(list.chapters.count) downloaded \(list.chapters.count == 1 ? series.kind.chapterWord.lowercased() : series.kind.chaptersWord.lowercased())")
                            .font(Theme.Font.meta).foregroundStyle(Theme.ink2)
                        Spacer(minLength: 8)
                        Button("Retry") { Task { await model.load(app, refresh: true) } }
                            .font(Theme.Font.meta).fontWeight(.semibold).foregroundStyle(Theme.accent)
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(Theme.surface)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Theme.surface)
                    .listRowSeparatorTint(Theme.hair)
                }
                if chapters.isEmpty {
                    EmptyState(icon: chapterFilter == .downloaded ? "arrow.down.circle" : "checkmark.circle",
                               title: chapterFilter == .downloaded ? "No downloaded chapters" : "All caught up",
                               message: chapterFilter == .downloaded
                                   ? "Use the download button above to save chapters for offline reading."
                                   : "You've read every chapter of this series.")
                        .padding(.vertical, 36)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    let width = numberWidth(list)
                    ForEach(chapters) { c in
                        row(c, list: list, numberWidth: width)
                    }
                }
            } else if model.failed {
                EmptyState(icon: "wifi.exclamationmark", title: "Couldn't load chapters",
                           message: "None of the \(max(series.sources.count, 1)) sources answered. Check your connection and try again.",
                           action: "Try Again") { Task { await model.load(app, refresh: true) } }
                    .padding(.vertical, 40)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(0..<8, id: \.self) { _ in
                    SkeletonChapterRow()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            Color.clear.frame(height: 40)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in scrollY = y }
    }

    // MARK: Backdrop and bar

    private var backdrop: some View {
        ZStack {
            RemoteImage(coverURL)
                .frame(height: 460)
                .blur(radius: 30, opaque: true)
                .saturation(1.2)
                .overlay(Color.black.opacity(0.5))
                .clipped()
            LinearGradient(colors: [Theme.canvas.opacity(0), Theme.canvas], startPoint: .top, endPoint: .bottom)
        }
        .frame(height: 420)
        .offset(y: wide ? 0 : -min(scrollY, 420) * 1.0)
        .ignoresSafeArea(edges: [.top, .horizontal])
        .allowsHitTesting(false)
    }

    private var scrolled: Bool { scrollY > 200 }

    private var moreMenu: some View {
        Menu {
            Button("Refresh Chapters", systemImage: "arrow.clockwise") { Task { await model.load(app, refresh: true) } }
            if let list = model.list, !list.chapters.isEmpty {
                Button("Mark All as Read", systemImage: "checkmark.circle") {
                    app.library.setRead(list.chapters.map(\.id), in: series, read: true)
                    Haptics.success()
                }
                Button("Mark All as Unread", systemImage: "circle") {
                    app.library.setRead(list.chapters.map(\.id), in: series, read: false)
                }
            }
            if entry?.progress != nil {
                Button("Remove from Continue Reading", systemImage: "eye.slash") { app.library.removeProgress(series.id) }
            }
            if !app.downloads.chapters(for: series.id).isEmpty {
                Button("Export to Files", systemImage: "square.and.arrow.up") {
                    Haptics.tap()
                    PhoneExport.exportOne(series.id, from: app.downloads)
                }
                Button("Delete Downloads", systemImage: "trash", role: .destructive) { app.downloads.deleteAll(series: series.id) }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                CoverView(coverURL).frame(width: 118)
                VStack(alignment: .leading, spacing: 8) {
                    Text(series.title)
                        .font(series.title.count > 20 ? Theme.Font.section : Theme.Font.title)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 2) {
                        if !authors.isEmpty { Text(authors).lineLimit(2) }
                        if !facts.isEmpty { Text(facts) }
                    }
                    .font(Theme.Font.meta)
                    .foregroundStyle(Theme.ink2)
                    if hasBlockedTag {
                        Label("Has a blocked tag", systemImage: "eye.slash")
                            .font(Theme.Font.meta)
                            .foregroundStyle(Theme.orange)
                    }
                }
                .padding(.bottom, 2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)

            actions.padding(.horizontal, 20).padding(.top, 16)

            descriptionBlock(lines: 3)


            sourceChips.padding(.top, text == nil ? 16 : 4)

            chapterHeading
        }
    }

    /// Wide iPad: a large cover with the title, facts, buttons, description and sources under it.
    private var wideDetails: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverView(coverURL)
                .frame(width: 200)
                .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                .padding(.horizontal, 20)
                .padding(.top, 12)
            Text(series.title)
                .font(series.title.count > 28 ? Theme.Font.section : Theme.Font.title)
                .foregroundStyle(Theme.ink)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 20)
            VStack(alignment: .leading, spacing: 2) {
                if !authors.isEmpty { Text(authors).lineLimit(2) }
                if !facts.isEmpty { Text(facts) }
            }
            .font(Theme.Font.meta)
            .foregroundStyle(Theme.ink2)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            actions.padding(.horizontal, 20).padding(.top, 20)
            descriptionBlock(lines: 8)
            sourceChips.padding(.top, text == nil ? 16 : 4)
        }
        .padding(.bottom, 40)
    }

    private var hasBlockedTag: Bool {
        guard let details = model.list?.details else { return false }
        return app.contentFilter.hasBlockedTag(in: details)
    }

    @ViewBuilder private func descriptionBlock(lines: Int) -> some View {
            if let text = descriptionText {
                VStack(alignment: .leading, spacing: 4) {
                    Text(text)
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(expanded ? nil : lines)
                    Button(expanded ? "Less" : "More") { withAnimation(.snappy) { expanded.toggle() } }
                        .font(Theme.Font.bodyStrong)
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
            }
    }

    /// "220 Chapters" and the filter + sort controls, right above the list.
    private var chapterHeading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: model.list.map { $0.mainChapterCount == 1 ? "1 \(series.kind.chapterWord)" : "\($0.mainChapterCount) \(series.kind.chaptersWord)" } ?? series.kind.chaptersWord)
                    .font(Theme.Font.section).foregroundStyle(Theme.ink)
                Spacer()
                Button {
                    newestFirst.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text(newestFirst ? "Newest first" : "Oldest first")
                        Image(systemName: "arrow.up.arrow.down").font(.system(size: 11, weight: .semibold))
                    }
                    .font(Theme.Font.meta)
                    .foregroundStyle(Theme.ink3)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(newestFirst ? "Sorted newest first" : "Sorted oldest first")
            }
            if let list = model.list, !list.chapters.isEmpty {
                let unreadCount = list.chapters.count - (entry?.readChapters.filter { id in list.chapters.contains { $0.id == id } }.count ?? 0)
                let savedCount = downloadedChapters.count
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        filterPill(.all, count: list.chapters.count)
                        filterPill(.unread, count: unreadCount)
                        filterPill(.downloaded, count: savedCount)
                    }
                }
                .scrollIndicators(.hidden)
                .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private func filterPill(_ f: ChapterFilter, count: Int) -> some View {
        let on = chapterFilter == f
        return Button {
            Haptics.tap()
            chapterFilter = f
        } label: {
            HStack(spacing: 5) {
                Text(f.rawValue)
                Text("\(count)").monospacedDigit().foregroundStyle(on ? Theme.ink2 : Theme.ink3)
            }
            .font(Theme.Font.meta).fontWeight(.semibold)
            .foregroundStyle(on ? Theme.ink : Theme.ink2)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(on ? accent.opacity(0.18) : Theme.surface2))
            .overlay(Capsule().strokeBorder(on ? accent.opacity(0.5) : .clear, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var text: String? { descriptionText }

    private var authors: String {
        (model.list?.details.first { !$0.authors.isEmpty }?.authors ?? []).joined(separator: ", ")
    }

    private var facts: String {
        let word = series.kind.chaptersWord.lowercased()
        guard let list = model.list, !list.chapters.isEmpty else { return model.loading ? "Loading \(word)…" : "" }
        let status = list.details.first { $0.status != .unknown }?.status.label ?? ""
        let count = list.mainChapterCount == 1 ? "1 \(series.kind.chapterWord.lowercased())" : "\(list.mainChapterCount) \(word)"
        return status.isEmpty ? count : "\(status), \(count)"
    }

    private var descriptionText: String? {
        let d = model.list?.details.lazy.compactMap(\.description)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return d
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        let followed = app.library.isFollowed(series.id)
        HStack(spacing: 8) {
            if let list = model.list, let next = app.nextChapter(in: list) {
                Button {
                    router.read(series, list: list, chapter: next.chapter, page: next.page, app: app)
                } label: {
                    Label(mainLabel(next.chapter, page: next.page), systemImage: "book")
                        .lineLimit(wide ? 1 : nil)
                        .minimumScaleFactor(wide ? 0.85 : 1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(primary: true, height: 46))
            } else {
                Capsule().fill(model.failed ? Theme.surface2 : Theme.accent.opacity(0.35))
                    .frame(height: 46)
                    .overlay {
                        if model.loading { ProgressView().tint(.white) }
                    }
            }
            Button {
                withAnimation(.snappy) { app.library.follow(model.list?.series ?? series, !followed) }
                if !followed, let list = model.list { app.library.recordChapters(list, markSeen: true) }
            } label: {
                Image(systemName: followed ? "checkmark" : "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(followed ? accent : Theme.ink)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Theme.surface3))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(followed ? "Following" : "Follow")
            .accessibilityHint(followed ? "Stops following this series" : "Shows new chapters in Updates")

            Button { askDownload = true } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Theme.surface3))
            }
            .buttonStyle(.plain)
            .disabled(model.list?.chapters.isEmpty ?? true)
            .accessibilityLabel("Download")
        }
    }

    private func mainLabel(_ c: MergedChapter, page: Int) -> String {
        let n = c.number.map(MergedChapter.format) ?? ""
        let short = series.kind == .comic ? "#\(n)" : "Ch. \(n)"
        if let p = entry?.progress, p.chapterID == c.id, !p.isFinished { return "Continue \(short)" }
        if entry?.progress != nil { return "Read \(short)" }
        return c.number == nil ? "Read" : "Read \(c.shortLabel(for: series.kind))"
    }

    @ViewBuilder private var downloadChoices: some View {
        if let list = model.list {
            let notSaved = { (cs: [MergedChapter]) in cs.filter { !app.downloads.isDownloaded(series: series.id, chapter: $0.id) } }
            let read = entry?.readChapters ?? []
            let unread = notSaved(list.chapters.filter { !read.contains($0.id) })
            if let next = app.nextChapter(in: list), let i = list.chapters.firstIndex(where: { $0.id == next.chapter.id }) {
                let five = notSaved(Array(list.chapters[i..<min(i + 5, list.chapters.count)]))
                if !five.isEmpty {
                    Button("Next \(five.count) \(five.count == 1 ? series.kind.chapterWord : series.kind.chaptersWord)") {
                        app.downloads.enqueue(series, five); Haptics.tap()
                    }
                }
            }
            if !unread.isEmpty, unread.count < list.chapters.count {
                Button("Unread (\(unread.count))") { app.downloads.enqueue(series, unread); Haptics.tap() }
            }
            let remaining = notSaved(list.chapters)
            if !remaining.isEmpty {
                Button("All Remaining (\(remaining.count))") { app.downloads.enqueue(series, remaining); Haptics.tap() }
            }
            if !downloadedChapters.isEmpty {
                Button("Delete Downloads (\(downloadedChapters.count))", role: .destructive) {
                    app.downloads.deleteAll(series: series.id)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Sources

    @ViewBuilder private var sourceChips: some View {
        if let list = model.list {
            let current = entry?.progress?.sourceID ?? list.details.first?.summary.sourceID
            let chips = ForEach(list.details.filter { !$0.chapters.isEmpty }, id: \.summary.sourceID) { d in
                SourceChip(app.sourceName(d.summary.sourceID), detail: "\(d.chapters.count)",
                           selected: d.summary.sourceID == current)
            }
            let failed = ForEach(list.failures, id: \.sourceID) { f in
                SourceChip(app.sourceName(f.sourceID), detail: f.isTimeout ? "No answer" : "Failed", dot: .warn)
            }
            if wide {
                // The details column is narrow: chips wrap onto more rows instead of scrolling out of sight.
                FlowRows(spacing: 8) { chips; failed }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Sources")
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { chips; failed }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Sources")
            }
        } else {
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in Capsule().fill(Theme.surface2).frame(width: 96, height: 30) }
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
        }
    }

    // MARK: Rows

    private func numberWidth(_ list: MergedChapterList) -> CGFloat {
        let digits = list.chapters.compactMap(\.number).map { MergedChapter.format($0).count }.max() ?? 3
        return max(36, CGFloat(digits) * 9)
    }

    @ViewBuilder private func row(_ c: MergedChapter, list: MergedChapterList, numberWidth: CGFloat) -> some View {
        let progress = entry?.progress
        let isCurrent = progress?.chapterID == c.id && !(progress?.isFinished ?? true)
        let isRead = entry?.readChapters.contains(c.id) ?? false
        let dl = app.downloads.state(series: series.id, chapter: c.id)
        ChapterRow(chapter: c, kind: series.kind, numberWidth: numberWidth, isCurrent: isCurrent, isRead: isRead,
                   progress: isCurrent ? progress : nil, download: dl) {
            switch dl {
            case .none, .failed: app.downloads.enqueue(series, [c]); Haptics.tap()
            case .queued, .downloading: app.downloads.cancel(series: series.id, chapter: c.id)
            case .done: break
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            router.read(series, list: list, chapter: c, page: isCurrent ? (progress?.page ?? 0) : 0, app: app)
        }
        .accessibilityAddTraits(.isButton)
        .listRowInsets(EdgeInsets())
        .listRowBackground(isCurrent ? accent.opacity(0.18) : Theme.canvas)
        .listRowSeparatorTint(Theme.hair)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { d in d.width }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button(isRead ? "Unread" : "Read", systemImage: isRead ? "circle" : "checkmark.circle") {
                app.library.setRead([c.id], in: series, read: !isRead)
                Haptics.tap()
            }
            .tint(isRead ? Theme.surface3 : Theme.green)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if dl == .done {
                Button("Delete", systemImage: "trash", role: .destructive) { app.downloads.delete(series: series.id, chapter: c.id) }
                    .tint(Theme.red)
            } else {
                Button("Download", systemImage: "arrow.down.circle") { app.downloads.enqueue(series, [c]); Haptics.tap() }
                    .tint(Theme.accent)
            }
        }
        .contextMenu {
            Button(isRead ? "Mark as Unread" : "Mark as Read", systemImage: isRead ? "circle" : "checkmark.circle") {
                app.library.setRead([c.id], in: series, read: !isRead)
            }
            Button("Mark All Before as Read", systemImage: "checkmark.circle.badge.questionmark") {
                if let i = list.chapters.firstIndex(where: { $0.id == c.id }) {
                    app.library.setRead(list.chapters[..<i].map(\.id), in: series, read: true)
                }
            }
            if dl == .done {
                Button("Delete Download", systemImage: "trash", role: .destructive) { app.downloads.delete(series: series.id, chapter: c.id) }
            } else {
                Button("Download", systemImage: "arrow.down.circle") { app.downloads.enqueue(series, [c]) }
            }
        }
    }
}

struct ChapterRow: View {
    @Environment(\.sectionAccent) private var accent
    let chapter: MergedChapter
    var kind: MediaKind = .manga
    let numberWidth: CGFloat
    let isCurrent: Bool
    let isRead: Bool
    let progress: ReadingProgress?
    let download: DownloadState
    let onDownload: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(chapter.number.map(MergedChapter.format) ?? "–")
                .font(Theme.Font.bodyStrong)
                .monospacedDigit()
                .foregroundStyle(isCurrent ? Theme.ink : (isRead ? Theme.ink3 : Theme.ink2))
                .frame(width: numberWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.title ?? chapter.shortLabel(for: kind))
                    .font(Theme.Font.body).fontWeight(.medium)
                    .foregroundStyle(isRead && !isCurrent ? Theme.ink3 : Theme.ink)
                    .lineLimit(1)
                Text(meta)
                    .font(Theme.Font.meta)
                    .foregroundStyle(isCurrent ? accent : Theme.ink3)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .frame(minHeight: 58)
        .accessibilityElement(children: .combine)
    }

    private var meta: String {
        if let p = progress { return p.positionLabel }
        if case .downloading(let f) = download { return "Downloading \(Int(f * 100))%" }
        if download == .queued { return "Waiting to download" }
        if case .failed = download { return "Download failed, tap to retry" }
        if download == .done { return isRead ? "Read, Downloaded" : "Downloaded" }
        if isRead { return "Read" }
        if let d = chapter.options.lazy.compactMap(\.uploadedAt).first { return Formatters.day.string(from: d) }
        return ""
    }

    @ViewBuilder private var trailing: some View {
        Button(action: onDownload) {
            Group {
                switch download {
                case .downloading(let f):
                    ZStack {
                        Circle().stroke(Theme.ink3.opacity(0.4), lineWidth: 2)
                        Circle().trim(from: 0, to: max(f, 0.04)).stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        RoundedRectangle(cornerRadius: 1).fill(accent).frame(width: 6, height: 6)
                    }
                    .frame(width: 18, height: 18)
                case .queued:
                    Image(systemName: "clock").foregroundStyle(Theme.ink3)
                case .failed:
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.orange)
                case .done:
                    Image(systemName: isRead ? "checkmark.circle" : "arrow.down.circle.fill")
                        .foregroundStyle(isRead ? Theme.green : accent)
                case .none:
                    if isRead {
                        Image(systemName: "checkmark.circle").foregroundStyle(Theme.green)
                    } else {
                        Image(systemName: "arrow.down.circle").foregroundStyle(isCurrent ? accent : Theme.ink3)
                    }
                }
            }
            .font(.system(size: 18))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(downloadLabel)
    }

    private var downloadLabel: String {
        switch download {
        case .none: "Download"
        case .queued, .downloading: "Cancel download"
        case .done: "Downloaded"
        case .failed: "Retry download"
        }
    }
}

struct SkeletonChapterRow: View {
    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 5).fill(Theme.surface2).frame(width: 30, height: 12)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 6).fill(Theme.surface2).frame(width: 140, height: 12)
                RoundedRectangle(cornerRadius: 5).fill(Theme.surface).frame(width: 80, height: 10)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(height: 58)
        .accessibilityHidden(true)
    }
}
