import Foundation

/// Internet Archive: the audiobooks collections (LibriVox's own uploads plus audio_bookspoetry) through the
/// advanced-search API, item files through the metadata API. Also resolves public-domain ebook scans for Open Library.
public struct InternetArchive: BookSource, EditionResolving, TrackListing {
    public let id = SourceID.internetArchive
    public let kinds: Set<MediaType> = [.audiobook]
    let http: HTTPClient

    public init(http: HTTPClient) { self.http = http }

    static let fields = ["identifier", "title", "creator", "downloads", "language", "description"]

    public func search(_ query: String) async throws -> [Book] {
        let q = "(\(query)) AND (collection:librivoxaudio OR collection:audio_bookspoetry) AND mediatype:audio"
        return try await advanced(q, rows: 12)
    }

    public func search(author: String) async throws -> [Book] {
        try await advanced("creator:(\(author)) AND (collection:librivoxaudio OR collection:audio_bookspoetry) AND mediatype:audio", rows: 12)
    }

    /// Most-listened LibriVox recordings (Home "Free on LibriVox" shelf).
    public func popularLibriVox(rows: Int = 24) async throws -> [Book] {
        try await advanced("collection:librivoxaudio AND language:(english OR eng)", rows: rows)
    }

    func advanced(_ q: String, rows: Int) async throws -> [Book] {
        var items: [(String, String)] = [("q", q), ("rows", "\(rows)"), ("output", "json"), ("sort[]", "downloads desc")]
        for f in Self.fields { items.append(("fl[]", f)) }
        return Self.parseSearch(try await http.get(URL.make("https://archive.org/advancedsearch.php", items)))
    }

    static func parseSearch(_ data: Data) -> [Book] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let docs = (obj["response"] as? [String: Any])?["docs"] as? [[String: Any]] else { return [] }
        func str(_ v: Any?) -> String? { (v as? String) ?? (v as? [String])?.first }
        return docs.compactMap { d in
            guard let ident = d["identifier"] as? String, let title = str(d["title"]) else { return nil }
            let creator = str(d["creator"]).map(BookText.displayAuthor)
            let lang = str(d["language"])
            let isLV = ident.hasSuffix("_librivox") || ident.contains("librivox")
            return Book(id: "ia:\(ident)", title: title, authors: creator.map { [$0] } ?? [], language: lang,
                        coverURL: URL(string: "https://archive.org/services/img/\(ident)"),
                        summary: str(d["description"]).map(BookText.stripHTML), mediaType: .audiobook,
                        editions: [Edition(id: "ia:\(ident):mp3", source: .internetArchive, format: .mp3, language: lang,
                                           detail: isLV ? "LibriVox recording" : "Internet Archive audiobook",
                                           access: .resolve(ident), pageURL: URL(string: "https://archive.org/details/\(ident)"))])
        }
    }

    // MARK: Metadata

    struct Metadata: Decodable {
        struct File: Decodable {
            let name: String; let format: String?; let size: String?; let length: String?; let title: String?; let track: String?; let source: String?
        }
        let files: [File]?
        let is_dark: Bool?
    }

    func metadata(_ ident: String) async throws -> Metadata {
        let data = try await http.get(URL(string: "https://archive.org/metadata/\(ident)")!)
        guard let m = try? JSONDecoder().decode(Metadata.self, from: data), let files = m.files, !files.isEmpty else { throw SourceError.notFound }
        return m
    }

    static func fileURL(_ ident: String, _ name: String) -> URL {
        let path = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        return URL(string: "https://archive.org/download/\(ident)/\(path)")!
    }

    /// MP3 tracks in order. Prefers the 64 kbps LibriVox derivatives (smaller), falls back to any MP3.
    static func tracks(ident: String, _ m: Metadata) -> [AudioTrack] {
        let files = m.files ?? []
        let mp3 = files.filter { ($0.format ?? "").contains("MP3") && $0.name.lowercased().hasSuffix(".mp3") }
        let preferred = mp3.filter { ($0.format ?? "").contains("64Kbps") }
        let chosen = preferred.isEmpty ? mp3.filter { $0.source == "original" || mp3.count < 400 } : preferred
        let sorted = chosen.sorted { a, b in
            let ta = Int((a.track ?? "").split(separator: "/").first ?? "") ?? Int.max
            let tb = Int((b.track ?? "").split(separator: "/").first ?? "") ?? Int.max
            return ta != tb ? ta < tb : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return sorted.enumerated().map { i, f in
            AudioTrack(index: i, title: f.title?.isEmpty == false ? f.title! : (f.name as NSString).deletingPathExtension,
                       url: fileURL(ident, f.name), duration: BookText.seconds(f.length), sizeBytes: f.size.flatMap { Int64($0) })
        }
    }

    public func tracks(for edition: Edition) async throws -> [AudioTrack] {
        guard case .resolve(let ident) = edition.access else { throw SourceError.notFound }
        let t = Self.tracks(ident: ident, try await metadata(ident))
        if t.isEmpty { throw SourceError.notFound }
        return t
    }

    /// Best ebook file of an item: EPUB, then text PDF, then any PDF.
    public func resolve(_ edition: Edition) async throws -> (url: URL, format: BookFormat, size: Int64?) {
        guard case .resolve(let ident) = edition.access else { throw SourceError.notFound }
        let m = try await metadata(ident)
        guard let (file, format) = Self.bestEbook(m.files ?? []) else {
            throw SourceError.invalidFile("Internet Archive has no downloadable EPUB or PDF for this scan")
        }
        return (Self.fileURL(ident, file.name), format, file.size.flatMap { Int64($0) })
    }

    static func bestEbook(_ files: [Metadata.File]) -> (Metadata.File, BookFormat)? {
        if let f = files.first(where: { $0.name.lowercased().hasSuffix(".epub") && !$0.name.contains("_lcp") }) { return (f, .epub) }
        if let f = files.first(where: { $0.format == "Text PDF" }) { return (f, .pdf) }
        if let f = files.first(where: { $0.name.lowercased().hasSuffix(".pdf") && !$0.name.contains("_lcp") }) { return (f, .pdf) }
        return nil
    }
}
