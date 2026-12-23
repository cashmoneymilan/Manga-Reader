import Foundation
import Testing
@testable import MangaCore
@testable import MangaKit

/// Minimal valid 1x1 PNG image so `ImageLoader` decodes real PlatformImages with zero network access.
private let tinyPNGData = Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2dIAAAAASUVORK5CYII=")!

private actor ChapterRequests {
    private var counts: [String: Int] = [:]
    func record(_ id: String) { counts[id, default: 0] += 1 }
    func count(_ id: String) -> Int { counts[id, default: 0] }
}

private struct MockPreloadSource: MangaSource {
    let requests = ChapterRequests()
    let id: SourceID = "mock"
    let name = "Mock"
    let baseURL = URL(string: "https://mock.invalid")!
    let imageHeaders: [String: String] = [:]
    let pagesByChapter: [String: [Page]]

    func search(_ query: String) async throws -> [MangaSummary] { [] }
    func details(_ manga: MangaSummary) async throws -> MangaDetails {
        MangaDetails(summary: manga, chapters: [])
    }
    func pages(_ chapter: Chapter) async throws -> [Page] {
        await requests.record(chapter.id)
        guard let list = pagesByChapter[chapter.id] else { throw SourceError.unavailable }
        return list
    }
}

@Suite struct ReaderPreloadTests {
    private func makeLocalPages(in dir: URL, chapterKey: String, count: Int) throws -> [Page] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try (0..<count).map { idx in
            let url = dir.appendingPathComponent("\(chapterKey)-p\(idx).png")
            try tinyPNGData.write(to: url)
            return Page(index: idx, imageURL: url)
        }
    }

    @Test @MainActor func showsSelectedCatalogThenMergesAlternatives() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let title = "Test Series"
        let selected = FakeSource(id: "selected", titles: [title], chapterNumbers: [1, 2])
        let other = FakeSource(id: "other", titles: [title], chapterNumbers: [2, 3])
        let app = AppModel(defaultMode: .single, directory: root, sources: [other, selected])
        let series = SeriesMatch(id: Aggregator.seriesKey(title, kind: .manga), title: title, sources: [selected.summary(title)])
        var observed: [[Double]] = []
        let list = await app.chapters(for: series) { first in
            observed.append(first.chapters.compactMap(\.number))
        }
        observed.append(list.chapters.compactMap(\.number))
        #expect(observed == [[1, 2], [1, 2, 3]])
        #expect(list.chapters.first(where: { $0.number == 2 })?.options.map(\.sourceID) == ["other", "selected"])
        #expect(app.cachedChapters(series.id)?.chapters == list.chapters)
        #expect(app.library.entry(series.id) == nil)
    }

    @Test @MainActor func preloadsDeepInChapterAndNextChapterForInstantHandoff() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reader-preload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let ch1Pages = try makeLocalPages(in: root.appendingPathComponent("imgs"), chapterKey: "c1", count: 30)
        let ch2Pages = try makeLocalPages(in: root.appendingPathComponent("imgs"), chapterKey: "c2", count: 18)
        let ch3Pages = try makeLocalPages(in: root.appendingPathComponent("imgs"), chapterKey: "c3", count: 10)

        let source = MockPreloadSource(pagesByChapter: ["c1": ch1Pages, "c2": ch2Pages, "c3": ch3Pages])
        let app = AppModel(defaultMode: .single, directory: root, sources: [source])

        let summary = MangaSummary(sourceID: "mock", id: "s1", title: "Test Series", coverURL: nil, url: URL(string: "https://mock.invalid/s1")!)
        let series = SeriesMatch(id: "test-series", title: "Test Series", sources: [summary])
        let chapters = [
            MergedChapter(id: "ch1", number: 1, title: "One", options: [Chapter(sourceID: "mock", id: "c1", url: summary.url, number: 1)]),
            MergedChapter(id: "ch2", number: 2, title: "Two", options: [Chapter(sourceID: "mock", id: "c2", url: summary.url, number: 2)]),
            MergedChapter(id: "ch3", number: 3, title: "Three", options: [Chapter(sourceID: "mock", id: "c3", url: summary.url, number: 3)]),
        ]

        let list = MergedChapterList(series: series, chapters: chapters, details: [], failures: [])
        await app.prepareReading(list)
        #expect(app.library.entry(series.id)?.progress == nil)
        #expect(app.imageLoader.cachedImageSync(ch1Pages[0].imageURL) != nil)
        #expect(app.takePrepared(seriesID: "different", chapter: chapters[0], prefer: nil) == nil)
        #expect(app.takePrepared(seriesID: series.id, chapter: chapters[0], prefer: "other") == nil)

        let reader = ReaderModel(app: app, series: series, chapters: chapters, start: chapters[0])
        await reader.load()
        #expect(await source.requests.count("c1") == 1)
        #expect(reader.phase == .ready)
        #expect(reader.pages.count == 30)

        // Wait briefly for background preloads to finish (all local files, finishes in milliseconds).
        for _ in 0..<40 {
            if !reader.nextChapterPreviewPages.isEmpty,
               app.imageLoader.cachedImageSync(ch1Pages[25].imageURL) != nil,
               app.imageLoader.cachedImageSync(ch2Pages[14].imageURL) != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        // Deep in-chapter RAM preload (25 pages ahead from page 0).
        #expect(app.imageLoader.cachedImageSync(ch1Pages[0].imageURL) != nil)
        #expect(app.imageLoader.cachedImageSync(ch1Pages[15].imageURL) != nil)
        #expect(app.imageLoader.cachedImageSync(ch1Pages[25].imageURL) != nil)

        // Next chapter is already preloaded while still on page 0, with preview pages & first 15 pages in RAM.
        #expect(reader.nextChapterPreviewPages.count == 18)
        #expect(app.imageLoader.cachedImageSync(ch2Pages[0].imageURL) != nil)
        #expect(app.imageLoader.cachedImageSync(ch2Pages[14].imageURL) != nil)

        // Synchronous handoff to Chapter 2 with zero `.loading` flash!
        let advanced = reader.nextChapterIfReady()
        #expect(advanced == true)
        #expect(reader.phase == .ready)
        #expect(reader.chapter.id == "ch2")
        #expect(reader.page == 0)
        #expect(reader.pages.count == 18)

        // Previous chapter (Chapter 1) is preserved for instant swipe-back.
        #expect(reader.previousChapterPreviewPages.count == 30)

        // Wait for Chapter 3 preload to kick in automatically.
        for _ in 0..<40 {
            if !reader.nextChapterPreviewPages.isEmpty,
               app.imageLoader.cachedImageSync(ch3Pages[0].imageURL) != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(reader.nextChapterPreviewPages.count == 10)
        #expect(app.imageLoader.cachedImageSync(ch3Pages[0].imageURL) != nil)

        // Synchronous swipe-back to the end of Chapter 1.
        let wentBack = reader.previousChapterIfReady(toEnd: true)
        #expect(wentBack == true)
        #expect(reader.phase == .ready)
        #expect(reader.chapter.id == "ch1")
        #expect(reader.page == 29)

        reader.cancelPreloads()
    }
}
