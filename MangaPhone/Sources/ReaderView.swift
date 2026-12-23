import SwiftUI
import UIKit
import MangaCore
import MangaKit

/// Full-screen reader: paged (right to left by default) or vertical scroll, with source fallback.
struct ReaderView: View {
    let request: ReaderRequest
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ReaderModel?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model {
                if model.isText {
                    TextReaderContent(model: model, resumeSource: request.source, resumePage: request.page, close: close)
                } else {
                    ReaderContent(model: model, resumeSource: request.source, resumePage: request.page, close: close)
                }
            } else {
                ProgressView().tint(.white)
            }
        }
        .statusBarHidden(true)
        // Folding or unfolding while reading: re-check orientations (RootView is off screen under the reader).
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in AppDelegate.refreshOrientations() }
        .onAppear {
            if model == nil {
                var r = request
                #if DEBUG
                r = DebugHooks.breakSources(r)
                #endif
                // Webtoons open in vertical scroll, comics left to right (remembered per kind).
                app.useReaderSettings(for: r.series.kind, pageMode: .single)
                let m = ReaderModel(app: app, series: r.series, chapters: r.chapters, start: r.start,
                                    page: r.page, source: r.source, initialPages: r.initialPages)
                m.onSessionChange = { session in ActiveReaderSession.save(session) }
                model = m
            }
            UIApplication.shared.isIdleTimerDisabled = true
            AppDelegate.allowRotation(true)
            #if DEBUG
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { DebugHooks.rotateIfAsked() }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if (phase == .background || phase == .inactive), let model, model.phase == .ready {
                ActiveReaderSession.save(model.currentSession)
            }
        }
        .onDisappear {
            model?.cancelPreloads()
            UIApplication.shared.isIdleTimerDisabled = false
            AppDelegate.allowRotation(false)
        }
    }

    private func close() { router.closeReader() }
}

private struct ReaderContent: View {
    @Bindable var model: ReaderModel
    let resumeSource: SourceID?
    let resumePage: Int
    let close: () -> Void
    @Environment(AppModel.self) private var app
    @State private var controls = true
    @State private var selection = 0
    /// Bumps on programmatic page turns (taps, keys, slider) so UIPageViewController animates smoothly.
    @State private var programmaticTurnID = 0
    @State private var dragPage: Double?
    @State private var sliding = false
    /// The reader's container. Any change (rotation, fold/unfold) updates two-page spread layout.
    @State private var size: CGSize = .zero
    @State private var autoHide: Task<Void, Never>?
    @State private var showChapters = false
    /// Width / height of the pages seen so far, so already-joined spreads are shown alone.
    @State private var aspects: [Int: Double] = [:]
    /// Shapes learned while reading wait here and are applied once a page turn has finished: changing view state in
    /// the middle of a swipe redraws the pager and can snap it back a page (7 Nov: "it scrolls forward then backwards").
    @State private var pendingAspects = AspectBuffer()
    /// The chapter (and source) the pager's `selection` has been set for. A new chapter's pager waits on black until
    /// then, so it never opens on the old chapter's page number and visibly jumps (7 Nov: "glitching" between chapters).
    @State private var syncedFor = ""
    /// Spreads already reached in this chapter; they keep their pairs when page shapes arrive later.
    @State private var fixedSpreads: [PageSpread] = []
    @AppStorage("readerTwoPages") private var twoPagesSetting = true
    /// Press and hold a page edge to keep turning (12 Nov: replaced the on-screen thumb buttons).
    @State private var holdRepeater: Task<Void, Never>?

    private var rtl: Bool { app.settings.direction == .rightToLeft }
    private var vertical: Bool { app.settings.mode == .vertical }

    // MARK: Spreads
    // `selection` is the first page of the spread on screen (pages.count = the end page). `model.page` stays a page
    // index for progress and chapter ends; inside a spread it may be either page.

    /// Two pages side by side like a printed book: wider than tall and at least 600 pt (unfolded Duo sideways).
    private var twoPages: Bool {
        twoPagesSetting && !vertical && size.width > size.height && size.width >= 600
    }

    private var spreads: [PageSpread] {
        let activeAspects = syncedFor == pagerKey ? aspects : [:]
        let activeFixed = syncedFor == pagerKey ? fixedSpreads : []
        return PageSpreads.spreads(pages: Array(model.pages.indices), aspects: activeAspects, paired: twoPages, fixed: activeFixed)
    }

    /// Position of `page` in `spreads`; the end page is `spreads.count`.
    private func spreadIndex(of page: Int, in s: [PageSpread]) -> Int {
        page >= model.pages.count ? s.count : PageSpreads.index(of: page, in: s) ?? 0
    }

    /// The selection that shows `page`.
    private func spreadStart(of page: Int) -> Int {
        let s = spreads
        let i = spreadIndex(of: page, in: s)
        return i < s.count ? s[i].start : model.pages.count
    }

    var body: some View {
        ZStack {
            switch model.phase {
            case .loading:
                VStack(spacing: 12) {
                    ProgressView().tint(.white).controlSize(.large)
                    Text("Loading \(model.chapter.shortLabel(for: model.kind))…").font(Theme.Font.body).foregroundStyle(Theme.ink3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { controls.toggle() }
            case .failed:
                failedView
            case .ready:
                if vertical {
                    VerticalReader(model: model, onTap: { controls.toggle() })
                } else {
                    pager
                }
            }
        }
        .ignoresSafeArea()
        .background { if !vertical && model.phase == .ready && !model.pages.isEmpty { pageKeys } }
        .overlay(alignment: .top) { if showControls { topBar.transition(.opacity) } }
        .overlay(alignment: .bottom) {
            VStack(spacing: 12) {
                if let notice = model.notice { toast(notice).transition(.move(edge: .bottom).combined(with: .opacity)) }
                if showControls && model.phase == .ready && !model.pages.isEmpty { bottomBar.transition(.opacity) }
            }
        }
        .animation(.easeOut(duration: 0.2), value: showControls)
        .animation(.snappy, value: model.notice)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .task { await start() }
        .task(id: model.notice) {
            guard model.notice != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { model.notice = nil }
        }
        .onChange(of: model.page) { _, p in
            let start = spreadStart(of: p)
            if selection != start { selection = start }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .ready { selection = spreadStart(of: model.page); scheduleAutoHide() }
        }
        // Pairs change when the screen turns or folds, or a page turns out to be wide: keep the same page on screen.
        .onChange(of: spreads) { _, _ in
            guard model.phase == .ready, selection < model.pages.count else { return }
            let start = spreadStart(of: model.page)
            if selection != start { selection = start }
        }
        .onChange(of: "\(model.chapter.id)|\(model.source?.rawValue ?? "")") {
            holdRepeater?.cancel()
            holdRepeater = nil
            aspects = [:]
            pendingAspects.values = [:]
            fixedSpreads = []
        }
        .onChange(of: pagerKey, initial: true) { _, newKey in
            guard model.phase == .ready, !model.pages.isEmpty else { return }
            applyPendingAspects()
            let all = PageSpreads.spreads(pages: Array(model.pages.indices), aspects: [:], paired: twoPages, fixed: [])
            let at = spreadIndex(of: model.page, in: all)
            selection = at < all.count ? all[at].start : model.pages.count
            if twoPages, at < all.count { fixedSpreads = Array(all.prefix(at + 1)) }
            syncedFor = newKey
        }
        .onChange(of: twoPages) { fixedSpreads = [] }
        .task(id: "\(model.page)|\(twoPages)|\(model.phase == .ready)|\(model.pages.count)") { await measureAhead() }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { s in size = s }
    }

    private func applyPendingAspects() {
        guard twoPages, !pendingAspects.values.isEmpty else { return }
        let merged = aspects.merging(pendingAspects.values) { _, new in new }
        pendingAspects.values = [:]
        if merged != aspects { aspects = merged }
    }

    /// Learns the shape of the next few pages before they're paired, so a wide page gets a spread of its own
    /// before it comes up instead of the pairs shifting while you read.
    private func measureAhead() async {
        guard twoPages, model.phase == .ready else { return }
        let pages = model.pages
        let loader = model.app.imageLoader
        for i in pages.indices where i >= model.page && i <= model.page + 14 && aspects[i] == nil && pendingAspects.values[i] == nil {
            guard let img = try? await loader.image(pages[i].imageURL, headers: pages[i].headers.isEmpty ? nil : pages[i].headers),
                  !Task.isCancelled else { continue }
            if img.size.height > 0 { pendingAspects.values[i] = img.size.width / img.size.height }
        }
    }

    /// Opens on the source the user was last reading this chapter on (page numbers differ between sources),
    /// unless the chapter is downloaded or restored from cached session pages.
    private func start() async {
        await model.load()
        if model.phase == .failed, let src = resumeSource, !model.isSaved, model.chapterSources.contains(src) {
            await model.switchSource(src)
        }
    }


    private var pagerKey: String { "\(model.chapter.id)|\(model.source?.rawValue ?? "")|\(model.pages.count)" }

    private var showControls: Bool { controls || model.phase != .ready }

    private func scheduleAutoHide() {
        autoHide?.cancel()
        autoHide = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, model.phase == .ready { controls = false }
        }
    }

    // MARK: Paged

    /// Native UIPageViewController pager: immune to SwiftUI ScrollView RTL snap-backs and LazyHStack layout shifts.
    /// Chapter transitions only fire from real completed user drags (didFinishAnimating), never programmatic updates.
    private var pager: some View {
        let all = spreads
        let activeSelection = syncedFor == pagerKey ? selection : spreadStart(of: model.page)
        let currentSlot = spreadIndex(of: activeSelection, in: all)
        let prevLabel: String? = model.hasPrevious ? model.index.map { "Opening \(model.chapters[$0 - 1].shortLabel)…" } : nil
        return PageControllerPager(
            chapterKey: pagerKey,
            rtl: rtl,
            spreads: all,
            pages: model.pages,
            direction: app.settings.direction,
            currentSlot: currentSlot,
            programmaticTurnID: programmaticTurnID,
            previousLabel: prevLabel,
            model: model,
            close: close,
            onTap: { x in tapped(x) },
            onHold: { x, down in held(x, down) },
            onAspect: { i, a in if twoPages, aspects[i] != a { pendingAspects.values[i] = a } },
            onUserTurn: { slot in handleUserTurn(to: slot) }
        )
        .ignoresSafeArea()
        .background(Color.black)
    }

    private func handleUserTurn(to slot: Int) {
        if slot < 0 {
            guard model.phase == .ready, !model.isTransitioning, model.hasPrevious else { return }
            if !model.previousChapterIfReady(toEnd: true) {
                Task { await model.previousChapter(toEnd: true) }
            }
            return
        }
        let all = spreads
        if slot < all.count {
            let spread = all[slot]
            if !spread.contains(model.page) { model.page = spread.start }
            selection = spread.start
            if twoPages, slot >= fixedSpreads.count { fixedSpreads = Array(all.prefix(slot + 1)) }
            applyPendingAspects()
        } else {
            selection = model.pages.count
            reachedEnd()
        }
    }

    /// Hardware keyboard (iPad): the arrow keys turn the way the pages travel (in a right-to-left book ← is the next
    /// page), Space is the next page and Shift-Space the previous one.
    private var pageKeys: some View {
        PageKeyCommands(onLeft: { rtl ? forward() : back() }, onRight: { rtl ? back() : forward() },
                        onNext: { forward() }, onPrevious: { back() })
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// x is 0…1 across the page. Edges turn pages, the middle toggles controls.
    private func tapped(_ x: CGFloat) {
        if x < 0.3 { rtl ? forward() : back() } else if x > 0.7 { rtl ? back() : forward() } else { controls.toggle() }
    }

    /// Holding an edge turns once straight away, then again every 0.4 s until the finger lifts. Stops at the
    /// chapter's end page and gives up after 80 turns in case a lift is ever missed.
    private func held(_ x: CGFloat, _ down: Bool) {
        holdRepeater?.cancel()
        holdRepeater = nil
        guard down, x < 0.3 || x > 0.7 else { return }
        let ahead = (x > 0.7) != rtl
        holdRepeater = Task { @MainActor in
            let tick = UIImpactFeedbackGenerator(style: .light)
            for _ in 0..<80 {
                if Task.isCancelled { return }
                if ahead {
                    guard spreadIndex(of: selection, in: spreads) < spreads.count - 1 else { return }
                    forward()
                } else {
                    guard spreadIndex(of: selection, in: spreads) > 0 else { return }
                    back()
                }
                tick.impactOccurred()
                try? await Task.sleep(for: .seconds(0.4))
            }
        }
    }

    /// One tap turns a whole spread.
    private func forward() {
        let s = spreads, i = spreadIndex(of: selection, in: s)
        guard i < s.count else { return }
        if i + 1 < s.count {
            let next = s[i + 1].start
            model.page = next
            selection = next
            programmaticTurnID += 1
        } else {
            selection = model.pages.count
            programmaticTurnID += 1
            reachedEnd()
        }
    }

    private func back() {
        let s = spreads, i = spreadIndex(of: selection, in: s)
        if i > 0 {
            let prev = s[i - 1].start
            model.page = prev
            selection = prev
            programmaticTurnID += 1
        } else if model.hasPrevious, !model.isTransitioning {
            if !model.previousChapterIfReady(toEnd: true) {
                Task { await model.previousChapter(toEnd: true) }
            }
        }
    }

    private func reachedEnd() {
        guard model.phase == .ready, !model.isTransitioning, model.hasNext else { controls = true; return }
        if !model.nextChapterIfReady() {
            Task { await model.nextChapter() }
        }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 8) {
            RoundButton(icon: "chevron.left", label: "Close reader", action: close)
            VStack(spacing: 2) {
                Text(model.series.title).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                Text(subtitle).font(Theme.Font.meta).foregroundStyle(Theme.ink2).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            RoundButton(icon: "list.bullet", label: model.kind.chaptersWord) { showChapters = true }
            settingsMenu
        }
        .sheet(isPresented: $showChapters) {
            ReaderChapterSheet(model: model) { c in
                showChapters = false
                Task { await model.jump(to: c) }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 40)
        .background(
            LinearGradient(stops: [.init(color: .black.opacity(0.92), location: 0.4), .init(color: .black.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: [.top, .horizontal])
                .allowsHitTesting(false)
        )
    }

    private var subtitle: String {
        let ch = model.chapter.number.map { model.kind == .comic ? "#\(MergedChapter.format($0))" : "Ch. \(MergedChapter.format($0))" }
            ?? model.chapter.displayTitle
        if model.phase == .loading { return ch }
        if model.isSaved { return "\(ch), Saved offline" }
        return model.sourceName.isEmpty ? ch : "\(ch), \(model.sourceName)"
    }

    private var settingsMenu: some View {
        @Bindable var app = app
        let dlState = app.downloads.state(series: model.series.id, chapter: model.chapter.id)
        let nextFive: [MergedChapter] = {
            guard let i = model.index, i + 1 < model.chapters.count else { return [] }
            return Array(model.chapters[(i + 1)..<min(i + 6, model.chapters.count)])
                .filter { !app.downloads.isDownloaded(series: model.series.id, chapter: $0.id) }
        }()
        return Menu {
            Section("Reading Mode") {
                Picker("Reading Mode", selection: $app.settings.mode) {
                    Label("Single Page", systemImage: "book.pages").tag(ReadingMode.single)
                    Label("Vertical Scroll", systemImage: "arrow.up.and.down.text.horizontal").tag(ReadingMode.vertical)
                }
                if !vertical {
                    // Wide screens only (the unfolded Duo held sideways): pages side by side like a book.
                    Toggle(isOn: $twoPagesSetting) { Label("Two Pages in Landscape", systemImage: "book") }
                }
            }
            if !vertical {
                Section("Direction") {
                    Picker("Direction", selection: $app.settings.direction) {
                        Text(ReadingDirection.rightToLeft.label).tag(ReadingDirection.rightToLeft)
                        Text(ReadingDirection.leftToRight.label).tag(ReadingDirection.leftToRight)
                    }
                }
            }
            Section("Offline") {
                switch dlState {
                case .done:
                    Button("Delete Chapter Download", systemImage: "trash", role: .destructive) {
                        app.downloads.delete(series: model.series.id, chapter: model.chapter.id)
                    }
                case .queued, .downloading:
                    Button("Cancel Download", systemImage: "stop.circle") {
                        app.downloads.cancel(series: model.series.id, chapter: model.chapter.id)
                    }
                case .none, .failed:
                    Button("Download This \(model.kind.chapterWord)", systemImage: "arrow.down.circle") {
                        app.downloads.enqueue(model.series, [model.chapter])
                        Haptics.tap()
                    }
                }
                if !nextFive.isEmpty {
                    Button("Download Next \(nextFive.count) \(nextFive.count == 1 ? model.kind.chapterWord : model.kind.chaptersWord)", systemImage: "square.stack.3d.down.right") {
                        app.downloads.enqueue(model.series, nextFive)
                        Haptics.tap()
                    }
                }
            }
            Section("Source") {
                ForEach(model.chapterSources, id: \.self) { id in
                    Button {
                        Task { await model.switchSource(id) }
                    } label: {
                        Label(app.sourceName(id), systemImage: id == model.source ? "checkmark" : statusIcon(model.sourceStatus[id] ?? .untried))
                        Text(statusText(model.sourceStatus[id] ?? .untried))
                    }
                }
            }
        } label: {
            RoundIcon(icon: "textformat.size")
        }
        .accessibilityLabel("Reader settings")
    }

    private func statusText(_ s: ReaderModel.SourceStatus) -> String {
        switch s {
        case .untried: "Not tried"
        case .failed: "Didn't load"
        case .loaded(let n): "Loaded, \(n) pages"
        case .saved(let n): "Downloaded, \(n) pages"
        }
    }

    private func statusIcon(_ s: ReaderModel.SourceStatus) -> String {
        switch s {
        case .untried: "circle"
        case .failed: "exclamationmark.triangle"
        case .loaded, .saved: "circle.fill"
        }
    }

    private var bottomBar: some View {
        // Vertical scroll has no reading direction; the slider runs left to right there.
        let rtl = self.rtl && !vertical
        let count = model.pages.count
        let current = pageLabel(count)
        return HStack(spacing: 10) {
            chapterButton(next: rtl)
            Text(rtl ? "\(count)" : "\(current)")
                .font(Theme.Font.bodyStrong).monospacedDigit()
                .frame(minWidth: 28)
            if count > 1 {
                // While dragging only the label follows the thumb; the page turns on release.
                // A value set outside a drag (VoiceOver, a late update after release) turns the page directly,
                // so dragPage can never be left behind and freeze the counter.
                Slider(value: Binding(get: { dragPage ?? Double(min(selection < count ? model.page : selection, count - 1)) },
                                      set: { v in
                                          if sliding { dragPage = v.rounded() } else { show(page: Int(v.rounded())) }
                                      }),
                       in: 0...Double(count - 1), step: 1) { editing in
                    sliding = editing
                    if !editing {
                        if let d = dragPage { show(page: Int(d)) }
                        dragPage = nil
                    }
                }
                .tint(.white)
                .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                .accessibilityLabel("Page")
                .accessibilityValue("\(current) of \(count)")
            } else {
                Spacer()
            }
            Text(rtl ? "\(current)" : "\(count)")
                .font(Theme.Font.bodyStrong).monospacedDigit()
                .frame(minWidth: 28)
            chapterButton(next: !rtl)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 10)
        .padding(.top, 50)
        .padding(.bottom, 12)
        .background(
            LinearGradient(stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.95), location: 0.55)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: [.bottom, .horizontal])
                .allowsHitTesting(false)
        )
    }

    /// "7", or "6–7" while a two-page spread is on screen.
    private func pageLabel(_ count: Int) -> String {
        if let d = dragPage { return "\(Int(d) + 1)" }
        let s = spreads, i = spreadIndex(of: selection, in: s)
        guard i < s.count else { return "\(count)" }
        let pages = s[i].pages
        return pages.count > 1 ? "\(pages[0] + 1)–\(pages[pages.count - 1] + 1)" : "\(pages[0] + 1)"
    }

    /// Slider jumps: lands on the spread holding `p`, keeping `p` as the reading position.
    private func show(page p: Int) {
        let start = spreadStart(of: p)
        model.page = p
        selection = start
        programmaticTurnID += 1
    }

    private func chapterButton(next: Bool) -> some View {
        let rtl = self.rtl && !vertical
        let enabled = next ? model.hasNext : model.hasPrevious
        // In right-to-left the next chapter sits on the left.
        let pointsLeft = next == rtl
        return Button {
            Task { if next { await model.nextChapter() } else { await model.previousChapter() } }
        } label: {
            Image(systemName: pointsLeft ? "chevron.left.2" : "chevron.right.2")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(next ? "Next \(model.kind.chapterWord.lowercased())" : "Previous \(model.kind.chapterWord.lowercased())")
    }

    private func toast(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.left.arrow.right").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.orange)
            Text(text).font(Theme.Font.body).fontWeight(.medium).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16).fill(.ultraThinMaterial))
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 36/255, green: 38/255, blue: 44/255).opacity(0.8)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.5), radius: 15, y: 10)
        .padding(.horizontal, 16)
        .onTapGesture { model.notice = nil }
        .accessibilityAddTraits(.isStaticText)
    }

    // MARK: Failed

    private var failedView: some View {
        let n = max(model.chapterSources.count, 1)
        return VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 36, weight: .light)).foregroundStyle(Theme.orange)
                .padding(.bottom, 4)
            Text("Couldn't load \(model.chapter.shortLabel)").font(Theme.Font.section).foregroundStyle(Theme.ink)
            Text(n == 1 ? "The only source for this chapter couldn't load it." : "None of the \(n) sources could load this chapter.")
                .font(Theme.Font.body).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("Try Again") { Task { await model.load() } }.buttonStyle(PillButtonStyle(primary: true))
                if model.hasNext {
                    Button("Next Chapter") { Task { await model.nextChapter() } }.buttonStyle(PillButtonStyle())
                }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Key commands for the reader. UIKit, not `keyboardShortcut`: arrow keys only reach an app's commands when they ask for
/// priority over the system (which otherwise uses them to scroll or move focus), and SwiftUI's shortcuts don't.
private struct PageKeyCommands: UIViewRepresentable {
    let onLeft: () -> Void, onRight: () -> Void, onNext: () -> Void, onPrevious: () -> Void

    func makeUIView(context: Context) -> KeyView { KeyView() }
    func updateUIView(_ view: KeyView, context: Context) {
        view.actions = [UIKeyCommand.inputLeftArrow: onLeft, UIKeyCommand.inputRightArrow: onRight, " ": onNext, "shift-space": onPrevious]
    }

    final class KeyView: UIView {
        var actions: [String: () -> Void] = [:]
        override var canBecomeFirstResponder: Bool { true }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { DispatchQueue.main.async { self.becomeFirstResponder() } }
        }
        override var keyCommands: [UIKeyCommand]? {
            let commands = [
                UIKeyCommand(title: "Page Left", action: #selector(left), input: UIKeyCommand.inputLeftArrow),
                UIKeyCommand(title: "Page Right", action: #selector(right), input: UIKeyCommand.inputRightArrow),
                UIKeyCommand(title: "Next Page", action: #selector(nextPage), input: " "),
                UIKeyCommand(title: "Previous Page", action: #selector(previousPage), input: " ", modifierFlags: .shift),
            ]
            commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
            return commands
        }
        @objc private func left() { actions[UIKeyCommand.inputLeftArrow]?() }
        @objc private func right() { actions[UIKeyCommand.inputRightArrow]?() }
        @objc private func nextPage() { actions[" "]?() }
        @objc private func previousPage() { actions["shift-space"]?() }
    }
}

/// Page shapes waiting to be applied; a plain reference so writing to it doesn't redraw the reader.
final class AspectBuffer {
    var values: [Int: Double] = [:]
}

/// The page before the first one: shows the previous chapter's last page directly when preloaded,
/// or a quiet loading fallback otherwise.
private struct StartPage: View {
    let model: ReaderModel
    let label: String
    let onTap: (CGFloat) -> Void
    let onHold: (CGFloat, Bool) -> Void

    var body: some View {
        if model.hasPrevious, let last = model.previousChapterPreviewPages.last {
            PageView(pages: [last], loader: model.app.imageLoader, onTap: onTap, onHold: onHold)
                .id(last.imageURL)
        } else {
            VStack(spacing: 10) {
                ProgressView().tint(.white)
                Text(label).font(Theme.Font.body).foregroundStyle(Theme.ink3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        }
    }
}

/// The page after the last one: shows the next chapter's first page directly when preloaded so swiping
/// between chapters is seamless, or a fallback spinner / "You're caught up" screen otherwise.
private struct EndPage: View {
    let model: ReaderModel
    let close: () -> Void
    let onTap: (CGFloat) -> Void
    let onHold: (CGFloat, Bool) -> Void

    var body: some View {
        if model.hasNext, let first = model.nextChapterPreviewPages.first {
            PageView(pages: [first], loader: model.app.imageLoader, onTap: onTap, onHold: onHold)
                .id(first.imageURL)
        } else {
            VStack(spacing: 10) {
                if model.hasNext, let i = model.index {
                    ProgressView().tint(.white)
                    Text("Opening \(model.chapters[i + 1].shortLabel)…").font(Theme.Font.body).foregroundStyle(Theme.ink3)
                } else {
                    Image(systemName: "checkmark.circle").font(.system(size: 36, weight: .light)).foregroundStyle(Theme.green)
                    Text("You're caught up").font(Theme.Font.section).foregroundStyle(Theme.ink)
                    Text("\(model.chapter.shortLabel) is the latest chapter.").font(Theme.Font.body).foregroundStyle(Theme.ink3)
                    Button("Back to Series", action: close).buttonStyle(PillButtonStyle()).padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        }
    }
}

// MARK: - One page (or a two-page spread) with zoom

/// One page, or two side by side (left to right on screen) that zoom together.
struct PageView: View {
    let pages: [Page]
    let loader: ImageLoader
    let onTap: (CGFloat) -> Void
    /// A press held on the page: where (0…1 across) and whether it started (true) or ended (false).
    var onHold: (CGFloat, Bool) -> Void = { _, _ in }
    /// Reports each page's width / height once its image is in.
    var onAspect: (Int, Double) -> Void = { _, _ in }
    @State private var images: [URL: UIImage]
    @State private var failed: Set<URL> = []
    @State private var attempt = 0

    init(pages: [Page],
         loader: ImageLoader = ImageLoader.shared,
         onTap: @escaping (CGFloat) -> Void,
         onHold: @escaping (CGFloat, Bool) -> Void = { _, _ in },
         onAspect: @escaping (Int, Double) -> Void = { _, _ in }) {
        self.pages = pages
        self.loader = loader
        self.onTap = onTap
        self.onHold = onHold
        self.onAspect = onAspect
        var cached: [URL: UIImage] = [:]
        for page in pages {
            if let img = loader.cachedImageSync(page.imageURL) { cached[page.imageURL] = img }
        }
        _images = State(initialValue: cached)
    }

    var body: some View {
        ZStack {
            Color.black
            let loaded = pages.compactMap { images[$0.imageURL] }
            if loaded.count == pages.count {
                ZoomableImage(images: loaded, onTap: onTap, onHold: onHold)
            } else if pages.count == 1, let page = pages.first {
                slot(page)
            } else {
                // A spread still loading: each half shows its own state; the pages meet in the middle.
                HStack(spacing: 0) {
                    ForEach(Array(pages.enumerated()), id: \.element.index) { n, page in
                        slot(page, alignment: n == 0 ? .trailing : .leading)
                    }
                }
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { _ in onTap(0.5) }
                    .allowsHitTesting(failed.isEmpty)
            }
        }
        .task(id: "\(pages.map(\.imageURL.absoluteString).joined(separator: "|"))#\(attempt)") {
            for page in pages {
                if let img = images[page.imageURL] ?? loader.cachedImageSync(page.imageURL) {
                    if images[page.imageURL] == nil { images[page.imageURL] = img }
                    if img.size.height > 0 { onAspect(page.index, img.size.width / img.size.height) }
                }
            }
            await withTaskGroup(of: Void.self) { group in
                for page in pages where images[page.imageURL] == nil {
                    group.addTask { await load(page) }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pages.count > 1 ? "Pages \(pages.map(\.index).sorted().map { "\($0 + 1)" }.joined(separator: " and "))" : "Page \((pages.first?.index ?? 0) + 1)")
    }

    @ViewBuilder private func slot(_ page: Page, alignment: Alignment = .center) -> some View {
        ZStack(alignment: alignment) {
            Color.black
            if let image = images[page.imageURL] {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            } else if failed.contains(page.imageURL) {
                VStack(spacing: 10) {
                    Image(systemName: "photo").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.ink3)
                    Text("Page \(page.index + 1) didn't load").font(Theme.Font.body).foregroundStyle(Theme.ink3)
                    Button("Try Again") { failed.remove(page.imageURL); attempt += 1 }.buttonStyle(PillButtonStyle())
                }
                .frame(maxWidth: .infinity)
            } else {
                ProgressView().tint(.white).frame(maxWidth: .infinity)
                if pages.count == 1 {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { _ in onTap(0.5) }
                }
            }
        }
    }

    private func load(_ page: Page) async {
        do {
            let image = try await loader.image(page.imageURL, headers: page.headers.isEmpty ? nil : page.headers)
            images[page.imageURL] = image
            if image.size.height > 0 { onAspect(page.index, image.size.width / image.size.height) }
        } catch {
            if !Task.isCancelled { failed.insert(page.imageURL) }
        }
    }
}

/// UIScrollView-backed images: pinch to zoom, double-tap to zoom, single tap reports where (0…1 across).
/// Two images sit side by side, each fitted to half the width, meeting in the middle.
struct ZoomableImage: UIViewRepresentable {
    let images: [UIImage]
    let onTap: (CGFloat) -> Void
    var onHold: (CGFloat, Bool) -> Void = { _, _ in }

    func makeUIView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView()
        v.setImages(images)
        v.onTap = onTap
        v.onHold = onHold
        return v
    }

    func updateUIView(_ v: ZoomScrollView, context: Context) {
        if v.images.count != images.count || zip(v.images, images).contains(where: { $0 !== $1 }) {
            v.setImages(images)
            v.setZoomScale(1, animated: false)
        }
        v.onTap = onTap
        v.onHold = onHold
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    /// Holds the page images; this is what zooms.
    let content = UIView()
    private var imageViews: [UIImageView] = []
    private(set) var images: [UIImage] = []
    var onTap: ((CGFloat) -> Void)?
    var onHold: ((CGFloat, Bool) -> Void)?
    private var laidOutSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 4
        bouncesZoom = true
        bounces = false
        isScrollEnabled = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        backgroundColor = .black
        addSubview(content)

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTapped(_:)))
        single.require(toFail: double)
        addGestureRecognizer(single)
    }

    /// The hold is watched by the window (see PageHold), not this view: this page slides away while held pages turn.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window { PageHold.shared.attach(to: window) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setImages(_ new: [UIImage]) {
        images = new
        while imageViews.count < new.count {
            let v = UIImageView()
            v.contentMode = .scaleAspectFit
            content.addSubview(v)
            imageViews.append(v)
        }
        while imageViews.count > new.count { imageViews.removeLast().removeFromSuperview() }
        for (v, image) in zip(imageViews, new) { v.image = image }
        laidOutSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A new size (rotation, folding the Duo) always starts over unzoomed at the new size, so a page
        // can't stay laid out for the old screen.
        if bounds.size != laidOutSize && zoomScale != 1 { setZoomScale(1, animated: false) }
        guard zoomScale == 1 else { return }
        laidOutSize = bounds.size
        content.frame = bounds
        contentSize = bounds.size
        layoutImages()
    }

    private func layoutImages() {
        let size = content.bounds.size
        guard imageViews.count > 1 else {
            imageViews.first?.frame = content.bounds
            return
        }
        // Fit to height, never wider than its half; sized exactly so the pair meets in the middle.
        let half = size.width / CGFloat(imageViews.count)
        for (n, v) in imageViews.enumerated() {
            let s = v.image?.size ?? CGSize(width: 7, height: 10)
            let aspect = s.height > 0 ? s.width / s.height : 0.7
            let w = min(half, size.height * aspect)
            let h = w / aspect
            let x = n == 0 ? half - w : half * CGFloat(n)
            v.frame = CGRect(x: x, y: (size.height - h) / 2, width: w, height: h)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let zoomed = scrollView.zoomScale > 1.01
        if scrollView.isScrollEnabled != zoomed { scrollView.isScrollEnabled = zoomed }
        if scrollView.bounces != zoomed { scrollView.bounces = zoomed }
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        if zoomScale > 1 {
            setZoomScale(1, animated: true)
        } else {
            let p = g.location(in: content)
            let scale: CGFloat = 2.5
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    @objc private func singleTapped(_ g: UITapGestureRecognizer) {
        guard bounds.width > 0, !PageHold.shared.swallowsTap else { return }
        let x = g.location(in: self).x - contentOffset.x
        onTap?(x / bounds.width)
    }
}

/// Press and hold on a page to flip through pages. One recognizer on the window, so the touch survives the page under
/// the finger sliding away (and being unloaded) as the pages turn. It never blocks swipes, pinches or taps.
final class PageHold: NSObject, UIGestureRecognizerDelegate {
    static let shared = PageHold()
    private let recognizer = UILongPressGestureRecognizer()
    private weak var target: ZoomScrollView?
    private var active: ((CGFloat, Bool) -> Void)?
    private var endedAt = Date.distantPast

    /// True during a hold and just after it, so lifting the finger isn't also read as a tap.
    var swallowsTap: Bool { active != nil || Date().timeIntervalSince(endedAt) < 0.3 }

    private override init() {
        super.init()
        recognizer.minimumPressDuration = 0.55
        recognizer.allowableMovement = 10
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        recognizer.addTarget(self, action: #selector(changed(_:)))
    }

    func attach(to window: UIWindow) {
        if recognizer.view !== window { window.addGestureRecognizer(recognizer) }
    }

    /// Cancels an active hold if the user begins swiping the pager.
    func cancelActive() {
        guard active != nil else { return }
        active?(0.5, false)
        endedAt = Date()
        active = nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var v = touch.view
        while let current = v, !(current is ZoomScrollView) { v = current.superview }
        target = v as? ZoomScrollView
        return target.map { $0.zoomScale == 1 && $0.onHold != nil } ?? false
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func changed(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            guard let page = target, page.bounds.width > 0, let onHold = page.onHold else { return }
            active = onHold
            onHold((g.location(in: page).x - page.contentOffset.x) / page.bounds.width, true)
        case .ended, .cancelled, .failed:
            active?(0.5, false)
            if active != nil { endedAt = Date() }
            active = nil
        default: break
        }
    }
}

// MARK: - Native UIPageViewController Pager

private final class ReaderPageHostVC: UIHostingController<AnyView> {
    let slot: Int
    let chapterKey: String

    init(slot: Int, chapterKey: String, rootView: AnyView) {
        self.slot = slot
        self.chapterKey = chapterKey
        super.init(rootView: rootView)
        self.safeAreaRegions = []
        self.view.backgroundColor = .black
    }

    @MainActor @preconcurrency required dynamic init?(coder aDecoder: NSCoder) { fatalError() }
}

private struct PageControllerPager: UIViewControllerRepresentable {
    let chapterKey: String
    let rtl: Bool
    let spreads: [PageSpread]
    let pages: [Page]
    let direction: ReadingDirection
    let currentSlot: Int
    let programmaticTurnID: Int
    let previousLabel: String?
    let model: ReaderModel
    let close: () -> Void
    let onTap: (CGFloat) -> Void
    let onHold: (CGFloat, Bool) -> Void
    let onAspect: (Int, Double) -> Void
    let onUserTurn: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pvc = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 0])
        pvc.view.backgroundColor = .black
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        let initial = context.coordinator.makeVC(for: currentSlot)
        pvc.setViewControllers([initial], direction: .forward, animated: false)
        context.coordinator.chapterKey = chapterKey
        context.coordinator.rtl = rtl
        context.coordinator.spreads = spreads
        context.coordinator.currentSlot = currentSlot
        context.coordinator.lastProgrammaticTurnID = programmaticTurnID
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard !c.isUserDragging else { return }

        let structuralChange = c.chapterKey != chapterKey || c.rtl != rtl || c.spreads != spreads
        if structuralChange {
            if c.chapterKey != chapterKey { c.didTriggerChapterTransition = false }
            let vc = c.makeVC(for: currentSlot)
            pvc.setViewControllers([vc], direction: .forward, animated: false)
            c.chapterKey = chapterKey
            c.rtl = rtl
            c.spreads = spreads
            c.currentSlot = currentSlot
            c.lastProgrammaticTurnID = programmaticTurnID
        } else if currentSlot != c.currentSlot {
            let goingForward = currentSlot > c.currentSlot
            let dir: UIPageViewController.NavigationDirection = (goingForward != rtl) ? .forward : .reverse
            let animate = programmaticTurnID != c.lastProgrammaticTurnID && abs(currentSlot - c.currentSlot) == 1
            let vc = c.makeVC(for: currentSlot)
            c.currentSlot = currentSlot
            c.lastProgrammaticTurnID = programmaticTurnID
            pvc.setViewControllers([vc], direction: dir, animated: animate)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: PageControllerPager
        var chapterKey = ""
        var rtl = true
        var spreads: [PageSpread] = []
        var currentSlot = 0
        var lastProgrammaticTurnID = 0
        var isUserDragging = false
        var didTriggerChapterTransition = false

        init(parent: PageControllerPager) { self.parent = parent }

        private var minSlot: Int { parent.previousLabel != nil ? -1 : 0 }
        private var maxSlot: Int { parent.spreads.count }

        func makeVC(for slot: Int) -> ReaderPageHostVC {
            let view: AnyView
            if slot < 0, let label = parent.previousLabel {
                view = AnyView(StartPage(model: parent.model, label: label, onTap: parent.onTap, onHold: parent.onHold))
            } else if slot >= 0 && slot < parent.spreads.count {
                let spread = parent.spreads[slot]
                let pageItems = spread.onScreen(parent.direction)
                    .filter { parent.pages.indices.contains($0) }
                    .map { parent.pages[$0] }
                view = AnyView(
                    PageView(pages: pageItems, loader: parent.model.app.imageLoader,
                             onTap: parent.onTap, onHold: parent.onHold, onAspect: parent.onAspect)
                )
            } else {
                view = AnyView(EndPage(model: parent.model, close: parent.close, onTap: parent.onTap, onHold: parent.onHold))
            }
            return ReaderPageHostVC(slot: slot, chapterKey: parent.chapterKey, rootView: view)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            guard let host = viewController as? ReaderPageHostVC else { return nil }
            let next = parent.rtl ? host.slot + 1 : host.slot - 1
            guard next >= minSlot, next <= maxSlot else { return nil }
            return makeVC(for: next)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            guard let host = viewController as? ReaderPageHostVC else { return nil }
            let next = parent.rtl ? host.slot - 1 : host.slot + 1
            guard next >= minSlot, next <= maxSlot else { return nil }
            return makeVC(for: next)
        }

        func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
            isUserDragging = true
            PageHold.shared.cancelActive()
        }

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            isUserDragging = false
            guard completed, let host = pageViewController.viewControllers?.first as? ReaderPageHostVC else { return }
            let slot = host.slot
            currentSlot = slot
            if slot < 0 || slot >= parent.spreads.count {
                guard !didTriggerChapterTransition else { return }
                didTriggerChapterTransition = true
            }
            parent.onUserTurn(slot)
        }
    }
}

// MARK: - Vertical scroll (manhwa)

private struct VerticalReader: View {
    @Bindable var model: ReaderModel
    let onTap: () -> Void
    @State private var visible: Int?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.pages) { page in
                    VerticalPage(page: page, loader: model.app.imageLoader).id(page.index)
                }
                footer
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $visible, anchor: .top)
        .background(Color.black)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onAppear { visible = model.page }
        .onChange(of: visible) { _, v in if let v, v < model.pages.count { model.page = v } }
        .onChange(of: model.page) { _, p in if visible != p { visible = p } }
        .id("\(model.chapter.id)|\(model.source?.rawValue ?? "")")
    }

    private var footer: some View {
        VStack(spacing: 12) {
            if model.hasNext, let i = model.index {
                Button("Next: \(model.chapters[i + 1].shortLabel)") { Task { await model.nextChapter() } }
                    .buttonStyle(PillButtonStyle(primary: true))
            } else {
                Text("You're caught up").font(Theme.Font.section).foregroundStyle(Theme.ink)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }
}

private struct VerticalPage: View {
    let page: Page
    let loader: ImageLoader
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    init(page: Page, loader: ImageLoader = ImageLoader.shared) {
        self.page = page
        self.loader = loader
        _image = State(initialValue: loader.cachedImageSync(page.imageURL))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    Color.black
                    if failed {
                        Button("Page \(page.index + 1) didn't load. Try Again") { failed = false; attempt += 1 }
                            .buttonStyle(PillButtonStyle())
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(height: 560)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: "\(page.imageURL.absoluteString)#\(attempt)") {
            if let cached = loader.cachedImageSync(page.imageURL) { image = cached; return }
            do {
                image = try await loader.image(page.imageURL, headers: page.headers.isEmpty ? nil : page.headers)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .accessibilityLabel("Page \(page.index + 1)")
    }
}

/// The reader's chapter list (sheet from the top bar): every chapter, the current one highlighted,
/// ticks for read ones and a mark for downloaded ones. Tap one to jump there.
private struct ReaderChapterSheet: View {
    let model: ReaderModel
    let onPick: (MergedChapter) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(model.chapters) { c in
                    row(c).id(c.id)
                        .listRowBackground(model.isCurrent(c) ? Theme.accent.opacity(0.22) : Theme.surface)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Theme.surface)
                .onAppear { proxy.scrollTo(model.chapter.id, anchor: .center) }
            }
            .navigationTitle(model.kind.chaptersWord)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ c: MergedChapter) -> some View {
        let current = model.isCurrent(c)
        let read = model.isRead(c)
        return Button { onPick(c) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.shortLabel(for: model.kind))
                        .font(Theme.Font.body.weight(current ? .semibold : .regular))
                        .foregroundStyle(read && !current ? Theme.ink3 : Theme.ink)
                    if let n = c.number, let t = c.title, t != c.shortLabel(for: model.kind), !t.hasSuffix(" \(MergedChapter.format(n))") {
                        Text(t).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if model.isDownloaded(c) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
                        .accessibilityLabel("Downloaded")
                }
                if current {
                    Text("Reading").font(Theme.Font.meta.weight(.semibold)).foregroundStyle(Theme.accent)
                } else if read {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.ink3)
                        .accessibilityLabel("Read")
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
