import SwiftUI
import MangaCore
import MangaKit

/// All sources at once, one result per series (mockup #s4).
struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @FocusState private var focused: Bool

    private var state: SearchState { nav.search }

    var body: some View {
        @Bindable var state = state
        PageScroll(top: 32) {
            VStack(alignment: .leading, spacing: 0) {
                field($state.query).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 0) { results }
                    .frame(maxWidth: 1000, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
            }
        }
        .onAppear { focused = true }
        .onChange(of: nav.focusSearch) { _, _ in focused = true }
        .task(id: state.query) {
            // Debounce typing by 400 ms.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            state.run(app, query: state.query)
        }
    }

    private func field(_ text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
            TextField("", text: text, prompt: Text("Search every source").foregroundStyle(Theme.ink3))
                .textFieldStyle(.plain)
                .font(Theme.Font.body.weight(.medium))
                .focused($focused)
                .onSubmit { state.run(app, query: text.wrappedValue) }
            if state.loading {
                ProgressView().controlSize(.small)
            }
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = ""; focused = true } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink2)
                        .frame(width: 18, height: 18).background(Circle().fill(Theme.surface3))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Clear").accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .frame(width: 560, height: 44)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? Theme.accent.opacity(0.6) : Theme.hair2, lineWidth: focused ? 1 : 0.5))
    }

    @ViewBuilder private var results: some View {
        let q = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            EmptyMessage(icon: "magnifyingglass", title: "Search every source at once",
                         message: "Every manga and light-novel source is searched together. Each series shows up once, with every source that has it.")
        } else if let report = state.report, !(state.loading && report.query != q) {
            if !report.failures.isEmpty {
                NoticeBar(noticeText(report), action: "Try Again") { state.retry(app) }.padding(.bottom, 24)
            }
            let kinds = MediaKind.present(in: report.matches)
            if kinds.count > 1 {
                SlidingSegmented(options: [(Optional<MediaKind>.none, "All")] + kinds.map { (Optional($0), $0.shelfLabel) },
                                 selection: Binding(get: { state.kind }, set: { state.setKind($0, app) }))
                    .padding(.bottom, 24)
            }
            let matches = state.matches
            if matches.isEmpty {
                EmptyMessage(icon: "questionmark.circle", title: "No results for “\(report.query)”",
                             message: report.failures.isEmpty ? "None of the sources has a series by that name. Check the spelling or try the original title."
                                                              : "The sources that answered don't have it. Try again in a moment.")
            } else {
                SectionHeader(title: "Top Result").padding(.bottom, 12)
                TopResultCard(match: matches[0], list: state.topList?.series.id == matches[0].id ? state.topList : nil)
                if matches.count > 1 {
                    SectionHeader(title: "Other Results", note: "\(matches.count - 1)").padding(.top, 28).padding(.bottom, 12)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.coverWidth, maximum: Metrics.coverWidth + 20), spacing: Metrics.rowGap, alignment: .top)],
                              alignment: .leading, spacing: 28) {
                        ForEach(matches.dropFirst()) { m in
                            Button { nav.open(m) } label: {
                                SeriesCard(cover: m.coverURL, title: m.title, meta: sourcesLine(m), width: nil, kind: m.kind)
                            }
                            .buttonStyle(.plain)
                            .rightClickMenu {
                                [.button("Open Series", icon: "rectangle.stack") { nav.open(m) },
                                 .button("Read", icon: "book") { nav.read(m) },
                                 .button(app.library.isFollowed(m.id) ? "Unfollow" : "Follow", icon: "plus.circle") {
                                     app.library.follow(m, !app.library.isFollowed(m.id))
                                 }]
                            }
                        }
                    }
                }
            }
        } else {
            // Loading: grey cards.
            SectionHeader(title: "Top Result", note: "searching \(app.sourceNames.count) sources").padding(.bottom, 12)
            HStack(alignment: .top, spacing: 24) {
                RoundedRectangle(cornerRadius: Theme.coverRadius).fill(Theme.surface2).frame(width: 150, height: 225)
                VStack(alignment: .leading, spacing: 12) {
                    SkeletonBar(width: 200, height: 12); SkeletonBar(width: 280, height: 28)
                    SkeletonBar(width: 520, height: 12); SkeletonBar(width: 420, height: 12)
                }
                Spacer()
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous).fill(Theme.surface))
            SectionHeader(title: "Other Results", note: "loading").padding(.top, 28).padding(.bottom, 12)
            HStack(spacing: 24) { ForEach(0..<4, id: \.self) { _ in SkeletonCard() } }
        }
    }

    private func sourcesLine(_ m: SeriesMatch) -> String {
        let names = m.sourceIDs.map(app.sourceName)
        return names.count > 2 ? "\(names.count) sources" : names.joined(separator: ", ")
    }

    private func noticeText(_ r: SearchReport) -> String {
        let names = r.failures.map { app.sourceName($0.sourceID) }
        let who = ListFormatter.localizedString(byJoining: names)
        let verb = r.failures.allSatisfy(\.isTimeout) ? "didn't answer in time" : "didn't answer"
        let total = app.sourceNames.count
        let ok = total - r.failures.count
        return "\(who) \(verb), so these results come from \(ok) of \(total) sources."
    }
}

/// The exact or best match, with facts, description, per-source counts, Read and Follow.
struct TopResultCard: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let match: SeriesMatch
    let list: MergedChapterList?

    private var series: SeriesMatch { list?.series ?? match }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            Button { nav.open(series) } label: {
                CoverView(series.coverURL).frame(width: 150).overlay(alignment: .bottomLeading) { KindBadge(series.kind) }
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 0) {
                if let list {
                    Text(Fmt.facts(list)).font(Theme.Font.meta).foregroundStyle(Theme.ink2)
                } else {
                    SkeletonBar(width: 220, height: 12)
                }
                Button { nav.open(series) } label: {
                    Text(series.title).font(Theme.Font.title).lineLimit(2).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain).padding(.vertical, 8)
                if let text = list?.details.first(where: { !($0.description ?? "").isEmpty })?.description {
                    Text(text.trimmingCharacters(in: .whitespacesAndNewlines)).font(Theme.Font.body).foregroundStyle(Theme.ink2)
                        .lineSpacing(4).lineLimit(3).frame(maxWidth: 620, alignment: .leading)
                } else if list == nil {
                    VStack(alignment: .leading, spacing: 8) { SkeletonBar(width: 560, height: 12); SkeletonBar(width: 400, height: 12) }
                }
                SourceChipsRow(series: series, list: list, highlightFirst: false).padding(.top, 16)
                Spacer(minLength: 20)
                HStack(spacing: 8) {
                    readButton
                    let on = app.library.isFollowed(series.id)
                    Button {
                        app.library.follow(series, !on)
                        if !on, let list, !list.chapters.isEmpty { app.library.recordChapters(list, markSeen: true) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: on ? "checkmark.circle" : "plus").foregroundStyle(on ? Theme.accent : .white)
                            Text(on ? "Following" : "Follow")
                        }
                    }
                    .buttonStyle(CapsuleButtonStyle(height: 40, padding: 20))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
    }

    @ViewBuilder private var readButton: some View {
        if let list, let next = app.nextChapter(in: list) {
            let resuming = app.library.entry(series.id)?.progress.map { $0.chapterID == next.chapter.id && !$0.isFinished } ?? false
            Button { nav.read(series, chapterID: next.chapter.id, page: next.page) } label: {
                Label((resuming ? "Continue " : "Read ") + next.chapter.shortLabel(for: series.kind), systemImage: "book")
            }
            .buttonStyle(CapsuleButtonStyle(primary: true, height: 40, padding: 24))
        } else {
            Button { nav.read(series) } label: { Label("Read", systemImage: "book") }
                .buttonStyle(CapsuleButtonStyle(primary: true, height: 40, padding: 24))
        }
    }
}
