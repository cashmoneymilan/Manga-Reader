import SwiftUI
import ShelfCore

// Shared pieces of the reader chrome, the audiobook player and Downloads, styled to the approved mockups
// (docs/design: mac-6…9, iphone-7…12) and the live Apple Books captures (.ai/reviews/2026-10-31-reader/).
// Orange is kept for the primary action and the selected theme; everything else is ink on the page or surface.

// MARK: Highlights

public enum HighlightPalette {
    public static let colors: [(name: String, color: Color)] = [
        ("yellow", Color(hex: 0xFFD60A)), ("green", Color(hex: 0x30D158)), ("blue", Color(hex: 0x0A84FF)),
        ("pink", Color(hex: 0xFF375F)), ("purple", Color(hex: 0xBF5AF2)),
    ]
    public static func color(_ name: String) -> Color { colors.first { $0.name == name }?.color ?? colors[0].color }
}

// MARK: Themes & Settings

/// One page theme as Apple Books shows it: an "Aa" in the theme's own colours with the name under it, an orange ring when chosen.
public struct ThemeTile: View {
    let theme: PageTheme
    let selected: Bool
    let height: CGFloat
    let action: () -> Void
    public init(_ theme: PageTheme, selected: Bool, height: CGFloat = 72, action: @escaping () -> Void) {
        self.theme = theme; self.selected = selected; self.height = height; self.action = action
    }
    public var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text("Aa").font(.system(size: height * 0.36, weight: .regular, design: .serif))
                Text(theme.name).font(.system(size: 12, weight: .medium)).opacity(0.85)
            }
            .foregroundStyle(Color(hex: theme.text))
            .frame(maxWidth: .infinity).frame(height: height)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: theme.background)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? Theme.accent : Color.white.opacity(theme.isDark ? 0.12 : 0), lineWidth: selected ? 2.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.name) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The two-halves text size control ("A | A").
public struct TextSizeStepper: View {
    @Binding var size: Double
    let range: ClosedRange<Double>
    let height: CGFloat
    public init(size: Binding<Double>, range: ClosedRange<Double> = 13...32, height: CGFloat = 48) { _size = size; self.range = range; self.height = height }
    public var body: some View {
        HStack(spacing: 0) {
            Button { size = max(range.lowerBound, size - 1) } label: {
                Text("A").font(.system(size: 15, weight: .regular, design: .serif)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }.accessibilityLabel("Smaller text").disabled(size <= range.lowerBound)
            Rectangle().fill(Theme.hair2).frame(width: 1).padding(.vertical, 10)
            Button { size = min(range.upperBound, size + 1) } label: {
                Text("A").font(.system(size: 25, weight: .regular, design: .serif)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }.accessibilityLabel("Larger text").disabled(size >= range.upperBound)
        }
        .buttonStyle(.plain).foregroundStyle(Theme.ink)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface2))
    }
}

/// Grid of the six page themes.
public struct ThemeGrid: View {
    @Binding var theme: PageTheme
    let height: CGFloat
    public init(theme: Binding<PageTheme>, height: CGFloat = 72) { _theme = theme; self.height = height }
    public var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            ForEach(PageTheme.allCases) { t in ThemeTile(t, selected: theme == t, height: height) { theme = t } }
        }
    }
}

/// A settings row inside the Themes & Settings panel: label on the left, control on the right, hairline below.
public struct SettingRow<Control: View>: View {
    let label: String
    let last: Bool
    @ViewBuilder var control: Control
    public init(_ label: String, last: Bool = false, @ViewBuilder control: () -> Control) { self.label = label; self.last = last; self.control = control() }
    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(label).font(.system(size: 15)).foregroundStyle(Theme.ink)
                Spacer(minLength: 12)
                control
            }
            .frame(minHeight: 44)
            if !last { Divider().overlay(Theme.hair) }
        }
    }
}

public extension ReaderSettings {
    /// "Iowan, justified" for the Customize summary line.
    var customizeSummary: String {
        var parts = [font.name]
        switch layout { case .scroll: parts.append("scroll"); case .spread: parts.append("two pages"); case .single: break }
        if justify { parts.append("justified") }
        if margin != 1 { parts.append(margin < 1 ? "narrow margins" : "wide margins") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Contents / Highlights / Bookmarks

/// The rows of the Contents, Highlights and Bookmarks lists. Each host puts them in its own List / popover.
public struct ContentsRows: View {
    public enum Tab: Int, CaseIterable, Identifiable { case contents, highlights, bookmarks
        public var id: Int { rawValue }
        public var name: String { switch self { case .contents: "Contents"; case .highlights: "Highlights"; case .bookmarks: "Bookmarks" } }
    }
    let model: EpubReaderModel
    let tab: Tab
    let picked: () -> Void
    public init(model: EpubReaderModel, tab: Tab, picked: @escaping () -> Void) { self.model = model; self.tab = tab; self.picked = picked }

    public var body: some View {
        switch tab {
        case .contents:
            ForEach(model.book.toc) { e in
                let current = e.spineIndex == model.chapter
                Button { model.go(e); picked() } label: {
                    HStack(spacing: 12) {
                        Text(e.title).font(.system(size: 15, weight: current ? .semibold : .regular)).foregroundStyle(current ? Theme.accent : Theme.ink)
                            .padding(.leading, CGFloat(e.depth) * 16).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Text(current ? "Page \(model.page + 1) · \(percent(e.spineIndex, model.progression))" : percent(e.spineIndex, 0))
                            .font(.system(size: 13)).foregroundStyle(current ? Theme.accent : Theme.ink3).monospacedDigit()
                    }
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(current ? Theme.accent.opacity(0.14) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        case .highlights:
            let hs = model.item?.highlights ?? []
            if hs.isEmpty { emptyRow("Select text in the book to highlight it.", icon: "highlighter") }
            ForEach(hs) { h in
                Button { model.go(h); picked() } label: {
                    HStack(alignment: .top, spacing: 12) {
                        RoundedRectangle(cornerRadius: 2).fill(HighlightPalette.color(h.color)).frame(width: 4).padding(.vertical, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(h.chapterTitle ?? "Chapter \(h.chapter + 1)").font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                            Text(h.text).font(.system(size: 15, design: .serif)).foregroundStyle(Theme.ink).lineLimit(4).multilineTextAlignment(.leading)
                            if let n = h.note, !n.isEmpty { Text(n).font(.system(size: 13)).foregroundStyle(Theme.ink2).lineLimit(3) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { Button("Delete Highlight", role: .destructive) { model.removeHighlight(h.id) } }
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                .listRowBackground(Color.clear)
            }
        case .bookmarks:
            let bs = model.item?.bookmarks ?? []
            if bs.isEmpty { emptyRow("Use the bookmark button to mark a page.", icon: "bookmark") }
            ForEach(bs) { b in
                Button { model.go(b); picked() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bookmark.fill").font(.system(size: 13)).foregroundStyle(Theme.accent)
                        Text(b.label).font(.system(size: 15)).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Text(percent(b.chapter, b.progression)).font(.system(size: 13)).foregroundStyle(Theme.ink3).monospacedDigit()
                    }
                    .padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
    }

    private func percent(_ chapter: Int, _ progression: Double) -> String { "\(Int((model.book.total(chapter: chapter, progression: progression) * 100).rounded()))%" }

    private func emptyRow(_ text: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Theme.ink3)
            Text(text).font(Theme.Font.body).foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 12).padding(.vertical, 14)
        .listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

/// Search Book results: chapter name over a snippet. Shared by the Mac popover and the iPhone sheet.
public struct SearchHitRows: View {
    let model: EpubReaderModel
    let picked: () -> Void
    public init(model: EpubReaderModel, picked: @escaping () -> Void) { self.model = model; self.picked = picked }
    public var body: some View {
        ForEach(model.searchHits) { hit in
            Button { model.go(hit); picked() } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.chapterTitle ?? "Chapter \(hit.chapter + 1)").font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                    snippet(hit.snippet).font(.system(size: 14, design: .serif)).foregroundStyle(Theme.ink).lineLimit(3).multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            .listRowBackground(Color.clear)
        }
    }

    /// Bolds the query inside the snippet.
    private func snippet(_ s: String) -> Text {
        let q = model.searchQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let r = s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return Text(s) }
        return Text(s[..<r.lowerBound]) + Text(s[r]).bold() + Text(s[r.upperBound...])
    }
}

// MARK: Player

/// Square art on a blurred copy of itself inside a soft card (mac-8 / iphone-10). Book covers (LibriVox has
/// portrait art too) sit centred; square art fills the card.
public struct PlayerArtCard: View {
    let book: Book
    let size: CGFloat
    public init(_ book: Book, size: CGFloat) { self.book = book; self.size = size }
    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if book.mediaType == .audiobook {
            // Square art fills the slot, as in Apple Books.
            CoverView(book, width: size, height: size)
                .clipShape(shape)
                .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
        } else {
            // A portrait cover sits on a blurred copy of itself (iphone-10).
            ZStack {
                CoverView(book, width: size * 1.3, height: size * 1.3).blur(radius: 40).saturation(1.2).opacity(0.9)
                Color.black.opacity(0.18)
                let h = size * 0.8
                CoverView(book, width: h / 1.5, height: h).shadow(color: .black.opacity(0.4), radius: 22, y: 12)
            }
            .frame(width: size, height: size)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        }
    }
}

/// Apple's thin white capsule scrubber: 6 pt track, grows while dragging, no knob.
public struct Scrubber: View {
    @Binding var value: Double      // seconds
    let duration: Double
    let onCommit: (Double) -> Void
    @State private var dragging = false
    public init(value: Binding<Double>, duration: Double, onCommit: @escaping (Double) -> Void) { _value = value; self.duration = duration; self.onCommit = onCommit }
    public var body: some View {
        GeometryReader { g in
            let f = duration > 0 ? max(0, min(1, value / duration)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule().fill(Color.white.opacity(dragging ? 1 : 0.9)).frame(width: max(6, f * g.size.width))
            }
            .frame(height: dragging ? 10 : 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in dragging = true; value = max(0, min(duration, duration * v.location.x / g.size.width)) }
                .onEnded { v in dragging = false; let t = max(0, min(duration, duration * v.location.x / g.size.width)); value = t; onCommit(t) })
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(BookText.clock(value))
    }
}

/// Speed · back 15 · play/pause · forward 30 · sleep (iphone-10, mac-8).
public struct TransportRow: View {
    let player: AudioPlayer
    let big: Bool
    public init(player: AudioPlayer, big: Bool = true) { self.player = player; self.big = big }
    public var body: some View {
        let p = player
        HStack {
            Menu {
                ForEach(AudioPlayer.rates, id: \.self) { r in Button { p.rate = r } label: { Text(Self.rateText(r)) } }
            } label: {
                Text(Self.rateText(p.rate)).font(.system(size: 18, weight: .semibold)).monospacedDigit().frame(width: 64, height: 44).contentShape(Rectangle())
            }
            .plainMenu().menuIndicator(.hidden).fixedSize().accessibilityLabel("Speed")
            Spacer()
            Button { p.skip(-15) } label: { Image(systemName: "gobackward.15").font(.system(size: big ? 32 : 26, weight: .regular)).frame(width: 56, height: 56).contentShape(Rectangle()) }
                .accessibilityLabel("Back 15 seconds")
            Spacer()
            Button { p.toggle() } label: {
                ZStack {
                    if big { Circle().fill(.white).frame(width: 76, height: 76) }
                    Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: big ? 32 : 44, weight: .bold)).foregroundStyle(big ? Color.black : .white)
                        .offset(x: p.isPlaying || big == false ? 0 : 3)
                }
                .frame(width: 80, height: 80).contentShape(Circle())
            }
            .accessibilityLabel(p.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { p.skip(30) } label: { Image(systemName: "goforward.30").font(.system(size: big ? 32 : 26, weight: .regular)).frame(width: 56, height: 56).contentShape(Rectangle()) }
                .accessibilityLabel("Forward 30 seconds")
            Spacer()
            Menu {
                Button("Off") { p.setSleep(.off) }
                Button("End of Chapter") { p.setSleep(.endOfChapter) }
                ForEach([5, 15, 30, 45, 60], id: \.self) { m in Button("\(m) minutes") { p.setSleep(.at(.now.addingTimeInterval(Double(m) * 60))) } }
            } label: {
                Image(systemName: p.sleep == .off ? "moon" : "moon.fill").font(.system(size: 22)).foregroundStyle(p.sleep == .off ? .white : Theme.accent).frame(width: 64, height: 44).contentShape(Rectangle())
            }
            .plainMenu().menuIndicator(.hidden).fixedSize().accessibilityLabel("Sleep timer")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    public static func rateText(_ r: Float) -> String { (r == Float(Int(r)) ? String(Int(r)) : String(format: "%g", r)) + "×" }
}

public extension AudioPlayer {
    /// "Sleep: end of chapter · 6 h 12 m left in book"
    var statusLine: String {
        var parts: [String] = []
        if let s = sleep.label { parts.append("Sleep: \(s.lowercased())") }
        if let left = BookText.formatDuration(remainingInBook) { parts.append("\(left) left in book") }
        if parts.isEmpty { parts.append("Chapter \(trackIndex + 1) of \(tracks.count)") }
        return parts.joined(separator: " · ")
    }
    /// "Chapter 14 · 21:37 left" for the mini players.
    var miniLine: String { "\(track?.title ?? "") · \(BookText.clock(remainingInTrack)) left" }
}

/// Chapter row with number, title, length; the current one is highlighted, finished ones get a green check (mac-8).
public struct ChapterRow: View {
    let track: AudioTrack
    let current: Bool
    let done: Bool
    let remaining: TimeInterval?
    public init(_ track: AudioTrack, current: Bool, done: Bool, remaining: TimeInterval? = nil) { self.track = track; self.current = current; self.done = done; self.remaining = remaining }
    public var body: some View {
        HStack(spacing: 14) {
            Text("\(track.index + 1)").font(.system(size: 14)).foregroundStyle(current ? Theme.accent : Theme.ink3).monospacedDigit().frame(width: 26, alignment: .trailing)
            Text(track.title).font(.system(size: 15, weight: current ? .semibold : .regular)).foregroundStyle(done ? Theme.ink2 : Theme.ink).lineLimit(1)
            Spacer(minLength: 8)
            if current, let remaining { Text(BookText.clock(remaining) + " left").font(.system(size: 13)).foregroundStyle(Theme.ink2).monospacedDigit() }
            else if let d = track.duration { Text(BookText.clock(d)).font(.system(size: 13)).foregroundStyle(Theme.ink3).monospacedDigit() }
            if current { Image(systemName: "waveform").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent) }
            else if done { Image(systemName: "checkmark.circle").font(.system(size: 14)).foregroundStyle(Theme.green) }
        }
        .padding(.horizontal, 14).frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(current ? Color.white.opacity(0.08) : .clear))
        .contentShape(Rectangle())
    }
}

/// Dark gradient from the cover's colour down to near-black (iphone-10).
public struct PlayerBackground: View {
    let tint: Color
    public init(tint: Color) { self.tint = tint }
    public var body: some View {
        ZStack {
            Color(hex: 0x120D0B)
            LinearGradient(stops: [.init(color: tint, location: 0), .init(color: tint.opacity(0.7), location: 0.55), .init(color: tint.opacity(0.25), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }
}

// MARK: Downloads

/// "IN PROGRESS · 3" eyebrow above a Downloads group.
public struct Eyebrow: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text.uppercased()).font(.system(size: 13, weight: .semibold)).kerning(0.9).foregroundStyle(Theme.ink3)
    }
}

public extension DownloadJob {
    /// "EPUB · 1.2 MB · Standard Ebooks"
    var metaLine: String {
        let e = usedEdition ?? edition
        return [e.format?.label ?? (book.mediaType == .audiobook ? "MP3" : nil), BookText.formatSize(e.sizeBytes), e.source.name].compactMap { $0 }.joined(separator: " · ")
    }
    /// Right-hand status for in-progress rows: "1.5 of 3.1 MB", "Queued".
    var statusText: String? {
        switch state {
        case .downloading(_, let got, let total):
            return [BookText.formatSize(got), total.flatMap { BookText.formatSize($0) }].compactMap { $0 }.joined(separator: " of ")
        case .queued: return "Queued"
        default: return nil
        }
    }
    var isFailed: Bool { if case .failed = state { true } else { false } }
    var fraction: Double? { if case .downloading(let f, _, _) = state { f } else { nil } }
}

/// The text block of a Downloads row: title, meta line, then the state (progress bar, waiting text, failure reason
/// in red with the plain explanation after it, or the finished time). Each host adds the cover and the buttons.
public struct DownloadRowText: View {
    let job: DownloadJob
    let compact: Bool
    public init(_ job: DownloadJob, compact: Bool = false) { self.job = job; self.compact = compact }
    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(job.book.title).font(.system(size: compact ? 16 : 15, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            Text(job.metaLine).font(.system(size: compact ? 14 : 13)).foregroundStyle(Theme.ink3).lineLimit(1)
            switch job.state {
            case .downloading(let f, _, _):
                ProgressBar(f).padding(.top, 3).frame(maxWidth: compact ? .infinity : 640)
                if compact, let s = job.statusText { Text(s).font(.system(size: 14)).foregroundStyle(Theme.ink2).monospacedDigit() }
            case .queued:
                if !job.fallbacks.isEmpty { Text(job.fallbacks.last ?? "").font(.system(size: compact ? 15 : 14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
            case .waiting(let t):
                Text(t).font(.system(size: compact ? 15 : 14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            case .failed(let why, _):
                (Text(job.discarded == nil ? "Couldn't download. " : "Not a book. ").foregroundStyle(Theme.red) + Text(why).foregroundStyle(Theme.ink2))
                    .font(.system(size: compact ? 15 : 14)).fixedSize(horizontal: false, vertical: true)
            case .done:
                if let d = job.discarded { Text(d).font(.system(size: 13)).foregroundStyle(Theme.ink3) }
            }
        }
    }
}

public extension DownloadJob {
    /// "Use Anna's Archive" alternative edition, when the failure named one.
    var alternativeEdition: Edition? {
        if case .failed(_, let alt?) = state { return book.editions.first { $0.id == alt } }
        return nil
    }
}

public extension DownloadCenter {
    /// Group titles with counts: "In Progress · 3".
    func groupTitle(_ name: String, _ jobs: [DownloadJob]) -> String { jobs.isEmpty ? name : "\(name) · \(jobs.count)" }
}

public extension View {
    /// A menu that looks like its label (no bordered button), on both platforms.
    @ViewBuilder func plainMenu() -> some View {
        #if os(macOS)
        self.menuStyle(.borderlessButton)
        #else
        self.menuStyle(.button).buttonStyle(.plain)
        #endif
    }
}

public extension EpubReaderModel {
    /// Book-wide page numbers like Apple's "4 of 186": the current chapter's page count scaled by the chapter's share
    /// of the book. An estimate (it settles as chapters are laid out), but it reads the way a reader expects.
    var bookPages: (page: Int, total: Int)? {
        guard ready, pages > 0, book.spineWeights.indices.contains(chapter) else { return nil }
        let w = max(book.spineWeights[chapter], 0.002)
        let total = max(pages, Int((Double(pages) / w).rounded()))
        let before = Int((book.total(chapter: chapter, progression: 0) * Double(total)).rounded())
        return (min(total, before + page + 1), total)
    }
    /// "4 of 186 · 14 pages left in chapter"
    var footerLine: String {
        let left = pagesLeftInChapter
        let leftText = left == 0 ? "last page in chapter" : "\(left) page\(left == 1 ? "" : "s") left in chapter"
        if let bp = bookPages { return "\(bp.page) of \(bp.total) · \(leftText)" }
        return leftText
    }
}
