import SwiftUI
import Observation
import MangaCore
#if canImport(UIKit)
import UIKit
public typealias PlatformFont = UIFont
public typealias PlatformColor = UIColor
#else
import AppKit
public typealias PlatformFont = NSFont
public typealias PlatformColor = NSColor
#endif

// MARK: - Settings

/// Body typefaces offered by the light-novel reader (all ship with iOS and macOS).
public enum ReaderFace: String, Codable, CaseIterable, Sendable, Identifiable {
    case newYork, sanFrancisco, charter, iowan, georgia
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .newYork: "New York"; case .sanFrancisco: "San Francisco"; case .charter: "Charter"
        case .iowan: "Iowan"; case .georgia: "Georgia"
        }
    }

    public func font(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> PlatformFont {
        let base: PlatformFont
        switch self {
        case .newYork, .sanFrancisco:
            let system = PlatformFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            #if canImport(UIKit)
            let d = self == .newYork ? system.fontDescriptor.withDesign(.serif) : system.fontDescriptor
            base = d.map { UIFont(descriptor: $0, size: size) } ?? system
            #else
            let d = self == .newYork ? system.fontDescriptor.withDesign(.serif) : system.fontDescriptor
            base = d.flatMap { NSFont(descriptor: $0, size: size) } ?? system
            #endif
        case .charter: base = PlatformFont(name: bold ? "Charter-Bold" : "Charter-Roman", size: size) ?? ReaderFace.newYork.font(size, bold: bold)
        case .iowan: base = PlatformFont(name: bold ? "IowanOldStyle-Bold" : "IowanOldStyle-Roman", size: size) ?? ReaderFace.newYork.font(size, bold: bold)
        case .georgia: base = PlatformFont(name: bold ? "Georgia-Bold" : "Georgia", size: size) ?? ReaderFace.newYork.font(size, bold: bold)
        }
        guard italic else { return base }
        #if canImport(UIKit)
        var traits = base.fontDescriptor.symbolicTraits
        traits.insert(.traitItalic)
        return base.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: size) } ?? base
        #else
        var traits = base.fontDescriptor.symbolicTraits
        traits.insert(.italic)
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) ?? base
        #endif
    }
}

/// Page colours. Mirrors the --read-* tokens in docs/design/tokens.css (change those first).
public enum ReaderPaper: String, Codable, CaseIterable, Sendable, Identifiable {
    case dark, sepia, light
    public var id: String { rawValue }
    public var label: String { switch self { case .dark: "Dark"; case .sepia: "Sepia"; case .light: "Light" } }
    var hex: (bg: UInt32, ink: UInt32) {
        switch self {
        case .dark: (0x101114, 0xE3E3E8)
        case .sepia: (0xF6EEDC, 0x4A3A2A)
        case .light: (0xFFFFFF, 0x1C1C1E)
        }
    }
    public var background: Color { Color(hex: hex.bg) }
    public var ink: Color { Color(hex: hex.ink) }
    /// Page numbers, headings' kicker, chrome text on the page.
    public var ink2: Color { Color(hex: hex.ink, opacity: self == .light ? 0.5 : 0.55) }
    public var hairline: Color { Color(hex: hex.ink, opacity: 0.12) }
    public var scheme: ColorScheme { self == .dark ? .dark : .light }
    var platformInk: PlatformColor { PlatformColor(Color(hex: hex.ink)) }
    var platformInk2: PlatformColor { PlatformColor(ink2) }
}

public enum ReaderSpacing: String, Codable, CaseIterable, Sendable, Identifiable {
    case compact, normal, relaxed
    public var id: String { rawValue }
    public var label: String { switch self { case .compact: "Compact"; case .normal: "Normal"; case .relaxed: "Relaxed" } }
    public var icon: String { switch self { case .compact: "text.alignleft"; case .normal: "text.justify.left"; case .relaxed: "line.3.horizontal" } }
    public var lineHeight: CGFloat { switch self { case .compact: 1.25; case .normal: 1.42; case .relaxed: 1.62 } }
}

public enum ReaderMargins: String, Codable, CaseIterable, Sendable, Identifiable {
    case narrow, normal, wide
    public var id: String { rawValue }
    public var label: String { switch self { case .narrow: "Narrow"; case .normal: "Normal"; case .wide: "Wide" } }
    /// Side margin as a share of the page width (with a floor in points).
    public func inset(width: CGFloat) -> CGFloat {
        let f: CGFloat = switch self { case .narrow: 0.05; case .normal: 0.075; case .wide: 0.12 }
        return max(16, width * f)
    }
}

public enum ReaderLayout: String, Codable, CaseIterable, Sendable, Identifiable {
    case paged, scroll
    public var id: String { rawValue }
    public var label: String { self == .paged ? "Pages" : "Scroll" }
}

/// Light-novel reader preferences.
public struct TextReaderSettings: Codable, Equatable, Sendable {
    public var face: ReaderFace = .newYork
    public var size: Double = 19
    public var spacing: ReaderSpacing = .normal
    public var paper: ReaderPaper = .dark
    public var margins: ReaderMargins = .normal
    public var layout: ReaderLayout = .paged
    #if os(iOS)
    public var justified: Bool = false   // narrow column: justified text leaves wide gaps between words
    #else
    public var justified: Bool = true
    #endif

    public static let sizes: ClosedRange<Double> = 14...30
    public init() {}

    static let key = "textReaderSettings"
    public static var saved: TextReaderSettings { saved(key: key) }
    static func saved(key: String) -> TextReaderSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(TextReaderSettings.self, from: data) else { return TextReaderSettings() }
        return s
    }
    func save(key: String = TextReaderSettings.key) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Typesetting

/// Builds the chapter as attributed text: a centred heading, then the paragraphs.
public enum TextComposer {
    public static func heading(for chapter: MergedChapter) -> (kicker: String?, title: String) {
        let number = chapter.number.map { "Chapter \(MergedChapter.format($0))" }
        if let t = chapter.title, !t.isEmpty { return (number, t) }
        return (nil, number ?? "Chapter")
    }

    public static func attributed(_ paragraphs: [String], chapter: MergedChapter, settings s: TextReaderSettings) -> NSAttributedString {
        let size = CGFloat(s.size)
        let out = NSMutableAttributedString()
        let ink = s.paper.platformInk

        let (kicker, title) = heading(for: chapter)
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.lineHeightMultiple = 1.1
        center.hyphenationFactor = 0
        if let kicker {
            let k = center.mutableCopy() as! NSMutableParagraphStyle
            k.paragraphSpacingBefore = size * 1.6
            k.paragraphSpacing = size * 0.5
            out.append(NSAttributedString(string: kicker.uppercased() + "\n", attributes: [
                .font: PlatformFont.systemFont(ofSize: max(11, size * 0.62), weight: .semibold),
                .foregroundColor: s.paper.platformInk2, .kern: 1.6, .paragraphStyle: k]))
        }
        let t = center.mutableCopy() as! NSMutableParagraphStyle
        t.paragraphSpacingBefore = kicker == nil ? size * 1.6 : 0
        t.paragraphSpacing = size * 2.2
        out.append(NSAttributedString(string: title + "\n", attributes: [
            .font: s.face.font(size * 1.4, bold: true), .foregroundColor: ink, .paragraphStyle: t]))

        let body = NSMutableParagraphStyle()
        body.lineHeightMultiple = s.spacing.lineHeight
        body.paragraphSpacing = size * 0.62
        body.alignment = s.justified ? .justified : .natural
        body.hyphenationFactor = s.justified ? 0.9 : 0.3
        let regular = s.face.font(size), italic = s.face.font(size, italic: true)
        for (i, p) in paragraphs.enumerated() {
            out.append(runs(p + (i == paragraphs.count - 1 ? "" : "\n"), regular: regular, italic: italic, ink: ink, style: body))
        }
        return out
    }

    /// One paragraph with its italic markers turned into italic runs.
    static func runs(_ text: String, regular: PlatformFont, italic: PlatformFont, ink: PlatformColor, style: NSParagraphStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var current = ""
        var inItalic = false
        func flush() {
            guard !current.isEmpty else { return }
            out.append(NSAttributedString(string: current, attributes: [.font: inItalic ? italic : regular, .foregroundColor: ink, .paragraphStyle: style]))
            current = ""
        }
        for ch in text {
            if ch == NovelText.italicOpen { flush(); inItalic = true }
            else if ch == NovelText.italicClose { flush(); inItalic = false }
            else { current.append(ch) }
        }
        flush()
        return out
    }

    /// SwiftUI text for scroll mode (italics kept).
    public static func swiftUIText(_ paragraph: String, settings s: TextReaderSettings) -> AttributedString {
        let regular = s.face.font(CGFloat(s.size)), italic = s.face.font(CGFloat(s.size), italic: true)
        var out = AttributedString()
        var current = ""
        var inItalic = false
        func flush() {
            guard !current.isEmpty else { return }
            var a = AttributedString(current)
            a.font = Font(inItalic ? italic : regular)
            out.append(a)
            current = ""
        }
        for ch in paragraph {
            if ch == NovelText.italicOpen { flush(); inItalic = true }
            else if ch == NovelText.italicClose { flush(); inItalic = false }
            else { current.append(ch) }
        }
        flush()
        return out
    }
}

/// The chapter laid out into fixed-size pages with TextKit (one text container per page).
@MainActor
public final class TextPagination {
    public let pageSize: CGSize
    let storage: NSTextStorage
    let layout = NSLayoutManager()
    private(set) var containers: [NSTextContainer] = []
    public var count: Int { containers.count }
    public var length: Int { storage.length }

    public init(_ text: NSAttributedString, pageSize: CGSize) {
        self.pageSize = pageSize
        storage = NSTextStorage(attributedString: text)
        storage.addLayoutManager(layout)
        layout.usesFontLeading = true
        guard pageSize.width > 40, pageSize.height > 40 else { return }
        while containers.count < 3000 {
            let c = NSTextContainer(size: pageSize)
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            containers.append(c)
            let r = layout.glyphRange(for: c)
            if r.length == 0 { layout.removeTextContainer(at: containers.count - 1); containers.removeLast(); break }
            if NSMaxRange(r) >= layout.numberOfGlyphs { break }
        }
    }

    public func characterRange(_ page: Int) -> NSRange {
        guard containers.indices.contains(page) else { return NSRange(location: 0, length: 0) }
        return layout.characterRange(forGlyphRange: layout.glyphRange(for: containers[page]), actualGlyphRange: nil)
    }

    public func page(forCharacter index: Int) -> Int {
        guard count > 0 else { return 0 }
        for p in 0..<count where NSMaxRange(characterRange(p)) > index { return p }
        return count - 1
    }

    /// Where a page starts, 0...1 through the chapter (the last page is 1, so it counts as finished).
    public func fraction(ofPage page: Int) -> Double {
        guard count > 1, length > 0 else { return count == 1 ? 1 : 0 }
        if page >= count - 1 { return 1 }
        return Double(characterRange(page).location) / Double(length)
    }

    public func page(forFraction f: Double) -> Int {
        if f >= 0.999 { return max(count - 1, 0) }
        // Positions are stored in 1/1000 steps (rounded down); aim half a step on so a page start
        // saved as 0.0484 → 0.048 doesn't land on the last line of the page before.
        return page(forCharacter: Int((f + 0.0005) * Double(length)))
    }

    /// Words from the start of `page` to the end (for "12 min left").
    public func wordsLeft(from page: Int) -> Int {
        guard containers.indices.contains(page) else { return 0 }
        let r = characterRange(page)
        let rest = (storage.string as NSString).substring(from: r.location)
        return rest.split(whereSeparator: \.isWhitespace).count
    }

    func draw(page: Int) {
        guard containers.indices.contains(page) else { return }
        let range = layout.glyphRange(for: containers[page])
        layout.drawBackground(forGlyphRange: range, at: .zero)
        layout.drawGlyphs(forGlyphRange: range, at: .zero)
    }
}

// MARK: - Page view

#if canImport(UIKit)
final class TextPageCanvas: UIView {
    var pagination: TextPagination? { didSet { setNeedsDisplay() } }
    var page = 0 { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) { super.init(frame: frame); isOpaque = false; backgroundColor = .clear; contentMode = .redraw }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) { pagination?.draw(page: page) }
}

/// One laid-out page, drawn straight from the shared layout manager.
public struct TextPageView: UIViewRepresentable {
    let pagination: TextPagination
    let page: Int
    public init(pagination: TextPagination, page: Int) { self.pagination = pagination; self.page = page }
    public func makeUIView(context: Context) -> UIView { TextPageCanvas(frame: CGRect(origin: .zero, size: pagination.pageSize)) }
    public func updateUIView(_ view: UIView, context: Context) {
        guard let v = view as? TextPageCanvas else { return }
        if v.pagination !== pagination { v.pagination = pagination }
        if v.page != page { v.page = page }
    }
}
#else
final class TextPageCanvas: NSView {
    var pagination: TextPagination? { didSet { needsDisplay = true } }
    var page = 0 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { pagination?.draw(page: page) }
}

/// One laid-out page, drawn straight from the shared layout manager.
public struct TextPageView: NSViewRepresentable {
    let pagination: TextPagination
    let page: Int
    public init(pagination: TextPagination, page: Int) { self.pagination = pagination; self.page = page }
    public func makeNSView(context: Context) -> NSView { TextPageCanvas(frame: CGRect(origin: .zero, size: pagination.pageSize)) }
    public func updateNSView(_ view: NSView, context: Context) {
        guard let v = view as? TextPageCanvas else { return }
        if v.pagination !== pagination { v.pagination = pagination }
        if v.page != page { v.page = page }
    }
}
#endif

// MARK: - Reader state

/// Pages for the current chapter at the current size and settings. Keeps the reading position (as a
/// fraction of the chapter) when the window, font or theme changes, and writes it back to the ReaderModel.
@MainActor @Observable
public final class TextPager {
    public private(set) var pagination: TextPagination?
    /// Current page (first page of the spread when two columns are shown).
    public private(set) var page = 0
    public private(set) var columns = 1
    @ObservationIgnored private var key = ""

    public init() {}

    /// Re-lays out when anything that changes the pages changed. `columns` = pages side by side.
    public func layout(_ model: ReaderModel, settings: TextReaderSettings, column: CGSize, columns: Int) {
        let k = "\(model.chapter.id)|\(model.source?.rawValue ?? "")|\(model.pages.first?.text?.count ?? 0)|\(Int(column.width))x\(Int(column.height))|\(columns)|\(settings.face)\(settings.size)\(settings.spacing)\(settings.paper)\(settings.justified)"
        guard k != key, model.phase == .ready else { return }
        key = k
        let fraction = model.fraction
        let text = TextComposer.attributed(model.paragraphs, chapter: model.chapter, settings: settings)
        let p = TextPagination(text, pageSize: column)
        pagination = p
        self.columns = columns
        page = align(p.page(forFraction: fraction))
    }

    public var count: Int { pagination?.count ?? 0 }
    /// Spreads (or pages) in the chapter.
    public var steps: Int { max(1, Int((Double(count) / Double(columns)).rounded(.up))) }
    public var step: Int { page / max(columns, 1) }
    public var atEnd: Bool { page + columns >= count }

    private func align(_ p: Int) -> Int { columns > 1 ? p - p % columns : p }

    public func go(to p: Int, _ model: ReaderModel) {
        guard let pagination, pagination.count > 0 else { return }
        page = align(min(max(p, 0), pagination.count - 1))
        let last = page + columns - 1 >= pagination.count - 1
        model.fraction = last ? 1 : pagination.fraction(ofPage: page)
    }

    public func go(step s: Int, _ model: ReaderModel) { go(to: s * columns, model) }

    public var minutesLeft: Int? {
        guard let pagination, pagination.count > 0 else { return nil }
        let words = pagination.wordsLeft(from: page)
        return words < 40 ? nil : NovelText.minutes(words: words)
    }
}

// MARK: - Appearance panel

/// Theme, typeface, size, spacing, margins and layout. Shown in a popover (Mac) or a sheet (iPhone).
public struct TextAppearancePanel: View {
    @Binding var settings: TextReaderSettings
    public init(settings: Binding<TextReaderSettings>) { _settings = settings }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ForEach(ReaderPaper.allCases) { paper in
                    Button { settings.paper = paper } label: {
                        VStack(spacing: 6) {
                            Text("Aa").font(.system(size: 20, weight: .semibold, design: .serif)).foregroundStyle(paper.ink)
                                .frame(maxWidth: .infinity).frame(height: 52)
                                .background(RoundedRectangle(cornerRadius: 12).fill(paper.background))
                                .overlay(RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(settings.paper == paper ? Theme.accent : Color.white.opacity(0.16),
                                                  lineWidth: settings.paper == paper ? 2 : 0.5))
                            Text(paper.label).font(Theme.Font.meta).foregroundStyle(settings.paper == paper ? Theme.ink : Theme.ink3)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(paper.label) theme")
                    .accessibilityAddTraits(settings.paper == paper ? .isSelected : [])
                }
            }

            HStack(spacing: 14) {
                Button { settings.size = max(TextReaderSettings.sizes.lowerBound, settings.size - 1) } label: {
                    Text("A").font(.system(size: 14, weight: .medium, design: .serif)).frame(width: 32, height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Smaller text")
                // No `step`: on the Mac that draws 17 tick marks under the track.
                Slider(value: Binding(get: { settings.size }, set: { settings.size = $0.rounded() }),
                       in: TextReaderSettings.sizes).tint(Theme.accent)
                    .accessibilityLabel("Text size")
                Button { settings.size = min(TextReaderSettings.sizes.upperBound, settings.size + 1) } label: {
                    Text("A").font(.system(size: 22, weight: .medium, design: .serif)).frame(width: 32, height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Larger text")
            }
            .foregroundStyle(Theme.ink)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ReaderFace.allCases) { face in
                        let on = settings.face == face
                        Button { settings.face = face } label: {
                            Text(face.label).font(Font(face.font(15)))
                                .padding(.horizontal, 14).frame(height: 36)
                                .foregroundStyle(on ? Color.white : Theme.ink2)
                                .background(Capsule().fill(on ? Theme.accent : Theme.surface3))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }

            row("Line spacing") {
                Picker("Line spacing", selection: $settings.spacing) {
                    ForEach(ReaderSpacing.allCases) { Text($0.label).tag($0) }
                }
            }
            row("Margins") {
                Picker("Margins", selection: $settings.margins) {
                    ForEach(ReaderMargins.allCases) { Text($0.label).tag($0) }
                }
            }
            row("Layout") {
                Picker("Layout", selection: $settings.layout) {
                    ForEach(ReaderLayout.allCases) { Text($0.label).tag($0) }
                }
            }
            Toggle("Justify text", isOn: $settings.justified)
                .font(Theme.Font.body).foregroundStyle(Theme.ink).tint(Theme.accent)
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Theme.Font.meta).foregroundStyle(Theme.ink3)
            content().pickerStyle(.segmented).labelsHidden()
        }
    }
}

// MARK: - Chapter list

/// Every chapter of the series for jumping around in the reader: the current one highlighted,
/// finished ones ticked. Scrolls to the current chapter when it appears.
public struct ChapterJumpList: View {
    let chapters: [MergedChapter]
    let currentID: String
    let isRead: (MergedChapter) -> Bool
    let onPick: (MergedChapter) -> Void
    @State private var filter = ""

    public init(chapters: [MergedChapter], currentID: String, isRead: @escaping (MergedChapter) -> Bool,
                onPick: @escaping (MergedChapter) -> Void) {
        self.chapters = chapters; self.currentID = currentID; self.isRead = isRead; self.onPick = onPick
    }

    private var shown: [MergedChapter] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return chapters }
        return chapters.filter { c in
            c.number.map { MergedChapter.format($0).hasPrefix(q) } == true || c.displayTitle.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
                TextField("Chapter number or title", text: $filter).textFieldStyle(.plain).font(Theme.Font.body)
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface2))
            .padding(.horizontal, 16).padding(.vertical, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { c in
                            row(c).id(c.id)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .onAppear { proxy.scrollTo(currentID, anchor: .center) }
            }
        }
    }

    private func row(_ c: MergedChapter) -> some View {
        let current = c.id == currentID
        let read = isRead(c)
        return Button { onPick(c) } label: {
            HStack(spacing: 12) {
                Text(c.displayTitle)
                    .font(current ? Theme.Font.bodyStrong : Theme.Font.body)
                    .foregroundStyle(current ? Theme.accent : (read ? Theme.ink3 : Theme.ink))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if current {
                    Text("Reading").font(Theme.Font.label).foregroundStyle(Theme.accent)
                } else if read {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ink3)
                        .accessibilityLabel("Read")
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 44)
            .background(current ? Theme.selection : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
