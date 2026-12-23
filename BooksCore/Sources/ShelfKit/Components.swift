import SwiftUI
import ShelfCore

/// Book cover at its natural shape, bottom-aligned in its slot (print books, not posters). Audiobooks get square
/// art. While loading or when there is no cover, a generated cover with the title and author.
public struct CoverView: View {
    let url: URL?
    let title: String
    let author: String
    let audio: Bool
    let width: CGFloat
    let height: CGFloat
    @State private var image: PlatformImage?
    @State private var failed = false

    public init(_ book: Book, width: CGFloat, height: CGFloat? = nil) {
        url = book.coverURL; title = book.title; author = book.authorLine; audio = book.mediaType == .audiobook
        self.width = width
        self.height = height ?? (book.mediaType == .audiobook ? width : width * 1.5)
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if let image {
                Image(platformImage: image).resizable().aspectRatio(contentMode: .fit)
                    .bookEdge(audio: audio)
            } else {
                GeneratedCover(title: title, author: author, audio: audio)
                    .frame(width: width, height: audio ? width : min(height, width * 1.5))
                    .opacity(failed || url == nil ? 1 : 0.55)
            }
        }
        .frame(width: width, height: height, alignment: .bottom)
        .task(id: url) {
            image = nil; failed = false
            guard let url else { failed = true; return }
            if let cached = await ImageLoader.shared.cachedImage(url) { image = cached; return }
            do {
                let img = try await ImageLoader.shared.image(url)
                // Open Library answers 1×1 GIFs for missing covers; treat tiny images as no cover.
                if img.size.width < 10 { failed = true } else { image = img }
            } catch { failed = true }
        }
    }
}

/// A cover made from the title for books with no art (and messy imported files).
public struct GeneratedCover: View {
    let title: String
    let author: String
    let audio: Bool
    public init(title: String, author: String, audio: Bool = false) { self.title = title; self.author = author; self.audio = audio }

    static let palettes: [(UInt32, UInt32)] = [(0x5B2A1C, 0xF4D9B5), (0x1F3A4A, 0xE6DCC8), (0x2F4A2A, 0xEDE3C9), (0x4A2440, 0xF2DCE6),
                                                (0x3B3326, 0xF4ECD8), (0x22304F, 0xDCE4F2), (0x6B3A12, 0xFBE7C6)]

    public var body: some View {
        let p = Self.palettes[abs(title.hashValue) % Self.palettes.count]
        GeometryReader { geo in
            VStack(spacing: geo.size.width * 0.06) {
                Rectangle().fill(Color(hex: p.1).opacity(0.5)).frame(width: geo.size.width * 0.3, height: 1)
                Text(title).font(.system(size: max(9, geo.size.width * 0.12), weight: .semibold, design: .serif))
                    .multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.6)
                Text(author).font(.system(size: max(7, geo.size.width * 0.07), weight: .medium)).textCase(.uppercase)
                    .lineLimit(2).multilineTextAlignment(.center).opacity(0.8)
                Rectangle().fill(Color(hex: p.1).opacity(0.5)).frame(width: geo.size.width * 0.3, height: 1)
            }
            .foregroundStyle(Color(hex: p.1))
            .padding(geo.size.width * 0.1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinearGradient(colors: [Color(hex: p.0), Color(hex: p.0).opacity(0.8)], startPoint: .top, endPoint: .bottom))
            .bookEdge(audio: audio)
        }
    }
}

/// Makes a flat cover look like a printed book, the way Apple Books does: a spine highlight on the left, a faint
/// gloss across the face, a hairline edge, and a soft drop shadow. Audiobook art is a square tile: gloss + shadow only.
public struct BookEdge: ViewModifier {
    let audio: Bool
    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: audio ? Theme.audioRadius : Theme.coverRadius, style: .continuous)
        content
            .overlay {
                if !audio {
                    HStack(spacing: 0) {
                        LinearGradient(stops: [.init(color: .black.opacity(0.28), location: 0), .init(color: .white.opacity(0.22), location: 0.45),
                                               .init(color: .black.opacity(0.12), location: 0.75), .init(color: .clear, location: 1)],
                                       startPoint: .leading, endPoint: .trailing).frame(width: 7)
                        Spacer(minLength: 0)
                    }
                }
            }
            .overlay(LinearGradient(colors: [.white.opacity(0.08), .clear, .black.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.5), radius: 12, y: 8)
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

public extension View {
    func bookEdge(audio: Bool = false) -> some View { modifier(BookEdge(audio: audio)) }
}

public struct ProgressBar: View {
    let value: Double
    var height: CGFloat = 3
    var tint: Color = Theme.accent
    public init(_ value: Double, height: CGFloat = 3, tint: Color = Theme.accent) { self.value = value; self.height = height; self.tint = tint }
    public var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(tint).frame(width: max(0, min(1, value)) * g.size.width)
            }
        }.frame(height: height)
    }
}

/// "EPUB" / "PDF" outline tag.
public struct FormatTag: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text.uppercased()).font(.system(size: 12, weight: .bold)).kerning(0.4).foregroundStyle(Theme.ink2)
            .padding(.horizontal, 6).frame(height: 20)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hair2, lineWidth: 1))
    }
}

/// Download progress ring with a stop square (tap to cancel).
public struct ProgressRing: View {
    let value: Double
    var size: CGFloat = 28
    var background: Color = Theme.surface
    public init(_ value: Double, size: CGFloat = 28, background: Color = Theme.surface) { self.value = value; self.size = size; self.background = background }
    public var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: 3)
            Circle().trim(from: 0, to: max(0.03, value)).stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
            RoundedRectangle(cornerRadius: 2).fill(Theme.accent).frame(width: size * 0.28, height: size * 0.28)
        }
        .frame(width: size, height: size)
        .animation(.linear(duration: 0.2), value: value)
    }
}

/// The one button family: capsule, filled orange (primary) or grey (secondary), dimmed when disabled.
public struct AccentButtonStyle: ButtonStyle {
    var filled: Bool
    var height: CGFloat
    public init(filled: Bool = true, height: CGFloat = Theme.Layout.controlHeight) { self.filled = filled; self.height = height }
    public func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, filled: filled, height: height) }
    struct Styled: View {
        let configuration: Configuration
        let filled: Bool
        let height: CGFloat
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.system(size: height > 40 ? 17 : (height < 32 ? 13 : 14), weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(filled ? Theme.onAccent : Theme.ink)
                .padding(.horizontal, height < 32 ? 14 : 18).frame(height: height)
                .background(Capsule().fill(filled ? (configuration.isPressed ? Theme.accentPress : Theme.accent) : Theme.surface3.opacity(configuration.isPressed ? 0.7 : 1)))
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.4)
        }
    }
}

/// Round member of the same family, for icon-only actions (Refresh, More, Downloads). Same height and grey as the pills.
public struct IconButtonStyle: ButtonStyle {
    var size: CGFloat
    public init(size: CGFloat = Theme.Layout.controlHeight) { self.size = size }
    public func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, size: size) }
    struct Styled: View {
        let configuration: Configuration
        let size: CGFloat
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.surface3.opacity(configuration.isPressed ? 0.7 : 1)))
                .contentShape(Circle())
                .opacity(enabled ? 1 : 0.4)
        }
    }
}

/// Centred empty state, as Apple Books does it: icon, title, one or two lines, actions. Fills the space it is given.
public struct EmptyStateView<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    let footnote: String?
    let actions: Actions
    public init(_ title: String, icon: String, message: String, footnote: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title; self.icon = icon; self.message = message; self.footnote = footnote; self.actions = actions()
    }
    public var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 44, weight: .light)).foregroundStyle(Theme.ink3).padding(.bottom, 4)
            Text(title).font(.system(size: 20, weight: .semibold))
            Text(message).font(Theme.Font.body).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
                .frame(maxWidth: 440).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) { actions }.padding(.top, 8)
            if let footnote {
                Text(footnote).font(Theme.Font.meta).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
                    .frame(maxWidth: 400).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 80)
    }
}

public extension EmptyStateView where Actions == EmptyView {
    init(_ title: String, icon: String, message: String) { self.init(title, icon: icon, message: message) { EmptyView() } }
}

/// Serif section header "Want to Read >" with an optional subtitle.
public struct SectionHeader: View {
    let title: String
    let subtitle: String?
    let action: (() -> Void)?
    public init(_ title: String, subtitle: String? = nil, action: (() -> Void)? = nil) { self.title = title; self.subtitle = subtitle; self.action = action }
    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            let label = HStack(spacing: 6) {
                Text(title).font(Theme.Font.section).foregroundStyle(Theme.ink)
                if action != nil { Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.ink3) }
            }
            if let action { Button(action: action) { label }.buttonStyle(.plain) } else { label }
            if let subtitle { Text(subtitle).font(Theme.Font.body).foregroundStyle(Theme.ink3) }
            Spacer(minLength: 0)
        }
    }
}

/// Neutral notice card with a yellow icon ("a source didn't answer") and an optional action.
public struct NoticeCard: View {
    let text: String
    let action: String?
    let onAction: (() -> Void)?
    public init(_ text: String, action: String? = nil, onAction: (() -> Void)? = nil) { self.text = text; self.action = action; self.onAction = onAction }
    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.yellow)
            Text(text).font(Theme.Font.body).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let action, let onAction { Button(action, action: onAction).buttonStyle(.plain).font(Theme.Font.bodyStrong).foregroundStyle(Theme.accent) }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hair, lineWidth: 1))
    }
}

public extension ShelfItem {
    /// Continue card line: "Page 52 of 304", "Chapter 12 of 20", "Ch. 14 · 6 h 12 m left".
    var progressLine: String {
        if isAudio {
            let ch = (position?.chapter ?? 0) + 1
            if let total = totalDuration { return "Ch. \(ch) · \(BookText.formatDuration(total * (1 - progress)) ?? "") left" }
            return "Chapter \(ch) of \(tracks.count)"
        }
        if finished { return "Finished" }
        return position?.label ?? "Not started"
    }
    var percentText: String { "\(Int((progress * 100).rounded()))%" }
}

public extension Book {
    /// "EPUB · 2.1 MB · Standard Ebooks" line for the first downloadable edition.
    var bestEditionLine: String? {
        guard let e = DownloadCenter.bestEdition(self) else { return nil }
        return [e.format?.label, BookText.formatSize(e.sizeBytes), e.source.name].compactMap { $0 }.joined(separator: " · ")
    }
}
