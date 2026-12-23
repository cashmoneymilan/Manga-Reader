import SwiftUI
import AppKit
import MangaCore
import MangaKit

/// Light-novel reader: TextKit pages (two columns side by side on a wide window) or one continuous
/// column, in Dark / Sepia / Light paper. Keys and clicks turn pages; the controls fade after 3 s.
struct TextReaderView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    let model: ReaderModel

    @State private var pager = TextPager()
    @State private var controls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var monitor: Any?
    @State private var showAppearance = false
    @State private var showChapters = false
    @State private var menuOpen = false
    @State private var scrollPara: Int?
    @State private var enteredFullScreen = false

    private var s: TextReaderSettings { app.textSettings }
    private var paper: ReaderPaper { s.paper }
    private var popoverOpen: Bool { showAppearance || showChapters || menuOpen }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                paper.background
                content(geo.size)
                topBar.opacity(controls ? 1 : 0).allowsHitTesting(controls)
                    .frame(maxHeight: .infinity, alignment: .top)
                bottomBar.opacity(controls && model.phase == .ready ? 1 : 0).allowsHitTesting(controls && model.phase == .ready)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                if let toast { toastView(toast) }
            }
            .animation(.easeOut(duration: 0.25), value: controls)
            .animation(.easeInOut(duration: 0.2), value: paper)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: toast)
            .onChange(of: layoutKey(geo.size), initial: true) { _, _ in relayout(geo.size) }
        }
        .environment(\.colorScheme, paper.scheme)
        .background(TrafficLights(x: 20, centerY: 34, hidden: !controls))
        .onContinuousHover { phase in if case .active = phase { poke() } }
        .onAppear { installKeys(); poke(); showToast(model.notice) }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            hideTask?.cancel(); toastTask?.cancel()
            NSCursor.setHiddenUntilMouseMoves(false)
            if enteredFullScreen, let w = NSApp.keyWindow, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        }
        .onChange(of: model.notice) { _, new in showToast(new) }
        .onChange(of: model.chapter.id) { _, _ in scrollPara = nil; poke() }
        .onChange(of: popoverOpen) { _, open in if !open { poke() } }
    }

    // MARK: Layout

    private let topInset: CGFloat = 76
    private let bottomInset: CGFloat = 64

    private func columns(_ size: CGSize) -> Int { size.width >= 1080 ? 2 : 1 }

    /// One page's text box: the slot minus margins, never wider than ~34 em.
    private func column(_ size: CGSize) -> CGSize {
        let cols = CGFloat(columns(size))
        let slot = size.width / cols
        let inset = s.margins.inset(width: slot) + (cols > 1 ? 12 : 24)
        let measure = CGFloat(s.size) * 34
        return CGSize(width: max(120, min(slot - inset * 2, measure)), height: max(120, size.height - topInset - bottomInset))
    }

    private func layoutKey(_ size: CGSize) -> String {
        "\(model.chapter.id)|\(model.phase)|\(model.source?.rawValue ?? "")|\(Int(size.width))x\(Int(size.height))|\(s.face)\(s.size)\(s.spacing)\(s.paper)\(s.margins)\(s.justified)\(s.layout)"
    }

    private func relayout(_ size: CGSize) {
        guard model.phase == .ready, s.layout == .paged else { return }
        pager.layout(model, settings: s, column: column(size), columns: columns(size))
    }

    @ViewBuilder private func content(_ size: CGSize) -> some View {
        switch model.phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text("Loading \(model.chapter.shortLabel)").font(Theme.Font.body).foregroundStyle(paper.ink2)
            }
        case .failed:
            message
        case .ready:
            if s.layout == .scroll { scroll(size) } else { paged(size) }
        }
    }

    private var message: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.orange)
            Text("This chapter didn't load").font(Theme.Font.section).foregroundStyle(paper.ink)
            Text(model.chapterSources.count > 1 ? "None of the \(model.chapterSources.count) sources could load it."
                 : "\(model.chapterSources.first.map(app.sourceName) ?? "The source") couldn't load \(model.chapter.shortLabel).")
                .font(Theme.Font.body).foregroundStyle(paper.ink2)
            HStack(spacing: 8) {
                Button("Try Again") { Task { await model.load() } }.buttonStyle(CapsuleButtonStyle(primary: true, height: 36, padding: 18))
                if model.hasNext {
                    Button("Next Chapter") { Task { await model.nextChapter() } }.buttonStyle(CapsuleButtonStyle(height: 36, padding: 18))
                }
            }
            .padding(.top, 4)
        }
    }

    private func paged(_ size: CGSize) -> some View {
        let cols = columns(size)
        let col = column(size)
        return ZStack {
            if let p = pager.pagination {
                HStack(spacing: 0) {
                    ForEach(0..<cols, id: \.self) { i in
                        let index = pager.page + i
                        VStack(spacing: 0) {
                            Color.clear.frame(height: topInset)
                            if index < p.count {
                                TextPageView(pagination: p, page: index).frame(width: col.width, height: col.height)
                            } else if index == p.count {
                                chapterEnd.frame(width: col.width, height: col.height)
                            } else {
                                Color.clear.frame(width: col.width, height: col.height)
                            }
                            Text(index < p.count ? "\(index + 1)" : "")
                                .font(Theme.Font.meta).monospacedDigit().foregroundStyle(paper.ink2)
                                .frame(height: bottomInset, alignment: .center)
                                .opacity(controls ? 0 : 1)
                        }
                        .frame(width: size.width / CGFloat(cols))
                    }
                }
                .id("\(model.chapter.id)#\(pager.page)")
                .transition(.opacity)
            }
            // Click the left or right side to turn pages; the middle shows the controls.
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle()).onTapGesture { backward() }.frame(width: size.width * 0.38)
                Color.clear.contentShape(Rectangle()).onTapGesture { poke() }
                Color.clear.contentShape(Rectangle()).onTapGesture { forward() }.frame(width: size.width * 0.38)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: pager.page)
    }

    private var chapterEnd: some View {
        VStack(spacing: 12) {
            Text("End of \(model.chapter.shortLabel)").font(Theme.Font.bodyStrong).foregroundStyle(paper.ink2)
            if model.hasNext {
                Button("Next Chapter") { Task { await model.nextChapter() } }
                    .buttonStyle(CapsuleButtonStyle(primary: true, height: 36, padding: 18))
            } else {
                Text("You're caught up.").font(Theme.Font.body).foregroundStyle(paper.ink2)
            }
        }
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
                .frame(maxWidth: .infinity).padding(.top, topInset + 24).padding(.bottom, CGFloat(s.size) * 1.6)
                ForEach(paras.indices, id: \.self) { i in
                    Text(TextComposer.swiftUIText(paras[i], settings: s))
                        .foregroundStyle(paper.ink)
                        .lineSpacing(CGFloat(s.size) * (scrollLineHeight - 1))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .id(i)
                }
                chapterEnd.frame(maxWidth: .infinity).padding(.vertical, 80).id(paras.count)
            }
            .frame(width: max(width, 200))
            .frame(maxWidth: .infinity)
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrollPara, anchor: .top)
        .onChange(of: scrollPara) { _, i in
            guard let i, model.phase == .ready, let total = offsets.last, total > 0 else { return }
            model.fraction = i >= paras.count - 1 ? 1 : Double(offsets[min(i, offsets.count - 1)]) / Double(total)
        }
        .onAppear {
            // Resume: the paragraph holding the saved position.
            guard let total = offsets.last, total > 0, model.fraction > 0.001 else { return }
            let target = Int(model.fraction * Double(total))
            scrollPara = offsets.firstIndex { $0 > target }.map { max($0 - 1, 0) } ?? max(paras.count - 1, 0)
        }
    }

    private var scrollLineHeight: CGFloat {
        switch s.spacing { case .compact: 1.25; case .normal: 1.42; case .relaxed: 1.62 }
    }

    /// Character offset where each paragraph starts; the last element is the total.
    private func charOffsets(_ paras: [String]) -> [Int] {
        var out: [Int] = [], n = 0
        for p in paras { out.append(n); n += p.count + 1 }
        out.append(n)
        return out
    }

    // MARK: Turning pages

    private func forward() {
        poke(hide: true)
        guard model.phase == .ready else { return }
        if s.layout == .scroll {
            let i = scrollPara ?? 0
            if i + 1 < model.paragraphs.count { withAnimation { scrollPara = min(i + 6, model.paragraphs.count) } }
            else if model.hasNext { Task { await model.nextChapter() } }
            return
        }
        if pager.page + pager.columns < pager.count { pager.go(to: pager.page + pager.columns, model) }
        else if model.hasNext { Task { await model.nextChapter() } }
    }

    private func backward() {
        poke(hide: true)
        guard model.phase == .ready else { return }
        if s.layout == .scroll {
            let i = scrollPara ?? 0
            if i > 0 { withAnimation { scrollPara = max(i - 6, 0) } }
            else if model.hasPrevious { Task { await model.previousChapter(toEnd: false) } }
            return
        }
        if pager.page > 0 { pager.go(to: pager.page - pager.columns, model) }
        else if model.hasPrevious { Task { await model.previousChapter(toEnd: true) } }
    }

    private func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            nonisolated(unsafe) let event = e
            let handled: Bool = MainActor.assumeIsolated { handleKey(event) }
            return handled ? nil : e
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard !MenuPresenter.shared.isOpen, !popoverOpen, !(event.window is NSPanel) else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        if mods == .command {
            switch event.charactersIgnoringModifiers {
            case "+", "=": app.textSettings.size = min(TextReaderSettings.sizes.upperBound, s.size + 1); return true
            case "-": app.textSettings.size = max(TextReaderSettings.sizes.lowerBound, s.size - 1); return true
            default: return false
            }
        }
        guard mods.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if let w = NSApp.keyWindow, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); enteredFullScreen = false; return true }
            nav.closeReader(); return true
        case 36, 76: // Return / Enter shows the controls
            controls ? poke(hide: true) : poke(); return true
        case 49: event.modifierFlags.contains(.shift) ? backward() : forward(); return true
        case 123: backward(); return true
        case 124: forward(); return true
        case 125: if s.layout == .scroll { return false }; forward(); return true
        case 126: if s.layout == .scroll { return false }; backward(); return true
        default: return false
        }
    }

    // MARK: Controls

    private func poke(hide: Bool = false) {
        hideTask?.cancel()
        if hide {
            if controls && !popoverOpen { controls = false; NSCursor.setHiddenUntilMouseMoves(true) }
            return
        }
        if !controls { controls = true }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !popoverOpen, model.phase == .ready else { return }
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

    private func toastView(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.left.arrow.right").foregroundStyle(Theme.orange)
            Text(text).font(Theme.Font.body.weight(.medium)).foregroundStyle(.white)
        }
        .padding(.leading, 12).padding(.trailing, 16).frame(height: 40)
        .background(Capsule().fill(Color(hex: 0x24262C).opacity(0.94)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 15, y: 10)
        .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 96)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .allowsHitTesting(false)
    }

    private var subtitle: String {
        var parts = [Fmt.chapterLine(model.chapter)]
        if model.phase == .ready, !model.sourceName.isEmpty { parts.append(model.isSaved ? "Saved on this Mac" : model.sourceName) }
        return parts.joined(separator: ", ")
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: 10) {
            PaperButton(icon: "chevron.left", help: "Close reader (Esc)", paper: paper) { nav.closeReader() }
                .padding(.trailing, 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.series.title).font(Theme.Font.bodyStrong).foregroundStyle(paper.ink).lineLimit(1)
                Text(subtitle).font(Theme.Font.meta).foregroundStyle(paper.ink2).lineLimit(1)
            }
            .padding(.top, 1)
            Spacer(minLength: 16)
            PaperButton(icon: "list.bullet", help: "Chapters", paper: paper, active: showChapters) { showChapters.toggle() }
                .popover(isPresented: $showChapters, arrowEdge: .bottom) {
                    ChapterJumpList(chapters: model.chapters, currentID: model.chapter.id, isRead: isRead) { c in
                        showChapters = false
                        Task { await model.open(c) }
                    }
                    .frame(width: 360, height: 480)
                    .background(Theme.surface)
                    .presentationBackground(Theme.surface)
                    .environment(\.colorScheme, .dark)
                }
            PaperButton(icon: "textformat.size", help: "Text and theme", paper: paper, active: showAppearance) { showAppearance.toggle() }
                .popover(isPresented: $showAppearance, arrowEdge: .bottom) {
                    @Bindable var app = app
                    TextAppearancePanel(settings: $app.textSettings).padding(20).frame(width: 360)
                        .background(Theme.surface)
                        .presentationBackground(Theme.surface)
                        .environment(\.colorScheme, .dark)
                }
            PaperButton(icon: "arrow.up.left.and.arrow.down.right", help: "Full screen", paper: paper) {
                if let w = NSApp.keyWindow { enteredFullScreen = !w.styleMask.contains(.fullScreen); w.toggleFullScreen(nil) }
            }
            MenuButton(help: "Source", width: 268, items: sourceItems) { open in
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(paper.ink)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(open ? Theme.accent.opacity(0.35) : paper.ink.opacity(0.08)))
                    .contentShape(Circle())
                    .onChange(of: open) { _, o in menuOpen = o }
            }
            .accessibilityLabel("Source")
        }
        .padding(.leading, 92).padding(.trailing, 20).padding(.top, 16)
        .frame(height: 76, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(stops: [.init(color: paper.background, location: 0),
                                           .init(color: paper.background.opacity(0.92), location: 0.7),
                                           .init(color: paper.background.opacity(0), location: 1)],
                                   startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }

    private func isRead(_ c: MergedChapter) -> Bool {
        guard let e = app.library.entry(model.series.id) else { return false }
        if e.readChapters.contains(c.id) { return true }
        if let t = e.readThrough, let n = c.number, n < t { return true }
        return false
    }

    private func sourceItems() -> [MenuItem] {
        var items: [MenuItem] = [.header("Source")]
        for id in model.chapterSources {
            let status = model.sourceStatus[id] ?? .untried
            let isCurrent = model.source == id
            let (detail, dot): (String, Color) = {
                switch status {
                case .loaded: return (isCurrent ? "✓ reading" : "loaded", Theme.green)
                case .saved: return (isCurrent ? "✓ saved on this Mac" : "saved", Theme.accent)
                case .failed: return ("didn't load", Theme.orange)
                case .untried: return ("not tried", Theme.ink3)
                }
            }()
            items.append(.button(app.sourceName(id), detail: detail, dot: dot) { Task { await model.switchSource(id) } })
        }
        return items
    }

    private var positionLabel: String {
        if s.layout == .scroll { return "\(Int((model.fraction * 100).rounded()))%" }
        guard pager.count > 0 else { return "" }
        let first = pager.page + 1, last = min(pager.page + pager.columns, pager.count)
        return first == last ? "\(first) of \(pager.count)" : "\(first)–\(last) of \(pager.count)"
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            chapterButton(next: false).frame(width: 150, alignment: .leading)
            if s.layout == .paged {
                PaperSlider(value: pager.step, steps: max(pager.steps - 1, 1), paper: paper) { pager.go(step: $0, model); poke() }
            } else {
                Spacer()
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text(positionLabel).font(Theme.Font.bodyStrong).monospacedDigit().foregroundStyle(paper.ink)
                if s.layout == .paged, let m = pager.minutesLeft {
                    Text("\(m) min left").font(Theme.Font.meta).foregroundStyle(paper.ink2)
                }
            }
            .frame(width: 96, alignment: .trailing)
            chapterButton(next: true).frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 40).padding(.bottom, 18)
        .frame(height: 76, alignment: .bottom)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [paper.background.opacity(0), paper.background], startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }

    @ViewBuilder private func chapterButton(next: Bool) -> some View {
        if next ? model.hasNext : model.hasPrevious {
            Button {
                Task { if next { await model.nextChapter() } else { await model.previousChapter() } }
            } label: {
                Label(next ? "Next chapter" : "Previous chapter", systemImage: next ? "chevron.right" : "chevron.left")
                    .labelStyle(ChapterLabelStyle(trailingIcon: next))
            }
            .buttonStyle(LinkButtonStyle(color: paper.ink)).font(Theme.Font.body)
        } else {
            Color.clear.frame(height: 1)
        }
    }
}

private struct ChapterLabelStyle: LabelStyle {
    let trailingIcon: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            if trailingIcon { configuration.title; configuration.icon.font(.system(size: 11, weight: .semibold)) }
            else { configuration.icon.font(.system(size: 11, weight: .semibold)); configuration.title }
        }
    }
}

/// Round button tinted for the current paper.
private struct PaperButton: View {
    let icon: String
    let help: String
    let paper: ReaderPaper
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(paper.ink)
        }
        .buttonStyle(RoundButtonStyle(size: 36, fill: active ? Theme.accent.opacity(0.35) : paper.ink.opacity(0.08)))
        .help(help).accessibilityLabel(help)
    }
}

/// The page scrubber in the paper's ink.
private struct PaperSlider: View {
    let value: Int
    let steps: Int
    let paper: ReaderPaper
    let onChange: (Int) -> Void
    @State private var dragging: Double?

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let frac = dragging ?? (steps > 0 ? Double(value) / Double(steps) : 0)
            ZStack(alignment: .leading) {
                Capsule().fill(paper.ink.opacity(0.16)).frame(height: 4)
                Capsule().fill(paper.ink.opacity(0.7)).frame(width: w * frac, height: 4)
                Circle().fill(paper.ink).frame(width: 13, height: 13).offset(x: w * frac - 6.5)
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let f = min(max(v.location.x / max(w, 1), 0), 1)
                dragging = f
                let step = Int((f * Double(steps)).rounded())
                if step != value { onChange(step) }
            }.onEnded { _ in dragging = nil })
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
