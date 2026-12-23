import SwiftUI

/// Shelf design tokens. Mirrors docs/design/tokens.css (change that first).
/// Manga's charcoal surfaces + Apple Books orange; filled buttons use dark ink on orange.
public enum Theme {
    public static let canvas = Color(hex: 0x101114)
    public static let surface = Color(hex: 0x1B1D22)
    public static let surface2 = Color(hex: 0x262931)
    public static let surface3 = Color(hex: 0x30343D)
    public static let band = Color(hex: 0x1A1C21)       // alternating section band: a clear step up from the canvas, like Apple Books
    public static let sidebar = Color(hex: 0x1B1D22)    // the sidebar floats *above* the canvas (lighter), as in Apple Books
    public static let ink = Color.white
    public static let ink2 = Color(red: 235/255, green: 235/255, blue: 245/255).opacity(0.80)
    public static let ink3 = Color(red: 235/255, green: 235/255, blue: 245/255).opacity(0.62)
    public static let hair = Color.white.opacity(0.08)
    public static let hair2 = Color.white.opacity(0.15)
    public static let accent = Color(hex: 0xFF9F0A)
    public static let accentPress = Color(hex: 0xE88F06)
    public static let onAccent = Color(hex: 0x1C1204)
    public static let selection = Color(hex: 0xFF9F0A).opacity(0.15)
    public static let green = Color(hex: 0x30D158)
    public static let yellow = Color(hex: 0xFFD60A)
    public static let red = Color(hex: 0xFF6961)
    public static let redFill = Color(hex: 0xFF453A)

    public static let coverRadius: CGFloat = 4
    public static let audioRadius: CGFloat = 8
    public static let cardRadius: CGFloat = 14
    public static let heroRadius: CGFloat = 20

    /// Page layout. Every Mac page uses one content column: `pageInset` from the column's edges, nothing capped narrower.
    public enum Layout {
        public static let pageInset: CGFloat = 48          // --page-inset
        public static let sidebarWidth: CGFloat = 232      // --sidebar-w
        public static let controlHeight: CGFloat = 36      // --control-h: pills, icon buttons, fields in headers
        public static let rowControlHeight: CGFloat = 30   // --row-control-h: buttons inside list rows
        public static let tileMinWidth: CGFloat = 220      // --tile-min: subject tiles
    }

    /// Four sizes per screen: 34 serif title, 20 serif section, 14 body, 12 meta.
    public enum Font {
        public static let title = SwiftUI.Font.system(size: 34, weight: .bold, design: .serif)
        public static let section = SwiftUI.Font.system(size: 22, weight: .bold, design: .serif)
        /// Feature headline above a store-style feature card ("The new book in A Court of Thorns and Roses is here.").
        public static let headline = SwiftUI.Font.system(size: 24, weight: .semibold, design: .serif)
        public static let eyebrow = SwiftUI.Font.system(size: 12, weight: .semibold)
        public static let body = SwiftUI.Font.system(size: 14)
        public static let bodyStrong = SwiftUI.Font.system(size: 14, weight: .semibold)
        public static let meta = SwiftUI.Font.system(size: 12, weight: .medium)
        public static let label = SwiftUI.Font.system(size: 12, weight: .bold)
    }
}

public extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// Reader page themes (tokens.css --pg-* / --tx-*).
public enum PageTheme: String, CaseIterable, Codable, Sendable, Identifiable {
    case white, sepia, paper, grey, night, black
    public var id: String { rawValue }
    public var name: String { rawValue.capitalized }
    public var background: UInt32 {
        switch self { case .white: 0xFFFFFF; case .sepia: 0xF4ECD8; case .paper: 0xECE9E2; case .grey: 0x4A4B4F; case .night: 0x1C1B19; case .black: 0x000000 }
    }
    public var text: UInt32 {
        switch self { case .white: 0x1D1D1F; case .sepia: 0x3B2F1E; case .paper: 0x2B2A28; case .grey: 0xECECED; case .night: 0xD9D3C7; case .black: 0xC8C8C8 }
    }
    public var isDark: Bool { self == .grey || self == .night || self == .black }
    public var css: (String, String) { (String(format: "#%06X", background), String(format: "#%06X", text)) }
}

public enum ReaderFont: String, CaseIterable, Codable, Sendable, Identifiable {
    case original, iowan, newYork, sf, charter, georgia
    public var id: String { rawValue }
    public var name: String {
        switch self { case .original: "Original"; case .iowan: "Iowan"; case .newYork: "New York"; case .sf: "San Francisco"; case .charter: "Charter"; case .georgia: "Georgia" }
    }
    public var css: String? {
        switch self {
        case .original: nil
        case .iowan: "'Iowan Old Style', 'Palatino', serif"
        case .newYork: "ui-serif, 'New York', serif"
        case .sf: "-apple-system, system-ui, sans-serif"
        case .charter: "'Charter', 'Bitstream Charter', serif"
        case .georgia: "Georgia, serif"
        }
    }
}

public enum ReaderLayout: String, CaseIterable, Codable, Sendable { case single, spread, scroll }

/// Reader preferences, shared by every book, saved in UserDefaults.
public struct ReaderSettings: Codable, Equatable, Sendable {
    public var theme: PageTheme = .night
    public var font: ReaderFont = .iowan
    public var fontSize: Double = 19       // px
    public var margin: Double = 1          // 0.5…2 multiplier
    public var lineHeight: Double = 1.5
    public var justify = false
    public var layout: ReaderLayout = .single

    public init() {}

    public static func load(defaultLayout: ReaderLayout) -> ReaderSettings {
        if let d = UserDefaults.standard.data(forKey: "booksReaderSettings"), let s = try? JSONDecoder().decode(ReaderSettings.self, from: d) { return s }
        var s = ReaderSettings(); s.layout = defaultLayout; return s
    }
    public func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: "booksReaderSettings") } }
}
