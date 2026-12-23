import Foundation
import Testing
@testable import MangaCore
@testable import MangaKit

@MainActor @Suite struct PublicLibraryTests {
    @Test func freshLibraryStartsEmptyAndKeepsOnlyLocalFollows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let reader = AppModel(defaultMode: .double, directory: directory)
        #expect(reader.library.entries.isEmpty)
        #expect(!reader.aggregator.sources.isEmpty)
        let title = SeriesMatch(id: "test-series", title: "Test Series", sources: [])
        reader.library.follow(title)
        // The library writes atomically on its writer actor. Yield the main actor so the
        // queued save can start, then reopen from disk once the file has appeared.
        let file = directory.appendingPathComponent("library.json")
        let deadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: file.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: file.path))
        let reopened = AppModel(defaultMode: .double, directory: directory)
        #expect(reopened.library.isFollowed(title.id))
        #expect(reopened.library.entries.count == 1)
        let other = AppModel(defaultMode: .single, directory: directory.appendingPathComponent("other"))
        #expect(other.library.entries.isEmpty)
    }
}
