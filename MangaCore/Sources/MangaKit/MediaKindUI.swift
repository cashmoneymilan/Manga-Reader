import SwiftUI
import MangaCore

public extension MediaKind {
    /// Shelf / filter name: "Light Novels", "Webtoons", "Manga".
    var shelfLabel: String {
        switch self {
        case .manga: "Manga"; case .webtoon: "Webtoons"; case .comic: "Comics"
        case .novel: "Light Novels"; case .doujinshi: "Doujinshi"
        }
    }

    /// Kinds that occur in `matches`, in the fixed MediaKind order.
    static func present(in matches: [SeriesMatch]) -> [MediaKind] {
        let kinds = Set(matches.map(\.kind))
        return allCases.filter(kinds.contains)
    }
}

/// "Light Novel" tag on a cover, for anything that isn't manga.
public struct KindBadge: View {
    let kind: MediaKind
    public init(_ kind: MediaKind) { self.kind = kind }
    public var body: some View {
        if kind != .manga {
            Text(kind.label)
                .font(Theme.Font.label).foregroundStyle(.white)
                .padding(.horizontal, 8).frame(height: 22)
                .background(Capsule().fill(Color.black.opacity(0.62)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                .padding(8)
                .accessibilityLabel(kind.label)
        }
    }
}
