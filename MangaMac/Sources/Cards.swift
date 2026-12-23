import SwiftUI
import MangaCore
import MangaKit

// MARK: Formatting

@MainActor enum Fmt {
    /// "Chapter 205: The Sword (2)" -> "The Sword (2)"; "" when the chapter has no own title.
    static func chapterSubtitle(_ display: String) -> String {
        guard display.hasPrefix("Chapter "), let colon = display.firstIndex(of: ":") else { return display.hasPrefix("Chapter ") ? "" : display }
        return display[display.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }

    /// "Chapter 220, The Final Chapter" (commas, not colons, per the mockup); "Issue #12, ..." for comics.
    static func chapterLine(_ c: MergedChapter, kind: MediaKind = .manga) -> String {
        switch (c.number, c.title) {
        case let (n?, t?) where !t.isEmpty && !isJustNumber(t, n): "\(c.shortLabel(for: kind)), \(t)"
        case (.some, _): c.shortLabel(for: kind)
        case let (nil, t?): t
        default: "Untitled chapter"
        }
    }

    /// Some sources title a chapter "Chapter 12"; don't repeat it.
    static func isJustNumber(_ title: String, _ n: Double) -> Bool {
        let t = title.lowercased().replacingOccurrences(of: "chapter", with: "").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return t == MergedChapter.format(n) || t.isEmpty
    }

    static func number(_ n: Double?) -> String { n.map(MergedChapter.format) ?? "" }

    /// "Today", "Yesterday", "4 days ago", "3 weeks ago".
    static func day(_ date: Date?) -> String {
        guard let date else { return "" }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.dateTimeStyle = .numeric
        return f.localizedString(for: date, relativeTo: .now)
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MMM d, yyyy"; return f
    }()
    static func date(_ d: Date?) -> String { d.map(dateFormatter.string) ?? "" }

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    /// "MangaPill +2" for a chapter's sources.
    static func sources(_ c: MergedChapter, _ app: AppModel) -> String {
        var seen = Set<SourceID>()
        let ids = c.options.map(\.sourceID).filter { seen.insert($0).inserted }
        guard let first = ids.first else { return "" }
        return ids.count > 1 ? "\(app.sourceName(first)) +\(ids.count - 1)" : app.sourceName(first)
    }

    /// Author, years if known, status, chapter count, joined by commas (no dot separators).
    static func facts(_ list: MergedChapterList?) -> String {
        guard let list else { return "" }
        var parts: [String] = []
        if let authors = list.details.first(where: { !$0.authors.isEmpty })?.authors { parts.append(authors.prefix(2).joined(separator: " and ")) }
        if let status = list.details.map(\.status).first(where: { $0 != .unknown }), !status.label.isEmpty { parts.append(status.label) }
        let word = list.series.kind.chapterWord.lowercased()
        let main = list.mainChapterCount; if main > 0 { parts.append("\(main) \(word)\(main == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Cover card

/// 148 pt cover with title and a grey line under it (Home rows, grids).
struct SeriesCard: View {
    let cover: URL?
    let title: String
    var meta: String = ""
    var badge: Int = 0
    var dim = false
    var width: CGFloat? = Metrics.coverWidth
    var kind: MediaKind = .manga
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverView(cover, badge: badge)
                .overlay(alignment: .bottomLeading) { KindBadge(kind) }
                .scaleEffect(hover ? 1.02 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hover)
            Text(title).font(Theme.Font.bodyStrong).lineLimit(1).truncationMode(.tail).padding(.top, 8)
            Text(meta.isEmpty ? " " : meta).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1).padding(.top, 2)
                .accessibilityHidden(meta.isEmpty)
        }
        .frame(width: width)
        .opacity(dim ? 0.55 : 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
    }
}

struct SkeletonCard: View {
    var width: CGFloat = Metrics.coverWidth
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: Theme.coverRadius, style: .continuous)
                .fill(LinearGradient(colors: [Theme.surface, Theme.surface2, Theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing))
                .aspectRatio(2/3, contentMode: .fit)
            SkeletonBar(width: width * 0.7, height: 12)
            SkeletonBar(width: width * 0.45, height: 10, color: Theme.surface)
        }
        .frame(width: width)
    }
}

/// A horizontal row of cards that scrolls when the window is narrow.
struct CardRow<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: Metrics.rowGap) { content }
                .padding(.vertical, 12).padding(.horizontal, 2)
        }
        .scrollIndicators(.never)
        .padding(.vertical, -12)
    }
}

// MARK: Source chips row

/// Every source with its status for one series: count of chapters, "didn't answer", or a grey "not available".
struct SourceChipsRow: View {
    @Environment(AppModel.self) private var app
    let series: SeriesMatch
    let list: MergedChapterList?
    var highlightFirst = true

    /// Sources that can actually serve the series get a pill; the rest collapse into one quiet line.
    var body: some View {
        let (have, missing) = split
        HStack(spacing: 8) {
            ForEach(Array(have.enumerated()), id: \.offset) { i, chip in
                SourceChip(chip.name, detail: chip.detail, dot: chip.dot, selected: highlightFirst && i == 0 && chip.dot == .ok)
            }
            if !missing.isEmpty {
                Text("Not on \(missing.joined(separator: ", "))")
                    .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                    .lineLimit(1).padding(.leading, 6)
            }
        }
    }

    private var split: (have: [(name: String, detail: String?, dot: SourceDot)], missing: [String]) {
        var have: [(name: String, detail: String?, dot: SourceDot)] = []
        var missing: [String] = []
        let found = Set(series.sourceIDs)
        for (id, name) in app.sourceNames {
            guard found.contains(id) else { missing.append(name); continue }
            guard let list else { have.append((name, nil, .ok)); continue }
            if let d = list.details.first(where: { $0.summary.sourceID == id }) {
                if d.chapters.isEmpty { missing.append(name) } else { have.append((name, "\(d.chapters.count)", .ok)) }
            } else if list.failures.contains(where: { $0.sourceID == id }) {
                have.append((name, "didn't answer", .warn))
            } else {
                have.append((name, nil, .ok))
            }
        }
        return (have, missing)
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxW { y += rowH + spacing; x = 0; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: y == 0 ? widest : (proposal.width ?? widest), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}
