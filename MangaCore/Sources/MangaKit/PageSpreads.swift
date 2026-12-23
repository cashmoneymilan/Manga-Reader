import Foundation

/// What a paged reader shows at once: one page, or two side by side like a printed book.
public struct PageSpread: Hashable, Sendable {
    /// Page indexes in reading order (the earlier page first).
    public let pages: [Int]

    public init(_ pages: [Int]) { self.pages = pages }

    /// The earlier page. A one-page reader opens this one when the screen goes back to single pages.
    public var start: Int { pages[0] }
    public func contains(_ page: Int) -> Bool { pages.contains(page) }

    /// The pages left to right on screen: right-to-left books put the earlier page on the right.
    public func onScreen(_ direction: ReadingDirection) -> [Int] {
        direction == .rightToLeft ? pages.reversed() : pages
    }
}

public enum PageSpreads {
    /// A page wider than tall (width / height above this) is already a joined spread and is shown alone.
    public static let wideAspect = 1.0

    /// Groups pages for a two-page reader. The first page (the cover) is alone, as is any page wider than tall;
    /// pairing starts again after it, and a page left over at the end is alone. Pages whose shape isn't known
    /// yet count as portrait. With `paired` false every page is its own spread.
    /// `fixed` is the spreads already read through: they're kept as they are and pairing continues after them, so a
    /// wide page found later re-pairs only pages ahead and never the spread on screen (7 Nov: pages jumped sides).
    public static func spreads(pages: [Int], aspects: [Int: Double], paired: Bool = true, fixed: [PageSpread] = []) -> [PageSpread] {
        guard paired else { return pages.map { PageSpread([$0]) } }
        let wide = { (p: Int) in (aspects[p] ?? 0.7) > wideAspect }
        var out: [PageSpread] = []
        var i = 0
        // The fixed prefix must be the start of this page list, in order; otherwise it's stale and ignored.
        let prefix = fixed.flatMap(\.pages)
        if !prefix.isEmpty, prefix.count <= pages.count, Array(pages.prefix(prefix.count)) == prefix {
            out = fixed
            i = prefix.count
        }
        while i < pages.count {
            let p = pages[i]
            if i == 0 || wide(p) || i + 1 >= pages.count || wide(pages[i + 1]) {
                out.append(PageSpread([p]))
                i += 1
            } else {
                out.append(PageSpread([p, pages[i + 1]]))
                i += 2
            }
        }
        return out
    }

    /// Where `page` sits in `spreads`, or nil if no spread shows it.
    public static func index(of page: Int, in spreads: [PageSpread]) -> Int? {
        spreads.firstIndex { $0.contains(page) }
    }
}
