import SwiftUI
import AppKit
import MangaCore
import MangaKit

/// Loads the chapter list for a reader request, then shows the reader.
struct ReaderHost: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let request: ReaderRequest
    @State private var model: ReaderModel?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color(hex: 0x0A0A0B).ignoresSafeArea()
            if let model {
                if model.isText { TextReaderView(model: model) } else { ReaderView(model: model) }
            } else {
                ReaderShell(title: request.series.title, subtitle: failed ? "" : "Finding chapters") {
                    if failed {
                        ReaderMessage(title: "Couldn't load the chapter list",
                                      message: "None of the sources answered for \(request.series.title).",
                                      primaryTitle: "Try Again", primary: retry)
                    } else {
                        ProgressView().controlSize(.large).tint(.white)
                    }
                }
            }
        }
        .task { await prepare() }
    }

    private func retry() { failed = false; Task { await prepare() } }

    private func prepare() async {
        let list = await app.chapters(for: request.series)
        var chapters = list.chapters
        var series = list.series
        if chapters.isEmpty {
            // Offline: fall back to what's saved on this Mac.
            let saved = app.downloads.chapters(for: request.series.id)
            chapters = saved.map(\.chapter)
            series = request.series
        }
        guard !chapters.isEmpty else { failed = true; return }
        // Webtoons open in vertical scroll, comics left to right (remembered per kind).
        app.useReaderSettings(for: series.kind, pageMode: .double)
        let start: (MergedChapter, Int)
        if let id = request.chapterID, let c = chapters.first(where: { $0.id == id }) {
            start = (c, request.page ?? 0)
        } else if !list.chapters.isEmpty, let next = app.nextChapter(in: list) {
            start = (next.chapter, next.page)
        } else {
            start = (chapters[0], 0)
        }
        let m = ReaderModel(app: app, series: series, chapters: chapters, start: start.0, page: start.1)
        model = m
        await m.load()
    }
}

/// Top bar only, for the loading / failed list states.
private struct ReaderShell<Content: View>: View {
    @Environment(Navigator.self) private var nav
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content
    var body: some View {
        ZStack(alignment: .top) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(alignment: .top, spacing: 16) {
                ReaderRoundButton(icon: "chevron.left", help: "Close reader (Esc)") { nav.closeReader() }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.Font.bodyStrong)
                    Text(subtitle).font(Theme.Font.meta).foregroundStyle(Theme.ink2)
                }
                .padding(.top, 1)
                Spacer()
            }
            .padding(.leading, 92).padding(.trailing, 20).padding(.top, 16)
        }
        .onExitCommand { nav.closeReader() }
    }
}

struct ReaderRoundButton: View {
    let icon: String
    let help: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold))
        }
        .buttonStyle(RoundButtonStyle(size: 36, fill: active ? Theme.accent.opacity(0.35) : Color(hex: 0x282A30).opacity(0.72)))
        .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5).allowsHitTesting(false))
        .help(help).accessibilityLabel(help)
    }
}

private struct ReaderMessage: View {
    let title: String
    let message: String
    let primaryTitle: String
    let primary: () -> Void
    var secondaryTitle: String? = nil
    var secondary: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.orange)
            Text(title).font(Theme.Font.section).multilineTextAlignment(.center)
            Text(message).font(Theme.Font.body).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).frame(maxWidth: 440)
            HStack(spacing: 8) {
                Button(primaryTitle, action: primary).buttonStyle(CapsuleButtonStyle(primary: true, height: 36, padding: 18))
                if let secondaryTitle, let secondary {
                    Button(secondaryTitle, action: secondary).buttonStyle(CapsuleButtonStyle(height: 36, padding: 18))
                }
            }
            .padding(.top, 4)
        }
    }
}

// MARK: Reader

/// Full-window reader (mockup #s3): two-page spread / single page / vertical scroll, fit to height,
/// keyboard and click navigation, controls that fade after 3 s, source menu and fallback toast.
struct ReaderView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let model: ReaderModel

    @State private var controls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var monitor: Any?
    @State private var aspects: [Int: CGFloat] = [:]
    @State private var scrollID: Int?
    @State private var enteredFullScreen = false
    @State private var menuOpen = false
    @State private var chaptersOpen = false

    private var mode: ReadingMode { app.settings.mode }
    private var rtl: Bool { app.settings.direction == .rightToLeft }
    private var count: Int { model.pages.count }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(hex: 0x0A0A0B)
                content(geo.size)
                topBar.opacity(controls ? 1 : 0).allowsHitTesting(controls)
                    .frame(maxHeight: .infinity, alignment: .top)
                bottomBar.opacity(controls && model.phase == .ready ? 1 : 0).allowsHitTesting(controls && model.phase == .ready)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                if let toast {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.left.arrow.right").foregroundStyle(Theme.orange)
                        Text(toast).font(Theme.Font.body.weight(.medium))
                    }
                    .padding(.leading, 12).padding(.trailing, 16).frame(height: 40)
                    .background(Capsule().fill(Color(hex: 0x24262C).opacity(0.92)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.5), radius: 15, y: 10)
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 132)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.25), value: controls)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: toast)
        }
        .background(TrafficLights(x: 20, centerY: 34, hidden: !controls))
        .onContinuousHover { phase in if case .active = phase { poke() } }
        .onAppear { installKeys(); poke(); showToast(model.notice) }
        .onDisappear {
            model.cancelPreloads()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            hideTask?.cancel(); toastTask?.cancel()
            NSCursor.setHiddenUntilMouseMoves(false)
            if enteredFullScreen, let w = NSApp.keyWindow, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        }
        .onChange(of: model.notice) { _, new in showToast(new) }
        .onChange(of: model.chapter.id) { _, _ in aspects = [:]; scrollID = nil; poke() }
        .onChange(of: model.phase) { _, phase in if phase == .ready { scrollID = model.page } }
        .task(id: "\(model.chapter.id)#\(model.page)#\(count)") { await measureAhead() }
    }

    // MARK: Pages

    @ViewBuilder private func content(_ size: CGSize) -> some View {
        switch model.phase {
        case .loading:
            ProgressView().controlSize(.large).tint(.white)
        case .failed:
            ReaderMessage(title: "This chapter didn't load",
                          message: failedMessage,
                          primaryTitle: "Try Again", primary: retryChapter,
                          secondaryTitle: model.hasNext ? "Next Chapter" : nil, secondary: goNextChapter)
        case .ready:
            if mode == .vertical { vertical(size) } else { paged(size) }
        }
    }

    private func retryChapter() { Task { await model.load() } }
    private func goNextChapter() { Task { await model.nextChapter() } }

    private var failedMessage: String {
        let n = model.chapterSources.count
        if n <= 1 { return "\(model.chapterSources.first.map(app.sourceName) ?? "The source") couldn't load \(model.chapter.shortLabel)." }
        return "None of the \(n) sources could load this chapter."
    }

    /// Groups of page indices shown together. Two-page mode: the first page alone, then pairs; a wide page is always alone.
    private var spreads: [[Int]] {
        guard count > 0 else { return [] }
        guard mode == .double else { return (0..<count).map { [$0] } }
        var out: [[Int]] = [[0]]
        var i = 1
        while i < count {
            let wide = { (p: Int) in (aspects[p] ?? 0.7) > 1 }
            if wide(i) || i + 1 >= count || wide(i + 1) { out.append([i]); i += 1 }
            else { out.append([i, i + 1]); i += 2 }
        }
        return out
    }

    private var spreadIndex: Int {
        spreads.firstIndex { $0.contains(model.page) } ?? 0
    }

    private func paged(_ size: CGSize) -> some View {
        let s = spreads
        let pages = s.isEmpty ? [] : s[min(spreadIndex, s.count - 1)]
        let ordered = rtl ? Array(pages.reversed()) : pages
        let slot = pages.count > 1 ? size.width / 2 : size.width
        return ZStack {
            HStack(spacing: 2) {
                ForEach(ordered, id: \.self) { i in
                    if i < model.pages.count {
                        // Fit to height, never wider than its half; sized exactly so the pair meets in the middle.
                        let a = aspects[i] ?? 0.7
                        let w = min(slot - (pages.count > 1 ? 1 : 0), size.height * a)
                        PageImage(page: model.pages[i], loader: model.app.imageLoader) { aspects[i] = $0 }
                            .id(model.pages[i].imageURL)
                            .frame(width: w, height: w / a)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            // Click the left or right half to turn pages.
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle()).onTapGesture { rtl ? forward() : backward() }
                Color.clear.contentShape(Rectangle()).onTapGesture { rtl ? backward() : forward() }
            }
        }
    }

    private func vertical(_ size: CGSize) -> some View {
        let width = min(size.width, 900)
        return ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(model.pages) { page in
                    PageImage(page: page, loader: model.app.imageLoader) { aspects[page.index] = $0 }
                        .aspectRatio(aspects[page.index] ?? 0.7, contentMode: .fit)
                        .frame(width: width)
                        .id(page.index)
                }
                chapterEnd.padding(.vertical, 60)
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrollID, anchor: .top)
        .onChange(of: scrollID) { _, id in
            if let id, id != model.page, id < count { model.page = id }
        }
        .scrollIndicators(.automatic)
    }

    private var chapterEnd: some View {
        VStack(spacing: 12) {
            Text("End of \(model.chapter.shortLabel(for: model.kind))").font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink2)
            if model.hasNext {
                Button("Next \(model.kind.chapterWord)") { Task { await model.nextChapter() } }
                    .buttonStyle(CapsuleButtonStyle(primary: true, height: 36, padding: 18))
            } else {
                Text("You're caught up.").font(Theme.Font.body).foregroundStyle(Theme.ink3)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Learns the shape of the next few pages so wide pages get a spread of their own.
    private func measureAhead() async {
        guard mode == .double, model.phase == .ready else { return }
        let pages = model.pages
        let from = model.page
        let loader = model.app.imageLoader
        for i in pages.indices where i >= from && i <= from + 14 && aspects[i] == nil {
            guard let img = try? await loader.image(pages[i].imageURL, headers: pages[i].headers.isEmpty ? nil : pages[i].headers), !Task.isCancelled else { continue }
            let s = img.size
            if s.height > 0 { aspects[i] = s.width / s.height }
        }
    }

    // MARK: Turning pages

    private func forward() {
        poke(hide: true)
        guard model.phase == .ready else { return }
        if mode == .vertical {
            let next = model.page + 1
            if next < count { withAnimation { scrollID = next } }
            else if model.hasNext, !model.nextChapterIfReady() { Task { await model.nextChapter() } }
            return
        }
        let s = spreads, i = spreadIndex
        if i + 1 < s.count { model.page = s[i + 1].last! }
        else if model.hasNext, !model.nextChapterIfReady() { Task { await model.nextChapter() } }
    }

    private func backward() {
        poke(hide: true)
        guard model.phase == .ready else { return }
        if mode == .vertical {
            if model.page > 0 { withAnimation { scrollID = model.page - 1 } }
            else if model.hasPrevious, !model.previousChapterIfReady(toEnd: false) { Task { await model.previousChapter(toEnd: false) } }
            return
        }
        let s = spreads, i = spreadIndex
        if i > 0 { model.page = s[i - 1].last! }
        else if model.hasPrevious, !model.previousChapterIfReady(toEnd: true) { Task { await model.previousChapter(toEnd: true) } }
    }

    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            nonisolated(unsafe) let event = e
            let handled: Bool = MainActor.assumeIsolated { handleKey(event) }
            return handled ? nil : e
        }
    }

    /// Arrow keys and space follow the reading direction; Esc closes.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard !MenuPresenter.shared.isOpen, !chaptersOpen, !(event.window is NSPanel) else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty else { return false }
        switch event.keyCode {
        case 53: // Esc
            if let w = NSApp.keyWindow, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); enteredFullScreen = false; return true }
            nav.closeReader(); return true
        case 49: // space
            event.modifierFlags.contains(.shift) ? backward() : forward(); return true
        case 123: // left
            rtl ? forward() : backward(); return true
        case 124: // right
            rtl ? backward() : forward(); return true
        case 8: // C: chapter list
            poke(); chaptersOpen = true; return true
        case 125: // down
            if mode == .vertical { return false }
            forward(); return true
        case 126: // up
            if mode == .vertical { return false }
            backward(); return true
        default:
            return false
        }
    }

    // MARK: Controls

    /// Shows the controls and hides them again after 3 s of no movement.
    private func poke(hide: Bool = false) {
        hideTask?.cancel()
        if hide {
            if controls && !menuOpen { controls = false; NSCursor.setHiddenUntilMouseMoves(true) }
            return
        }
        if !controls { controls = true }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !menuOpen, model.phase == .ready else { return }
            controls = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    private func showToast(_ text: String?) {
        guard let text else { return }
        toast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            toast = nil
            if model.notice == text { model.notice = nil }
        }
    }

    private var subtitle: String {
        var parts = [model.kind == .comic ? model.chapter.displayTitle(for: .comic) : Fmt.chapterLine(model.chapter)]
        if model.phase == .ready, !model.sourceName.isEmpty { parts.append(model.isSaved ? "Saved on this Mac" : model.sourceName) }
        return parts.joined(separator: ", ")
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: 16) {
            ReaderRoundButton(icon: "chevron.left", help: "Close reader (Esc)") { nav.closeReader() }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.series.title).font(Theme.Font.bodyStrong).lineLimit(1)
                Text(subtitle).font(Theme.Font.meta).foregroundStyle(Theme.ink2).lineLimit(1)
            }
            .padding(.top, 1)
            Spacer(minLength: 16)
            ReaderRoundButton(icon: "list.bullet", help: "\(model.kind.chaptersWord) (C)", active: chaptersOpen) { chaptersOpen.toggle() }
                .popover(isPresented: $chaptersOpen, arrowEdge: .bottom) {
                    ReaderChapterList(model: model) { c in
                        chaptersOpen = false
                        Task { await model.jump(to: c) }
                    }
                }
                .onChange(of: chaptersOpen) { _, o in menuOpen = o; if !o { poke() } }
            ReaderRoundButton(icon: "arrow.up.left.and.arrow.down.right", help: "Full screen") {
                if let w = NSApp.keyWindow { enteredFullScreen = !w.styleMask.contains(.fullScreen); w.toggleFullScreen(nil) }
            }
            MenuButton(help: "Reading options", width: 268, items: menuItems) { open in
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(open ? Theme.accent.opacity(0.35) : Color(hex: 0x282A30).opacity(0.72)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                    .contentShape(Circle())
                    .onChange(of: open) { _, o in menuOpen = o; if !o { poke() } }
            }
            .accessibilityLabel("Reading options")
        }
        .padding(.leading, 92).padding(.trailing, 20).padding(.top, 16)
        .frame(height: 110, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(stops: [.init(color: .black.opacity(0.92), location: 0),
                                           .init(color: .black.opacity(0.75), location: 0.55),
                                           .init(color: .black.opacity(0), location: 1)],
                                   startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }

    private func menuItems() -> [MenuItem] {
        var items: [MenuItem] = [.header("Reading")]
        for m in ReadingMode.allCases {
            items.append(.button(m.label, checked: app.settings.mode == m) { app.settings.mode = m; scrollID = model.page })
        }
        items.append(.divider)
        items.append(.button("Direction", detail: app.settings.direction.label) {
            app.settings.direction = app.settings.direction == .rightToLeft ? .leftToRight : .rightToLeft
        })
        items.append(.button("Fit", detail: mode == .vertical ? "Width" : "Height", enabled: false) {})
        items.append(.divider)
        items.append(.header("Offline"))
        let dlState = app.downloads.state(series: model.series.id, chapter: model.chapter.id)
        switch dlState {
        case .done:
            items.append(.button("Delete Chapter Download", icon: "trash", destructive: true) {
                app.downloads.delete(series: model.series.id, chapter: model.chapter.id)
            })
        case .queued, .downloading:
            items.append(.button("Cancel Download", icon: "stop.circle") {
                app.downloads.cancel(series: model.series.id, chapter: model.chapter.id)
            })
        case .none, .failed:
            items.append(.button("Download This \(model.kind.chapterWord)", icon: "arrow.down.circle") {
                app.downloads.enqueue(model.series, [model.chapter])
            })
        }
        if let i = model.index, i + 1 < model.chapters.count {
            let nextFive = Array(model.chapters[(i + 1)..<min(i + 6, model.chapters.count)])
                .filter { !app.downloads.isDownloaded(series: model.series.id, chapter: $0.id) }
            if !nextFive.isEmpty {
                items.append(.button("Download Next \(nextFive.count)", icon: "square.stack.3d.down.right") {
                    app.downloads.enqueue(model.series, nextFive)
                })
            }
        }
        items.append(.divider)
        items.append(.header("Source"))
        for id in model.chapterSources {
            let status = model.sourceStatus[id] ?? .untried
            let isCurrent = model.source == id
            let (detail, dot): (String, Color) = {
                switch status {
                case .loaded(let n): return (isCurrent ? "✓ \(n) pages" : "\(n) pages", Theme.green)
                case .saved(let n): return (isCurrent ? "✓ saved on this Mac" : "saved, \(n) pages", Theme.accent)
                case .failed: return ("didn't load", Theme.orange)
                case .untried: return ("not tried", Theme.ink3)
                }
            }()
            items.append(.button(app.sourceName(id), detail: detail, dot: dot) {
                Task { await model.switchSource(id) }
            })
        }
        return items
    }

    private var pageLabel: String {
        guard count > 0 else { return "" }
        if mode == .vertical { return "\(model.page + 1) / \(count)" }
        let s = spreads
        guard !s.isEmpty else { return "" }
        let pages = s[min(spreadIndex, s.count - 1)]
        if pages.count > 1 { return "\(pages[0] + 1)–\(pages[1] + 1) / \(count)" }
        return "\(pages[0] + 1) / \(count)"
    }

    private var bottomBar: some View {
        let nextButton = chapterButton(next: true)
        let prevButton = chapterButton(next: false)
        return HStack(alignment: .center, spacing: 16) {
            (rtl ? nextButton : prevButton).frame(width: 140, alignment: .leading)
            PageSlider(value: sliderValue, steps: max(sliderSteps, 1), reversed: rtl) { setSlider($0) }
            Text(pageLabel).font(Theme.Font.bodyStrong).monospacedDigit().frame(width: 84, alignment: .trailing)
            (rtl ? prevButton : nextButton).frame(width: 140, alignment: .trailing)
        }
        .padding(.horizontal, 40).padding(.bottom, 24)
        .frame(height: 120, alignment: .bottom)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }

    @ViewBuilder private func chapterButton(next: Bool) -> some View {
        let enabled = next ? model.hasNext : model.hasPrevious
        if enabled {
            Button(next ? "Next \(model.kind.chapterWord.lowercased())" : "Previous \(model.kind.chapterWord.lowercased())") {
                Task { if next { await model.nextChapter() } else { await model.previousChapter() } }
            }
            .buttonStyle(LinkButtonStyle(color: .white)).font(Theme.Font.body)
        } else {
            Color.clear.frame(height: 1)
        }
    }

    private var sliderSteps: Int { mode == .vertical ? count - 1 : spreads.count - 1 }
    private var sliderValue: Int { mode == .vertical ? model.page : spreadIndex }
    private func setSlider(_ v: Int) {
        poke()
        if mode == .vertical { scrollID = v; return }
        let s = spreads
        guard s.indices.contains(v) else { return }
        model.page = s[v].last!
    }
}

/// A page image loaded with its source headers; reports its aspect ratio once known.
struct PageImage: View {
    let page: Page
    let loader: ImageLoader
    var onAspect: (CGFloat) -> Void = { _ in }
    @State private var image: NSImage?
    @State private var failed = false
    @State private var attempt = 0

    init(page: Page, loader: ImageLoader = ImageLoader.shared, onAspect: @escaping (CGFloat) -> Void = { _ in }) {
        self.page = page
        self.loader = loader
        self.onAspect = onAspect
        _image = State(initialValue: loader.cachedImageSync(page.imageURL))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "photo").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.ink3)
                    Text("Page \(page.index + 1) didn't load").font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                    Button("Try Again") { failed = false; attempt += 1 }.buttonStyle(LinkButtonStyle()).font(Theme.Font.meta)
                }
            } else {
                ProgressView().controlSize(.small).tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(page.imageURL.absoluteString)#\(attempt)") {
            failed = false
            if let cached = loader.cachedImageSync(page.imageURL) { set(cached); return }
            image = nil
            do { set(try await loader.image(page.imageURL, headers: page.headers.isEmpty ? nil : page.headers)) }
            catch { if !Task.isCancelled { failed = true } }
        }
    }

    private func set(_ img: NSImage) {
        image = img
        if img.size.height > 0 { onAspect(img.size.width / img.size.height) }
    }
}

/// The page scrubber; reversed for right-to-left (page 1 at the right).
struct PageSlider: View {
    let value: Int
    let steps: Int
    let reversed: Bool
    let onChange: (Int) -> Void
    @State private var dragging: Double?
    @State private var hover = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let frac = dragging ?? (steps > 0 ? Double(value) / Double(steps) : 0)
            let x = reversed ? w * (1 - frac) : w * frac
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2)).frame(height: 4)
                Capsule().fill(.white).frame(width: reversed ? max(w - x, 0) : x, height: 4)
                    .offset(x: reversed ? x : 0)
                Circle().fill(.white).frame(width: 14, height: 14).shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .scaleEffect(hover || dragging != nil ? 1.15 : 1)
                    .offset(x: x - 7)
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                var f = min(max(v.location.x / max(w, 1), 0), 1)
                if reversed { f = 1 - f }
                dragging = f
                let step = Int((f * Double(steps)).rounded())
                if step != value { onChange(step) }
            }.onEnded { _ in dragging = nil })
            .onHover { hover = $0 }
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("Page")
        .accessibilityValue("\(value + 1) of \(steps + 1)")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: if value < steps { onChange(value + 1) }
            case .decrement: if value > 0 { onChange(value - 1) }
            @unknown default: break
            }
        }
    }
}

/// The reader's chapter list (popover from the top bar): every chapter, the current one highlighted,
/// ticks for read ones and a mark for downloaded ones. Click one to jump there.
struct ReaderChapterList: View {
    let model: ReaderModel
    let onPick: (MergedChapter) -> Void
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(model.kind.chaptersWord).font(Theme.Font.bodyStrong)
                Spacer()
                Text("\(model.chapters.count)").font(Theme.Font.meta).foregroundStyle(Theme.ink3).monospacedDigit()
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            Divider().overlay(Color.white.opacity(0.08))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.chapters) { c in row(c).id(c.id) }
                    }
                    .padding(6)
                }
                .onAppear { proxy.scrollTo(model.chapter.id, anchor: .center) }
            }
        }
        .frame(width: 320, height: 440)
        .background(Color(hex: 0x1B1D22))
        .environment(\.colorScheme, .dark)
    }

    private func row(_ c: MergedChapter) -> some View {
        let current = model.isCurrent(c)
        let read = model.isRead(c)
        return Button { onPick(c) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.shortLabel(for: model.kind)).font(Theme.Font.body.weight(current ? .semibold : .regular))
                        .foregroundStyle(current ? .white : (read ? Theme.ink3 : Theme.ink))
                    if c.number != nil, let t = c.title, !Fmt.isJustNumber(t, c.number!) {
                        Text(t).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if model.isDownloaded(c) {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.accent)
                        .help("Downloaded")
                }
                if current {
                    Text("Reading").font(Theme.Font.meta.weight(.semibold)).foregroundStyle(Theme.accent)
                } else if read {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ink3)
                        .help("Read")
                }
            }
            .padding(.horizontal, 10).frame(minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 7).fill(current ? Theme.accent.opacity(0.22) : (hovered == c.id ? Color.white.opacity(0.06) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? c.id : (hovered == c.id ? nil : hovered) }
        .accessibilityLabel(c.displayTitle(for: model.kind) + (read ? ", read" : "") + (current ? ", reading now" : ""))
    }
}
