import SwiftUI

/// Manga design tokens. Mirrors docs/design/tokens.css (change that first).
/// BlackBox Retro family: charcoal surfaces, one blue accent.
public enum Theme {
    public static let canvas = Color(hex: 0x101114)
    public static let surface = Color(hex: 0x1B1D22)
    public static let surface2 = Color(hex: 0x262931)
    public static let surface3 = Color(hex: 0x30343D)
    public static let sidebar = Color(hex: 0x0B0C0F)
    public static let ink = Color.white
    public static let ink2 = Color(red: 235/255, green: 235/255, blue: 245/255).opacity(0.80)
    public static let ink3 = Color(red: 235/255, green: 235/255, blue: 245/255).opacity(0.62)
    public static let hair = Color.white.opacity(0.08)
    public static let hair2 = Color.white.opacity(0.15)
    public static let accent = Color(hex: 0x3D8BFF)
    public static let selection = accent.opacity(0.18)
    public static let green = Color(hex: 0x30D158)
    public static let orange = Color(hex: 0xFF9F0A)
    public static let red = Color(hex: 0xFF453A)

    public static let coverRadius: CGFloat = 10
    public static let cardRadius: CGFloat = 16
    public static let heroRadius: CGFloat = 20

    /// The four text sizes (Floor check, 31 Oct): 12 meta, 14 body, 20 section, 32 title.
    public enum Font {
        public static let meta = SwiftUI.Font.system(size: 12, weight: .medium)
        public static let label = SwiftUI.Font.system(size: 12, weight: .bold)
        public static let body = SwiftUI.Font.system(size: 14, weight: .regular)
        public static let bodyStrong = SwiftUI.Font.system(size: 14, weight: .semibold)
        public static let section = SwiftUI.Font.system(size: 20, weight: .bold)
        public static let title = SwiftUI.Font.system(size: 32, weight: .bold)
    }
}

public extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

private struct SectionAccentKey: EnvironmentKey {
    static let defaultValue: Color = Theme.accent
}

public extension EnvironmentValues {
    var sectionAccent: Color {
        get { self[SectionAccentKey.self] }
        set { self[SectionAccentKey.self] = newValue }
    }
}
