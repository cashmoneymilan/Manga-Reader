import SwiftUI
import MangaCore

/// 2:3 cover with print-like corners and an optional "new chapters" badge.
public struct CoverView: View {
    let url: URL?
    let badge: Int
    public init(_ url: URL?, badge: Int = 0) { self.url = url; self.badge = badge }
    public var body: some View {
        Color.clear
            .aspectRatio(2/3, contentMode: .fit)
            .overlay { RemoteImage(url) }
            .clipShape(RoundedRectangle(cornerRadius: Theme.coverRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.coverRadius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
            .overlay(alignment: .topTrailing) {
                if badge > 0 { CountBadge(badge).padding(8) }
            }
    }
}

public struct CountBadge: View {
    @Environment(\.sectionAccent) private var accent
    let count: Int
    public init(_ count: Int) { self.count = count }
    public var body: some View {
        Text("\(count)")
            .font(Theme.Font.label)
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(minWidth: 22, minHeight: 22)
            .background(Capsule().fill(accent))
            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
    }
}

public struct ProgressLine: View {
    @Environment(\.sectionAccent) private var accent
    let fraction: Double
    public init(_ fraction: Double) { self.fraction = fraction }
    public var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(accent).frame(width: g.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 3)
    }
}

/// Status of one source for a series or chapter.
public enum SourceDot { case ok, warn, off
    var color: Color { switch self { case .ok: Theme.green; case .warn: Theme.orange; case .off: Theme.ink3 } }
}

public struct SourceChip: View {
    @Environment(\.sectionAccent) private var accent
    let name: String
    let detail: String?
    let dot: SourceDot
    let selected: Bool
    let compact: Bool
    public init(_ name: String, detail: String? = nil, dot: SourceDot = .ok, selected: Bool = false, compact: Bool = false) {
        self.name = name; self.detail = detail; self.dot = dot; self.selected = selected; self.compact = compact
    }
    public var body: some View {
        HStack(spacing: 6) {
            Circle().fill(dot.color).frame(width: 6, height: 6)
            Text(name).fontWeight(.semibold).foregroundStyle(selected ? Theme.ink : Theme.ink2)
            if let detail { Text(detail).monospacedDigit().foregroundStyle(Theme.ink3) }
        }
        .font(Theme.Font.meta)
        .lineLimit(1)
        .padding(.horizontal, compact ? 10 : 12)
        .frame(height: compact ? 24 : 30)
        .background(Capsule().fill(selected ? accent.opacity(0.14) : Theme.surface2))
        .overlay(Capsule().strokeBorder(selected ? accent.opacity(0.45) : Theme.hair, lineWidth: 1))
    }
}

/// Amber notice used when a source didn't answer.
public struct NoticeBar: View {
    let text: String
    let action: String?
    let onAction: (() -> Void)?
    public init(_ text: String, action: String? = nil, onAction: (() -> Void)? = nil) {
        self.text = text; self.action = action; self.onAction = onAction
    }
    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let action, let onAction {
                Button(action, action: onAction).buttonStyle(.plain).fontWeight(.semibold).frame(minHeight: 24)
            }
        }
        .font(Theme.Font.body)
        .foregroundStyle(Color(hex: 0xFFD089))
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.orange.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.orange.opacity(0.3), lineWidth: 0.5))
    }
}

/// Grey placeholder shapes while results load.
public struct SkeletonCover: View {
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: Theme.coverRadius).fill(Theme.surface).aspectRatio(2/3, contentMode: .fit)
            RoundedRectangle(cornerRadius: 6).fill(Theme.surface2).frame(width: 100, height: 12)
            RoundedRectangle(cornerRadius: 5).fill(Theme.surface).frame(width: 64, height: 10)
        }
    }
}

public extension MergedChapter {
    /// "Chapter 220" without the title.
    var shortLabel: String { number.map { "Chapter \(Self.format($0))" } ?? (title ?? "Chapter") }
}

public extension PublicationStatus {
    var label: String {
        switch self {
        case .ongoing: "Publishing"
        case .completed: "Finished"
        case .hiatus: "On hiatus"
        case .cancelled: "Cancelled"
        case .unknown: ""
        }
    }
}

public func relativeDate(_ date: Date?) -> String {
    guard let date else { return "" }
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .full
    return f.localizedString(for: date, relativeTo: .now)
}
