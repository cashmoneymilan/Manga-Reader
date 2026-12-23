import Foundation
import Testing
import MangaCore
@testable import MangaKit

@Suite struct HomeArtworkTests {
    @Test func mixedCatalogTotals() {
        func list(_ numbers: [Double?]) -> MergedChapterList {
            let series = SeriesMatch(id: "blue-lock", title: "Blue Lock", sources: [])
            let rows = numbers.enumerated().map { i, n in
                MergedChapter(id: String(i), number: n, title: nil, options: [])
            }
            return MergedChapterList(series: series, chapters: rows, details: [], failures: [])
        }

        // Reproduce the counts from the Blue Lock run with a mixture of split and untitled rows.
        let numbered = (1...372).map { Double($0) as Double? }
        let splits = (1...85).map { Double($0) + 0.5 as Double? }
        let mixed = list(numbered + splits + [0, nil])
        #expect(mixed.entryHeading == "459 Entries")
        #expect(mixed.entrySummary == "372 chapters + 87 other entries")
        #expect(list([1, nil]).entrySummary == "1 chapter + 1 other entry")
        #expect(list([0.5, nil]).entrySummary == "2 entries")
        #expect(list([1]).entryHeading == "1 Chapter")
        #expect(list([1,2]).entrySummary == "2 chapters")
        #expect(list([]).entryHeading == "0 Chapters")
    }

    @Test func coldArtworkIsDecodedOnceAvailableAndScopedToItsLoader() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = ImageLoader(directory: directory)
        let other = ImageLoader(directory: directory.appendingPathComponent("other"))
        let bytes = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2dIAAAAASUVORK5CYII="))
        let urls = (1...5).map { directory.appendingPathComponent("\($0).png") }
        for url in urls { try bytes.write(to: url) }
        await first.primeArtwork([nil, urls[0], urls[0]] + urls)
        for url in urls.prefix(4) {
            #expect(first.cachedImageSync(url) != nil)
            #expect(other.cachedImageSync(url) == nil)
        }
        #expect(first.cachedImageSync(urls[4]) == nil)
        async let warm = first.image(urls[4])
        async let visible = first.image(urls[4])
        let (a, b) = try await (warm, visible)
        #expect(a === b)
    }
}
