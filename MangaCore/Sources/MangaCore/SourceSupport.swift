import Foundation

/// Sources that can list titles without a query (Home rows).
public protocol BrowsableSource: MangaSource {
    /// Most popular titles right now.
    func popular() async throws -> [MangaSummary]
    /// Newest uploads.
    func newest() async throws -> [MangaSummary]
}
