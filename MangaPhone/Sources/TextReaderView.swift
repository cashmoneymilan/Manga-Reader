import SwiftUI
import UIKit
import MangaCore
import MangaKit

/// Light-novel reader for iPhone: swipe between TextKit pages (or scroll one column), Dark / Sepia / Light
/// paper, Apple Books style text settings, chapter list and previous / next chapter in the bottom bar.
struct TextReaderContent: View {
    @Bindable var model: ReaderModel
    let resumeSource: SourceID?
    let resumePage: Int
    let close: () -> Void
    @Environment(AppModel.self) private var app

    @State private var pager = TextPager()
    @State private var controls = true
    @State private var selection = 0
    @State private var showAppearance = false
    @State private var showChapters = false
    @State private var scrollPara: Int?
    @State private var autoHide: Task<Void, Never>?

    private var s: TextReaderSettings { app.textSettings }
    private var paper: ReaderPaper { s.paper }
    private var showControls: Bool { controls || model.phase != .ready }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                switch model.phase {
                case .loading:
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("Loading \(model.chapter.shortLabel)…").font(Theme.Font.body).foregroundStyle(paper.ink2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed:
                    failedView
                case .ready:
                    if s.layout == .scroll { scroll(geo.size) } else { paged(geo.size) }
                }
            }
            .onChange(of: layoutKey(geo.size), initial: true) { _, _ in relayout(geo.size) }
        }
        .background(paper.background.ignoresSafeArea())
        .environment(\.colorScheme, paper.scheme)
        .overlay(alignment: .top) { if showControls { topBar.transition(.opacity) } }
        .overlay(alignment: .bottom) {
            VStack(spacing: 12) {
                if let notice = model.notice { toast(notice).transition(.move(edge: .bottom).combined(with: .opacity)) }
                if showControls && model.phase == .ready { bottomBar.transition(.opacity) }
            }
        }
        .animation(.easeOut(duration: 0.2), value: showControls)
        .animation(.easeInOut(duration: 0.2), value: paper)
        .animation(.snappy, value: model.notice)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .sheet(isPresented: $showAppearance) {
            @Bindable var app = app
            TextAppearancePanel(settings: $app.textSettings)
                .padding(.horizontal, 20).padding(.top, 24)
                .frame(maxHeight: .infinity, alignment: .top)
                .presentationDetents([.height(500)])
                .presentationBackground(Theme.surface)
                .presentationDragIndicator(.visible)
                .environment(\.colorScheme, .dark)
        }
        .sheet(isPresented: $showChapters) {
            NavigationStack {
                ChapterJumpList(chapters: model.chapters, currentID: model.chapter.id, isRead: isRead) { c in
                    showChapters = false
                    Task { await model.open(c) }
                }
                .navigationTitle("Chapters")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showChapters = false } } }
                .background(Theme.canvas)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(Theme.canvas)
            .environment(\.colorScheme, .dark)
        }
        .task { await start() }
        .task(id: model.notice) {
            guard model.notice != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { model.notice = nil }
        }
        .onChange(of: model.phase) { _, phase in if phase == .ready { scheduleAutoHide() } }
        .onChange(of: model.chapter.id) { _, _ in scrollPara = nil }
        .onChange(of: pager.page) { _, p in if selection != p { selection = p } }
        .onChange(of: selection) { _, sel in
            guard model.phase == .ready, let count = pager.pagination?.count, count > 0 else { return }
            if sel >= count { reachedEnd() } else if sel != pager.page { pager.go(to: sel, model) }
        }
    }

    /// Same resume rule as the image reader: reopen on the source the position was saved with.
    private func start() async {
        if let src = resumeSource, !model.isSaved, model.chapterSources.contains(src) {
            model.page = resumePage
            await model.switchSource(src)
            if model.phase == .failed { await model.load() }
        } else {
            await model.load()
        }
    }

    // MARK: Layout

    private let topInset: CGFloat = 36
    private let bottomInset: CGFloat = 34

    private func column(_ size: CGSize) -> CGSize {
        let inset = s.margins.inset(width: size.width) + 4
        return CGSize(width: max(120, min(size.width - inset * 2, CGFloat(s.size) * 34)),
                      height: max(120, size.height - topInset - bottomInset))
    }

    private func layoutKey(_ size: CGSize) -> String {
        "\(model.chapter.id)|\(model.phase)|\(model.source?.rawValue ?? "")|\(Int(size.width))x\(Int(size.height))|\(s.face)\(s.size)\(s.spacing)\(s.paper)\(s.margins)\(s.justified)\(s.layout)"
    }

    private func relayout(_ size: CGSize) {
        guard model.phase == .ready, s.layout == .paged else { return }
        pager.layout(model, settings: s, column: column(size), columns: 1)
        selection = pager.page
    }

    // MARK: Paged

    private func paged(_ size: CGSize) -> some View {
        let col = column(size)
        return Group {
            if let p = pager.pagination {
                TabView(selection: $selection) {
                    ForEach(0..<p.count, id: \.self) { i in
                        VStack(spacing: 0) {
                            Color.clear.frame(height: topInset)
                            TextPageView(pagination: p, page: i).frame(width: col.width, height: col.height)
                            HStack {
                                Text(i == 0 ? "" : Fmt.chapterShort(model.chapter)).lineLimit(1)
                                Spacer()
                                Text("\(i + 1) of \(p.count)").monospacedDigit()
                            }
                            .font(Theme.Font.meta).foregroundStyle(paper.ink2)
                            .frame(width: col.width, height: bottomInset)
                            .opacity(showControls ? 0 : 1)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(paper.background)
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { pt in tapped(pt.x / max(size.width, 1)) }
                        .tag(i)
                    }
                    endPage.tag(p.count)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .id(ObjectIdentifier(p))
            }
        }
    }

    private var endPage: some View {
        VStack(spacing: 10) {
            if model.hasNext, let i = model.index {
                ProgressView()
                Text("Opening \(model.chapters[i + 1].shortLabel)…").font(Theme.Font.body).foregroundStyle(paper.ink2)
            } else {
                Image(systemName: "checkmark.circle").font(.system(size: 36, weight: .light)).foregroundStyle(Theme.green)
                Text("You're caught up").font(Theme.Font.section).foregroundStyle(paper.ink)
                Text("\(model.chapter.shortLabel) is the latest chapter.").font(Theme.Font.body).foregroundStyle(paper.ink2)
                Button("Back to Series", action: close).buttonStyle(PillButtonStyle()).padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(paper.background)
    }

    /// Edges turn pages (like Apple Books), the middle shows or hides the controls.
    private func tapped(_ x: CGFloat) {
        if x < 0.28 { back() } else if x > 0.72 { forward() } else { controls.toggle(); if controls { scheduleAutoHide() } }
    }

    private func forward() {
        guard let count = pager.pagination?.count else { return }
        controls = false
        withAnimation(.easeOut(duration: 0.22)) { selection = min(selection + 1, count) }
    }

    private func back() {
        controls = false
        if selection > 0 { withAnimation(.easeOut(duration: 0.22)) { selection -= 1 } }
        else if model.hasPrevious { Task { await model.previousChapter(toEnd: true) } }
    }

    private func reachedEnd() {
        guard model.hasNext else { controls = true; return }
        Task { await model.nextChapter() }
    }

    // MARK: Scroll

    private func scroll(_ size: CGSize) -> some View {
        let paras = model.paragraphs
        let offsets = charOffsets(paras)
        let width = min(size.width - s.margins.inset(width: size.width) * 2, CGFloat(s.size) * 34)
        let heading = TextComposer.heading(for: model.chapter)
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: CGFloat(s.size) * 0.95) {
                VStack(spacing: 8) {
                    if let k = heading.kicker {
                        Text(k.uppercased()).font(.system(size: max(11, s.size * 0.62), weight: .semibold)).kerning(1.6).foregroundStyle(paper.ink2)
                    }
                    Text(heading.title).font(Font(s.face.font(s.size * 1.4, bold: true))).foregroundStyle(paper.ink).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.top, 72).padding(.bottom, CGFloat(s.size) * 1.4)
                ForEach(paras.indices, id: \.self) { i in
                    Text(TextComposer.swiftUIText(paras[i], settings: s))
                        .foregroundStyle(paper.ink)
                        .lineSpacing(CGFloat(s.size) * (s.spacing.lineHeight - 1))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(i)
                }
                VStack(spacing: 12) {
                    Text("End of \(model.chapter.shortLabel)").font(Theme.Font.bodyStrong).foregroundStyle(paper.ink2)
                    if model.hasNext {
                        Button("Next Chapter") { Task { await model.nextChapter() } }.buttonStyle(PillButtonStyle(primary: true))
                    } else {
                        Text("You're caught up.").font(Theme.Font.body).foregroundStyle(paper.ink2)
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 80).id(paras.count)
            }
            .frame(width: max(width, 200))
            .frame(maxWidth: .infinity)
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrollPara, anchor: .top)
        .onTapGesture { controls.toggle(); if controls { scheduleAutoHide() } }
        .onScrollPhaseChange { _, phase in if phase == .interacting { controls = false } }
        .onChange(of: scrollPara) { _, i in
            guard let i, model.phase == .ready, let total = offsets.last, total > 0 else { return }
            model.fraction = i >= paras.count - 1 ? 1 : Double(offsets[min(i, offsets.count - 1)]) / Double(total)
        }
        .onAppear {
            guard let total = offsets.last, total > 0, model.fraction > 0.001 else { return }
            let target = Int(model.fraction * Double(total))
            scrollPara = offsets.firstIndex { $0 > target }.map { max($0 - 1, 0) } ?? max(paras.count - 1, 0)
        }
    }

    private func charOffsets(_ paras: [String]) -> [Int] {
        var out: [Int] = [], n = 0
        for p in paras { out.append(n); n += p.count + 1 }
        out.append(n)
        return out
    }

    // MARK: Bars

    private func scheduleAutoHide() {
        autoHide?.cancel()
        autoHide = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, model.phase == .ready, !showAppearance, !showChapters { controls = false }
        }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            PaperIcon(icon: "chevron.left", label: "Close reader", paper: paper, action: close)
            VStack(spacing: 2) {
                Text(model.series.title).font(Theme.Font.bodyStrong).foregroundStyle(paper.ink).lineLimit(1)
                Text(subtitle).font(Theme.Font.meta).foregroundStyle(paper.ink2).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            PaperIcon(icon: "list.bullet", label: "Chapters", paper: paper) { showChapters = true }
            PaperIcon(icon: "textformat.size", label: "Text and theme", paper: paper) { showAppearance = true }
            sourceMenu
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 30)
        .background(
            LinearGradient(stops: [.init(color: paper.background, location: 0.86), .init(color: paper.background.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: [.top, .horizontal]).allowsHitTesting(false)
        )
    }

    private var subtitle: String {
        let ch = Fmt.chapterShort(model.chapter)
        if model.phase != .ready || model.sourceName.isEmpty { return ch }
        return "\(ch), \(model.isSaved ? "Downloaded" : model.sourceName)"
    }

    private var sourceMenu: some View {
        Menu {
            Section("Source") {
                ForEach(model.chapterSources, id: \.self) { id in
                    Button { Task { await model.switchSource(id) } } label: {
                        Label(app.sourceName(id), systemImage: id == model.source ? "checkmark" : statusIcon(model.sourceStatus[id] ?? .untried))
                        Text(statusText(model.sourceStatus[id] ?? .untried))
                    }
                }
            }
        } label: {
            PaperIconLabel(icon: "ellipsis", paper: paper)
        }
        .accessibilityLabel("Source")
    }

    private func statusText(_ s: ReaderModel.SourceStatus) -> String {
        switch s {
        case .untried: "Not tried"; case .failed: "Didn't load"; case .loaded: "Loaded"; case .saved: "Downloaded"
        }
    }

    private func statusIcon(_ s: ReaderModel.SourceStatus) -> String {
        switch s { case .untried: "circle"; case .failed: "exclamationmark.triangle"; case .loaded, .saved: "circle.fill" }
    }

    private func isRead(_ c: MergedChapter) -> Bool {
        guard let e = app.library.entry(model.series.id) else { return false }
        if e.readChapters.contains(c.id) { return true }
        if let t = e.readThrough, let n = c.number, n < t { return true }
        return false
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                chapterButton(next: false)
                if s.layout == .paged, pager.count > 1 {
                    Slider(value: Binding(get: { Double(min(selection, pager.count - 1)) },
                                          set: { selection = Int($0.rounded()) }),
                           in: 0...Double(pager.count - 1), step: 1)
                        .tint(paper.ink.opacity(0.75))
                        .accessibilityLabel("Page")
                        .accessibilityValue("\(min(selection, pager.count - 1) + 1) of \(pager.count)")
                } else {
                    Spacer()
                }
                chapterButton(next: true)
            }
            Text(positionLabel).font(Theme.Font.meta).monospacedDigit().foregroundStyle(paper.ink2)
        }
        .foregroundStyle(paper.ink)
        .padding(.horizontal, 10)
        .padding(.top, 36)
        .padding(.bottom, 6)
        .background(
            LinearGradient(stops: [.init(color: paper.background.opacity(0), location: 0), .init(color: paper.background, location: 0.45)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: [.bottom, .horizontal]).allowsHitTesting(false)
        )
    }

    private var positionLabel: String {
        if s.layout == .scroll { return "\(Int((model.fraction * 100).rounded()))% of \(model.chapter.shortLabel)" }
        guard pager.count > 0 else { return "" }
        var parts = ["Page \(min(selection, pager.count - 1) + 1) of \(pager.count)"]
        if let m = pager.minutesLeft { parts.append("\(m) min left in chapter") }
        return parts.joined(separator: " · ")
    }

    private func chapterButton(next: Bool) -> some View {
        let enabled = next ? model.hasNext : model.hasPrevious
        return Button {
            Task { if next { await model.nextChapter() } else { await model.previousChapter() } }
        } label: {
            Image(systemName: next ? "chevron.right.2" : "chevron.left.2")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled).opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(next ? "Next chapter" : "Previous chapter")
    }

    private func toast(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.left.arrow.right").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.orange)
            Text(text).font(Theme.Font.body).fontWeight(.medium).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 36/255, green: 38/255, blue: 44/255).opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 15, y: 10)
        .padding(.horizontal, 16)
        .onTapGesture { model.notice = nil }
    }

    private var failedView: some View {
        let n = max(model.chapterSources.count, 1)
        return VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 36, weight: .light)).foregroundStyle(Theme.orange)
            Text("Couldn't load \(model.chapter.shortLabel)").font(Theme.Font.section).foregroundStyle(paper.ink)
            Text(n == 1 ? "The only source for this chapter couldn't load it." : "None of the \(n) sources could load this chapter.")
                .font(Theme.Font.body).foregroundStyle(paper.ink2).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("Try Again") { Task { await model.load() } }.buttonStyle(PillButtonStyle(primary: true))
                if model.hasNext { Button("Next Chapter") { Task { await model.nextChapter() } }.buttonStyle(PillButtonStyle()) }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum Fmt {
    static func chapterShort(_ c: MergedChapter) -> String {
        c.number.map { "Ch. \(MergedChapter.format($0))" } ?? c.displayTitle
    }
}

/// Round icon in the paper's ink (44 pt target).
private struct PaperIcon: View {
    let icon: String
    let label: String
    let paper: ReaderPaper
    let action: () -> Void
    var body: some View {
        Button(action: action) { PaperIconLabel(icon: icon, paper: paper) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}

private struct PaperIconLabel: View {
    let icon: String
    let paper: ReaderPaper
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(paper.ink)
            .frame(width: 38, height: 38)
            .background(Circle().fill(paper.ink.opacity(0.08)))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}
