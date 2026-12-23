import Foundation

/// Project Gutenberg: the site's OPDS search, gutendex.com (JSON, often 503) as backup.
public struct Gutenberg: BookSource {
    public let id = SourceID.gutenberg
    public let kinds: Set<MediaType> = [.ebook]
    let http: HTTPClient

    public init(http: HTTPClient) { self.http = http }

    public func search(_ query: String) async throws -> [Book] {
        // The site's own OPDS search is fast and reliable; gutendex.com is the backup.
        do {
            let url = URL.make("https://www.gutenberg.org/ebooks/search.opds/", [("query", query)])
            return try Self.parseOPDS(try await http.get(url))
        } catch {
            let url = URL.make("https://gutendex.com/books/", [("search", query), ("languages", "en")])
            return Self.parseGutendex(try await http.get(url))
        }
    }

    /// Most-downloaded books (Home "Popular on Project Gutenberg").
    public func popular() async throws -> [Book] {
        try Self.parseOPDS(try await http.get(URL(string: "https://www.gutenberg.org/ebooks/search.opds/?sort_order=downloads")!))
    }

    public static func book(id: Int, title: String, authors: [String], language: String?, subjects: [String] = [], downloads: Int? = nil) -> Book {
        let epub = URL(string: "https://www.gutenberg.org/ebooks/\(id).epub3.images")!
        return Book(id: "gutenberg:\(id)", title: title, authors: authors, language: language,
                    coverURL: URL(string: "https://www.gutenberg.org/cache/epub/\(id)/pg\(id).cover.medium.jpg"),
                    subjects: subjects,
                    editions: [Edition(id: "gutenberg:\(id):epub", source: .gutenberg, format: .epub, language: language,
                                       detail: downloads.map { "\($0.formatted()) downloads" } ?? "Public domain",
                                       access: .download(epub), pageURL: URL(string: "https://www.gutenberg.org/ebooks/\(id)"))])
    }

    struct GutendexPage: Decodable {
        struct Item: Decodable {
            struct Person: Decodable { let name: String }
            let id: Int; let title: String; let authors: [Person]; let languages: [String]
            let subjects: [String]?; let download_count: Int?; let formats: [String: String]
        }
        let results: [Item]
    }

    static func parseGutendex(_ data: Data) -> [Book] {
        guard let page = try? JSONDecoder().decode(GutendexPage.self, from: data) else { return [] }
        return page.results.filter { $0.formats.keys.contains { $0.contains("epub") } }.map {
            book(id: $0.id, title: cleanTitle($0.title), authors: $0.authors.map { BookText.displayAuthor($0.name) },
                 language: $0.languages.first, subjects: $0.subjects ?? [], downloads: $0.download_count)
        }
    }

    /// OPDS search: book entries have ids like https://www.gutenberg.org/ebooks/2680.opds; `content` holds the author.
    static func parseOPDS(_ data: Data) throws -> [Book] {
        let root = try XNode.parse(data)
        return root.all("entry").compactMap { e in
            guard let idText = e.child("id")?.trimmed,
                  let m = idText.firstMatch(of: /\/ebooks\/(\d+)\.opds$/), let num = Int(m.1) else { return nil }
            let title = e.child("title")?.trimmed ?? ""
            let author = e.child("content")?.trimmed ?? ""
            return book(id: num, title: cleanTitle(title), authors: author.isEmpty ? [] : [author], language: "en")
        }
    }

    static func cleanTitle(_ t: String) -> String {
        t.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespaces) ?? t
    }
}
