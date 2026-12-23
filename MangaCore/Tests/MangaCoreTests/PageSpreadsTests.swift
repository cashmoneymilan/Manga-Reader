import Foundation
import Testing
import MangaKit

@Test func spreadCoverAlone() {
    let s = PageSpreads.spreads(pages: Array(0..<5), aspects: [:])
    #expect(s.map(\.pages) == [[0], [1, 2], [3, 4]])
}

@Test func spreadRightToLeftOrder() {
    let s = PageSpread([1, 2])
    #expect(s.onScreen(.rightToLeft) == [2, 1])
    #expect(s.onScreen(.leftToRight) == [1, 2])
    #expect(s.start == 1)
}

@Test func spreadWidePageAlone() {
    // Page 3 is an already-joined spread: alone, and pairing starts again after it.
    let s = PageSpreads.spreads(pages: Array(0..<7), aspects: [3: 1.4, 1: 0.7])
    #expect(s.map(\.pages) == [[0], [1, 2], [3], [4, 5], [6]])
    // A wide page right after a single page leaves that page alone too.
    let t = PageSpreads.spreads(pages: Array(0..<4), aspects: [2: 1.5])
    #expect(t.map(\.pages) == [[0], [1], [2], [3]])
}

@Test func spreadOddPageAtEnd() {
    let s = PageSpreads.spreads(pages: Array(0..<4), aspects: [:])
    #expect(s.map(\.pages) == [[0], [1, 2], [3]])
    #expect(PageSpreads.spreads(pages: [0], aspects: [:]).map(\.pages) == [[0]])
    #expect(PageSpreads.spreads(pages: [], aspects: [:]).isEmpty)
}

@Test func spreadMapsBackToSinglePage() {
    let s = PageSpreads.spreads(pages: Array(0..<6), aspects: [:])
    let i = PageSpreads.index(of: 4, in: s)
    #expect(i == 2)
    // Back to one page: the reader opens the earlier page of the spread (the right one in manga).
    #expect(s[i!].start == 3)
    #expect(PageSpreads.index(of: 9, in: s) == nil)
    let single = PageSpreads.spreads(pages: Array(0..<6), aspects: [:], paired: false)
    #expect(single.map(\.pages) == (0..<6).map { [$0] })
    #expect(PageSpreads.index(of: s[i!].start, in: single) == 3)
}
