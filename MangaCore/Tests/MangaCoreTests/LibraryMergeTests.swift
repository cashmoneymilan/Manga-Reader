import Foundation
import Testing
@testable import MangaCore
@testable import MangaKit

/// iCloud merging: a new device's imported reading list must never replace real reading.
@MainActor @Suite struct LibraryMergeTests {
    let series = SeriesMatch(id: "test-series", title: "Test Series", sources: [])

    func store() -> LibraryStore {
        LibraryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    func real(_ n: Double, at t: Date) -> ReadingProgress {
        ReadingProgress(chapterID: "n:\(Int(n))", chapterNumber: n, chapterTitle: "Chapter \(Int(n))",
                        page: 5, pageCount: 20, sourceID: SourceID(rawValue: "mangapill"), updatedAt: t)
    }

    func imported(_ n: Double, at t: Date) -> ReadingProgress {
        ReadingProgress(chapterID: "n:\(Int(n))", chapterNumber: n, chapterTitle: "Chapter \(Int(n))",
                        page: 0, pageCount: 0, sourceID: nil, updatedAt: t)
    }

    @Test func realReadingBeatsANewerImport() {
        let lib = store()
        var mine = LibraryEntry(series: series, followed: true, addedAt: .distantPast)
        mine.progress = real(200, at: .now.addingTimeInterval(-3600))
        mine.modifiedAt = mine.progress?.updatedAt
        lib.merge(remote: [mine])

        // An older chapter can have a newer timestamp.
        var duo = LibraryEntry(series: series, followed: true, addedAt: .now)
        duo.progress = imported(120, at: .now)
        duo.modifiedAt = .now
        lib.merge(remote: [duo])
        #expect(lib.entry("test-series")?.progress?.chapterNumber == 200)
    }

    @Test func freshDeviceTakesRealReading() {
        let lib = store()
        var duo = LibraryEntry(series: series, followed: true, addedAt: .now)
        duo.progress = imported(120, at: .now)
        duo.modifiedAt = .now
        lib.merge(remote: [duo])

        var phone = LibraryEntry(series: series, followed: true, addedAt: .distantPast)
        phone.progress = real(200, at: .now.addingTimeInterval(-3600))
        phone.modifiedAt = phone.progress?.updatedAt
        lib.merge(remote: [phone])
        #expect(lib.entry("test-series")?.progress?.chapterNumber == 200)
    }

    @Test func missingRemotePositionKeepsLocal() {
        let lib = store()
        var mine = LibraryEntry(series: series, followed: true, addedAt: .distantPast)
        mine.progress = real(200, at: .now.addingTimeInterval(-3600))
        lib.merge(remote: [mine])
        var duo = LibraryEntry(series: series, followed: true, addedAt: .now)
        duo.modifiedAt = .now
        lib.merge(remote: [duo])
        #expect(lib.entry("test-series")?.progress?.chapterNumber == 200)
    }

    @Test func newerRealReadingWins() {
        let lib = store()
        var a = LibraryEntry(series: series, followed: true, addedAt: .distantPast)
        a.progress = real(200, at: .now.addingTimeInterval(-3600))
        lib.merge(remote: [a])
        var b = a
        b.progress = real(205, at: .now)
        lib.merge(remote: [b])
        #expect(lib.entry("test-series")?.progress?.chapterNumber == 205)
    }
}

/// Two-page spreads keep the pairs already read when a wide page turns up later (7 Nov: pages jumped sides).
@Suite struct PageSpreadsFixedTests {
    @Test func widePageFoundLaterOnlyRepairsAhead() {
        let pages = Array(0..<8)
        let before = PageSpreads.spreads(pages: pages, aspects: [:])
        #expect(before.map(\.pages) == [[0], [1, 2], [3, 4], [5, 6], [7]])
        // Reading spread [3, 4]; page 2 turns out to be wide.
        let fixed = Array(before.prefix(3))
        let after = PageSpreads.spreads(pages: pages, aspects: [2: 1.5], fixed: fixed)
        #expect(Array(after.prefix(3)) == fixed)
        // Without the lock, the spread on screen would have moved.
        #expect(PageSpreads.spreads(pages: pages, aspects: [2: 1.5]).map(\.pages) == [[0], [1], [2], [3, 4], [5, 6], [7]])
    }

    @Test func pairsAheadUseNewShapes() {
        let pages = Array(0..<8)
        let fixed = [PageSpread([0]), PageSpread([1, 2])]
        let after = PageSpreads.spreads(pages: pages, aspects: [4: 1.5], fixed: fixed)
        #expect(after.map(\.pages) == [[0], [1, 2], [3], [4], [5, 6], [7]])
    }

    @Test func stalePrefixIsIgnored() {
        let after = PageSpreads.spreads(pages: Array(0..<3), aspects: [:], fixed: [PageSpread([0]), PageSpread([1, 2]), PageSpread([3, 4])])
        #expect(after.map(\.pages) == [[0], [1, 2]])
    }
}
