import Foundation
import Testing
@testable import MangaCore

@Suite struct AggregatorTests {
    @Test func normalize() {
        #expect(Aggregator.normalize("The Vinland Saga!") == "vinland saga")
        #expect(Aggregator.normalize("  Hunter × Hunter ") == "hunter x hunter")
        #expect(Aggregator.normalize("Pokémon: Adventures") == "pokemon adventures")
        #expect(Aggregator.normalize("The") == "the")
    }

    @Test func searchGroupsRanksAndToleratesFailures() async {
        let a = FakeSource(id: "a", titles: ["Berserk of Gluttony", "Vinland Saga", "Berserk"], delay: .milliseconds(30))
        let b = FakeSource(id: "b", titles: ["BERSERK", "The Vinland Saga"])
        let slow = FakeSource(id: "slow", titles: ["Berserk"], delay: .seconds(5))
        let broken = FakeSource(id: "broken", failSearch: true)
        let aggregator = Aggregator(sources: [a, b, slow, broken], perSourceTimeout: .milliseconds(300))

        let started = ContinuousClock.now
        let report = await aggregator.searchReport("berserk")
        #expect(ContinuousClock.now - started < .seconds(2))

        #expect(report.matches.first?.id == "berserk")
        #expect(report.matches.first?.title == "Berserk")
        // Priority order even though b answered first.
        #expect(report.matches.first?.sourceIDs == ["a", "b"])
        let vinland = report.matches.first { $0.id == "vinland saga" }
        #expect(vinland?.sourceIDs == ["a", "b"])
        #expect(report.matches.count == 3)

        #expect(report.failures.count == 2)
        #expect(report.failures.first { $0.sourceID == "slow" }?.isTimeout == true)
        #expect(report.failures.first { $0.sourceID == "broken" }?.isTimeout == false)

        let plain = await aggregator.search("berserk")
        #expect(plain.map(\.id) == report.matches.map(\.id))
    }

    @Test func chaptersMergeByNumber() async {
        let a = FakeSource(id: "a", titles: ["X"], chapterNumbers: [1, 2, 3])
        let b = FakeSource(id: "b", titles: ["X"], chapterNumbers: [2, 3, 3.5, 4, nil])
        let broken = FakeSource(id: "broken", titles: ["X"], failDetails: true)
        let slow = FakeSource(id: "slow", titles: ["X"], chapterNumbers: [99], delay: .seconds(5))
        let aggregator = Aggregator(sources: [a, b, broken, slow], perSourceTimeout: .milliseconds(300))
        let match = SeriesMatch(id: "x", title: "X", sources: [a.summary("X"), b.summary("X"), broken.summary("X"), slow.summary("X")])

        let list = await aggregator.chapters(for: match)
        #expect(list.chapters.map(\.number) == [1, 2, 3, 3.5, 4, nil])
        #expect(list.chapters[1].options.map(\.sourceID) == ["a", "b"])
        #expect(list.chapters[0].options.map(\.sourceID) == ["a"])
        #expect(list.chapters[3].displayTitle == "Chapter 3.5")
        #expect(list.chapters[0].displayTitle == "Chapter 1")
        #expect(list.chapters.last?.displayTitle == "Extra")
        #expect(list.latest?.number == 4)
        #expect(list.details.map(\.summary.sourceID) == ["a", "b"])
        #expect(Set(list.failures.map(\.sourceID)) == ["broken", "slow"])
        #expect(Set(list.chapters.map(\.id)).count == list.chapters.count)
    }

    @Test func pagesFallBackInOrder() async throws {
        let throwing = FakeSource(id: "throwing", chapterNumbers: [1], failPages: true)
        let empty = FakeSource(id: "empty", chapterNumbers: [1], pageCount: 0)
        let good = FakeSource(id: "good", chapterNumbers: [1], pageCount: 4)
        let aggregator = Aggregator(sources: [throwing, empty, good])
        let options = [throwing, empty, good].map {
            Chapter(sourceID: $0.id, id: "c1", url: URL(string: "https://example.com/\($0.id.rawValue)/c1")!, number: 1)
        }
        let result = try await aggregator.pages(for: MergedChapter(id: "n:1", number: 1, title: nil, options: options))
        #expect(result.source == "good")
        #expect(result.pages.count == 4)
    }

    @Test func pagesThrowUnavailableWhenAllFail() async {
        let throwing = FakeSource(id: "throwing", failPages: true)
        let empty = FakeSource(id: "empty", pageCount: 0)
        let aggregator = Aggregator(sources: [throwing, empty])
        let options = [throwing, empty].map {
            Chapter(sourceID: $0.id, id: "c1", url: URL(string: "https://example.com/\($0.id.rawValue)/c1")!, number: 1)
        }
        await #expect(throws: SourceError.unavailable) {
            try await aggregator.pages(for: MergedChapter(id: "n:1", number: 1, title: nil, options: options))
        }
    }
}

@Suite struct NovelGroupingTests {
    struct KindSource: MangaSource {
        let id: SourceID
        let kind: MediaKind?
        let titles: [String]
        var name: String { id.rawValue }
        let baseURL = URL(string: "https://example.com")!
        var imageHeaders: [String: String] { [:] }
        func search(_ query: String) async throws -> [MangaSummary] {
            titles.map { MangaSummary(sourceID: id, id: $0, title: $0, coverURL: nil, url: URL(string: "https://example.com/\(id)")!, kind: kind) }
        }
        func details(_ manga: MangaSummary) async throws -> MangaDetails { MangaDetails(summary: manga) }
        func pages(_ chapter: Chapter) async throws -> [Page] { [] }
    }

    @Test func novelsNeverMergeWithManga() async {
        let manga = KindSource(id: "m", kind: nil, titles: ["Classroom of the Elite"])
        let novelA = KindSource(id: "n1", kind: .novel, titles: ["Classroom of the Elite (LN)"])
        let novelB = KindSource(id: "n2", kind: .novel, titles: ["Classroom of the Elite"])
        let report = await Aggregator(sources: [manga, novelA, novelB]).searchReport("classroom of the elite")
        #expect(report.matches.count == 2)
        let m = report.matches.first { $0.kind == .manga }
        let n = report.matches.first { $0.kind == .novel }
        #expect(m?.sourceIDs == ["m"])
        #expect(n?.sourceIDs == ["n1", "n2"])
        #expect(n?.title == "Classroom of the Elite")
        #expect(n?.id != m?.id)
        #expect(Aggregator.seriesKey("Overlord (Light Novel)", kind: .novel) == Aggregator.seriesKey("Overlord", kind: .novel))
        #expect(Aggregator.seriesKey("Berserk", kind: .manga) == "berserk")
    }
}
