import Foundation

/// Standard Ebooks. The new-releases Atom feed is public (the full OPDS catalogue needs a Patrons Circle login), so
/// search reads the site's own search page results through the same feed shape where possible.
public struct StandardEbooks: BookSource {
    public let id = SourceID.standardEbooks
    public let kinds: Set<MediaType> = [.ebook]
    let http: HTTPClient

    public init(http: HTTPClient) { self.http = http }

    public func newReleases() async throws -> [Book] {
        try Self.parseAtom(try await http.get(URL(string: "https://standardebooks.org/feeds/atom/new-releases")!))
    }

    /// The Atom "all" feed accepts a query (`/feeds/atom/all?query=`), public and small.
    public func search(_ query: String) async throws -> [Book] {
        let url = URL.make("https://standardebooks.org/feeds/atom/all", [("query", query)])
        return try Self.parseAtom(try await http.get(url))
    }

    static func parseAtom(_ data: Data) throws -> [Book] {
        let root = try XNode.parse(data)
        return root.all("entry").compactMap { e in
            guard let id = e.child("id")?.trimmed, let title = e.child("title")?.trimmed else { return nil }
            let authors = e.all("author").compactMap { $0.child("name")?.trimmed }
            let links = e.all("link")
            let epub = links.first { ($0["href"] ?? "").contains(".epub") && !($0["href"] ?? "").contains("kepub") && !($0["href"] ?? "").contains("_advanced") }
                ?? links.first { ($0["href"] ?? "").hasSuffix(".epub") || ($0["href"] ?? "").contains(".epub?") }
            // Without ?source=… the link answers with a thank-you web page instead of the file.
            guard let href = epub?["href"], let url = URL(string: href.contains("?") ? href : href + "?source=feed") else { return nil }
            let thumb = e.child("thumbnail")?["url"]
            let cover = thumb.flatMap { URL(string: $0.replacingOccurrences(of: "cover-thumbnail.jpg", with: "cover.jpg")) }
            let subjects = e.all("category").filter { ($0["scheme"] ?? "").contains("standardebooks") }.compactMap { $0["term"] }
            let year = (e.child("published")?.trimmed).flatMap { Int($0.prefix(4)) }
            return Book(id: "se:" + id.replacingOccurrences(of: "https://standardebooks.org/ebooks/", with: ""),
                        title: title, authors: authors, year: year, language: "en", coverURL: cover,
                        summary: e.child("summary")?.trimmed, subjects: subjects,
                        editions: [Edition(id: "se:\(id):epub", source: .standardEbooks, format: .epub, language: "en",
                                           detail: "Carefully produced public-domain edition", access: .download(url), pageURL: URL(string: id))])
        }
    }
}
