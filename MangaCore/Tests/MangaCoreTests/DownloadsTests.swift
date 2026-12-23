import Foundation
import Testing
@testable import MangaCore
@testable import MangaKit

@MainActor
@Suite("DownloadStoreTests")
struct DownloadStoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("manga-dl-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sampleSeries(_ id: String = "one-piece", title: String = "One Piece") -> SeriesMatch {
        SeriesMatch(
            id: id,
            title: title,
            sources: [MangaSummary(sourceID: "mangapill", id: "1", title: title,
                                   coverURL: URL(string: "https://example.com/cover.jpg"),
                                   url: URL(string: "https://example.com/manga/1")!)]
        )
    }

    private func sampleChapter(_ num: Double) -> MergedChapter {
        let ch = Chapter(sourceID: "mangapill", id: "ch-\(Int(num))",
                         url: URL(string: "https://example.com/ch/\(Int(num))")!, number: num, title: "Title \(Int(num))")
        return MergedChapter(id: "num:\(Int(num))", number: num, title: ch.title, options: [ch])
    }

    private func writeFakeDownload(in root: URL, series: SeriesMatch, chapter: MergedChapter, withCover: Bool = true) throws {
        let seriesDir = root.appendingPathComponent(DownloadStore.safe(series.id), isDirectory: true)
        let dir = seriesDir.appendingPathComponent(DownloadStore.safe(chapter.id), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pageData = Data([0x89, 0x50, 0x4E, 0x47])
        try pageData.write(to: dir.appendingPathComponent("000.png"))
        if withCover {
            try pageData.write(to: seriesDir.appendingPathComponent(DownloadStore.coverFile))
        }
        let record = DownloadedChapter(
            seriesID: series.id,
            seriesTitle: series.title,
            coverURL: series.coverURL,
            chapter: chapter,
            sourceID: "mangapill",
            files: ["000.png"],
            bytes: Int64(pageData.count),
            savedAt: .now
        )
        try JSONEncoder.manga.encode(record).write(to: dir.appendingPathComponent("chapter.json"))
    }

    @Test func offlineChapterListAndLocalCoverWorkWithoutNetwork() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let series = sampleSeries()
        try writeFakeDownload(in: root, series: series, chapter: sampleChapter(2))
        try writeFakeDownload(in: root, series: series, chapter: sampleChapter(1))

        let store = DownloadStore(root: root)
        #expect(store.hasDownloads(for: series.id))
        #expect(store.downloadedCount(for: series.id) == 2)
        #expect(store.isDownloaded(series: series.id, chapter: "num:1"))

        let cover = store.coverURL(for: series.id, fallback: series.coverURL)
        #expect(cover?.isFileURL == true)
        #expect(cover?.lastPathComponent == DownloadStore.coverFile)

        let offline = try #require(store.offlineChapterList(for: series))
        #expect(offline.isOfflineFallback == true)
        #expect(offline.chapters.map(\.number) == [1, 2])
    }

    @Test func deleteAllClearsSavedChaptersAndSeriesFolders() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let s1 = sampleSeries("one-piece", title: "One Piece")
        let s2 = sampleSeries("berserk", title: "Berserk")
        try writeFakeDownload(in: root, series: s1, chapter: sampleChapter(1))
        try writeFakeDownload(in: root, series: s2, chapter: sampleChapter(1))

        let store = DownloadStore(root: root)
        #expect(store.saved.count == 2)

        store.delete(series: s1.id, chapter: "num:1")
        #expect(!store.hasDownloads(for: s1.id))
        #expect(store.coverURL(for: s1.id, fallback: nil) == nil)
        #expect(store.hasDownloads(for: s2.id))

        store.deleteAll()
        #expect(store.saved.isEmpty)
        #expect(store.totalBytes == 0)
    }

    @Test func exportCreatesReadableSeriesAndChapterFolders() throws {
        let root = try makeTempDir()
        let dest = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: dest)
        }
        let s1 = sampleSeries("one-piece", title: "One Piece: Romance Dawn")
        try writeFakeDownload(in: root, series: s1, chapter: sampleChapter(1))

        let store = DownloadStore(root: root)
        let exported = try store.exportSeries(s1.id, to: dest)
        #expect(FileManager.default.fileExists(atPath: exported.appendingPathComponent("cover.jpg").path))
        let pageFile = exported
            .appendingPathComponent("Chapter 1 - Title 1", isDirectory: true)
            .appendingPathComponent("000.png")
        #expect(FileManager.default.fileExists(atPath: pageFile.path))

        let count = try store.exportAll(to: dest)
        #expect(count == 1)
    }
}
