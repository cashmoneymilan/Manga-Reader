import SwiftUI
import UIKit

// iPad at regular width (full screen, or the wider side of Split View) gets bigger covers, more grid columns and
// text kept to a readable width. Everywhere else (every iPhone, the iPhone Duo, a narrow iPad window) `wideLayout`
// is false and nothing changes: the phone layout is the compact layout.

extension EnvironmentValues {
    /// iPad at regular width. Set once in RootView.
    @Entry var wideLayout = false
}

enum PadLayout {
    /// Cover width in scrolling rows.
    static let rowTile: CGFloat = 116
    static let wideRowTile: CGFloat = 150
    /// Longest comfortable line for cards and notes on a wide screen.
    static let readable: CGFloat = 680

    /// Cover grids: three columns on a phone; on a wide iPad as many 124–180 pt columns as fit (5 on an iPad mini, 7–8 on a big iPad in landscape).
    static func coverColumns(wide: Bool) -> [GridItem] {
        wide ? [GridItem(.adaptive(minimum: 124, maximum: 180), spacing: 18, alignment: .top)]
             : Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 3)
    }

    @MainActor static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Featured card width. `w` is the row's width inside its content margins (which already leave out the sidebar).
    /// Phone: one card 40 pt narrower than the row so the next one peeks in (minus the Duo's side column, as before).
    /// Wide iPad: two cards filling the row, three once it passes 1000 pt; the next one peeks into the right margin.
    static func heroWidth(container w: CGFloat, side: EdgeInsets, wide: Bool) -> CGFloat {
        guard wide else { return w - 40 - side.leading - side.trailing }
        let n: CGFloat = w >= 1000 ? 3 : 2
        return (w - 12 * (n - 1)) / n
    }
}

/// A tile's width: the row size (116 pt, 150 pt on a wide iPad), a fixed size, or the grid cell (`nil`).
enum TileWidth: ExpressibleByNilLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    case row, fixed(CGFloat), fill
    init(nilLiteral: ()) { self = .fill }
    init(integerLiteral value: Int) { self = .fixed(CGFloat(value)) }
    init(floatLiteral value: Double) { self = .fixed(CGFloat(value)) }

    func points(wide: Bool) -> CGFloat? {
        switch self {
        case .row: wide ? PadLayout.wideRowTile : PadLayout.rowTile
        case .fixed(let w): w
        case .fill: nil
        }
    }
}

extension View {
    /// Keeps a card or a block of text to a readable width on a wide iPad (left-aligned); no change on a phone.
    func readableWidth() -> some View { modifier(ReadableWidth()) }
}

private struct ReadableWidth: ViewModifier {
    @Environment(\.wideLayout) private var wide
    func body(content: Content) -> some View {
        if wide { content.frame(maxWidth: PadLayout.readable, alignment: .leading) } else { content }
    }
}

/// Lists on a wide iPad: rows sit in a centred column at most `maxWidth` wide instead of running across a 13-inch screen.
struct ReadableListMargins: ViewModifier {
    var maxWidth: CGFloat = 820
    @Environment(\.wideLayout) private var wide
    @State private var width: CGFloat = 0
    func body(content: Content) -> some View {
        // Only on a wide iPad, and only past the column width: a zero margin would replace the list's own insets.
        let margin = max(0, (width - maxWidth) / 2)
        Group {
            if wide && margin > 0 { content.contentMargins(.horizontal, margin, for: .scrollContent) } else { content }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

extension View {
    func readableListMargins(_ maxWidth: CGFloat = 820) -> some View { modifier(ReadableListMargins(maxWidth: maxWidth)) }
}

/// Lays its children out left to right and starts a new row when the next one doesn't fit (chips in a narrow column).
struct FlowRows: SwiftUI.Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].items.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + extra > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            let gap: CGFloat = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            rows[rows.count - 1].items.append(i)
            rows[rows.count - 1].width += gap + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows.filter { !$0.items.isEmpty }
    }
}
