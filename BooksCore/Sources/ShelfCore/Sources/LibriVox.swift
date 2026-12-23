import Foundation

/// LibriVox: volunteer-read public-domain audiobooks. The API gives sections (tracks) with archive.org MP3 links.
public struct LibriVox: BookSource, TrackListing {
    public let id = SourceID.librivox
    public let kinds: Set<MediaType> = [.audiobook]
    let http: HTTPClient

    public init(http: HTTPClient) { self.http = http }

    public func search(_ query: String) async throws -> [Book] {
        // The API's title filter matches from the start with "^"; plain words do a contains-match.
        let url = URL.make("https://librivox.org/api/feed/audiobooks/", [("title", "^" + query), ("format", "json"), ("extended", "1"), ("limit", "12")])
        var books = (try? Self.parse(try await http.get(url))) ?? []
        if books.isEmpty {
            let url2 = URL.make("https://librivox.org/api/feed/audiobooks/", [("title", query), ("format", "json"), ("extended", "1"), ("limit", "12")])
            books = (try? Self.parse(try await http.get(url2))) ?? []
        }
        if books.isEmpty, let last = query.split(separator: " ").last {
            let url3 = URL.make("https://librivox.org/api/feed/audiobooks/", [("author", String(last)), ("format", "json"), ("extended", "1"), ("limit", "12")])
            books = ((try? Self.parse(try await http.get(url3))) ?? []).filter {
                BookText.fold($0.title + " " + $0.authors.joined()).contains(BookText.fold(query)) || query.split(separator: " ").count == 1
            }
        }
        return books
    }

    public func search(author: String) async throws -> [Book] {
        guard let last = author.split(separator: " ").last else { return [] }
        let url = URL.make("https://librivox.org/api/feed/audiobooks/", [("author", String(last)), ("format", "json"), ("extended", "1"), ("limit", "20")])
        let first = BookText.fold(String(author.split(separator: " ").first ?? ""))
        return ((try? Self.parse(try await http.get(url))) ?? []).filter { b in
            author.split(separator: " ").count == 1 || b.authors.contains { BookText.fold($0).contains(first) }
        }
    }

    public func tracks(for edition: Edition) async throws -> [AudioTrack] {
        guard case .resolve(let lvID) = edition.access, lvID.hasPrefix("librivox:") else { throw SourceError.notFound }
        let url = URL.make("https://librivox.org/api/feed/audiobooks/", [("id", String(lvID.dropFirst(9))), ("format", "json"), ("extended", "1")])
        let data = try await http.get(url)
        let page = try JSONDecoder().decode(Page.self, from: data)
        guard let item = page.books.first else { throw SourceError.notFound }
        return Self.tracks(item)
    }

    struct Page: Decodable { let books: [Item] }
    struct Item: Decodable {
        struct Author: Decodable { let first_name: String?; let last_name: String? }
        struct Section: Decodable {
            struct Reader: Decodable { let display_name: String? }
            let section_number: String?; let title: String?; let listen_url: String?; let playtime: String?; let readers: [Reader]?
        }
        let id: String; let title: String; let description: String?; let language: String?; let totaltimesecs: Int?
        let totaltime: String?; let num_sections: String?; let url_iarchive: String?; let url_librivox: String?
        let authors: [Author]?; let sections: [Section]?

        enum CodingKeys: String, CodingKey {
            case id, title, description, language, totaltimesecs, totaltime, num_sections, url_iarchive, url_librivox, authors, sections
        }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id); title = try c.decode(String.self, forKey: .title)
            description = try? c.decode(String.self, forKey: .description); language = try? c.decode(String.self, forKey: .language)
            totaltimesecs = (try? c.decode(Int.self, forKey: .totaltimesecs)) ?? (try? c.decode(String.self, forKey: .totaltimesecs)).flatMap { Int($0) }
            totaltime = try? c.decode(String.self, forKey: .totaltime); num_sections = try? c.decode(String.self, forKey: .num_sections)
            url_iarchive = try? c.decode(String.self, forKey: .url_iarchive); url_librivox = try? c.decode(String.self, forKey: .url_librivox)
            authors = try? c.decode([Author].self, forKey: .authors); sections = try? c.decode([Section].self, forKey: .sections)
        }
    }

    static func iaIdentifier(_ url: String?) -> String? {
        guard let url, let r = url.range(of: "/details/") else { return nil }
        return String(url[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func tracks(_ item: Item) -> [AudioTrack] {
        (item.sections ?? []).enumerated().compactMap { i, s in
            guard let raw = s.listen_url, let url = URL(string: raw.replacingOccurrences(of: "http://", with: "https://")) else { return nil }
            return AudioTrack(index: i, title: s.title?.isEmpty == false ? s.title! : "Section \(i + 1)", url: url, duration: BookText.seconds(s.playtime))
        }
    }

    static func parse(_ data: Data) throws -> [Book] {
        let page = try JSONDecoder().decode(Page.self, from: data)
        return page.books.map { b in
            let authors = (b.authors ?? []).map { [$0.first_name, $0.last_name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }
            let ia = iaIdentifier(b.url_iarchive)
            let readers = Set((b.sections ?? []).flatMap { $0.readers ?? [] }.compactMap(\.display_name))
            let narrator = readers.count == 1 ? readers.first : (readers.isEmpty ? nil : "LibriVox volunteers")
            let duration = b.totaltimesecs.map(TimeInterval.init) ?? BookText.seconds(b.totaltime)
            let sections = Int(b.num_sections ?? "") ?? b.sections?.count ?? 0
            let detail = ["\(sections) chapters", BookText.formatDuration(duration), narrator.map { "read by \($0)" }].compactMap { $0 }.joined(separator: " · ")
            return Book(id: "librivox:\(b.id)", title: b.title.trimmingCharacters(in: .whitespaces), authors: authors, narrator: narrator,
                        language: b.language, coverURL: ia.flatMap { URL(string: "https://archive.org/services/img/\($0)") },
                        summary: b.description.map(BookText.stripHTML), mediaType: .audiobook, duration: duration,
                        editions: [Edition(id: "librivox:\(b.id):mp3:\(ia ?? "")", source: .librivox, format: .mp3, language: b.language,
                                           detail: detail, access: .resolve("librivox:\(b.id)"), pageURL: b.url_librivox.flatMap(URL.init(string:)))])
        }
    }
}
