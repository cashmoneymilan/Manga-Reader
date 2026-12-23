import Foundation

/// Every place Shelf finds books. Shadow libraries (Anna's Archive, Library Genesis, Z-Library) are deliberately not here (see BRIEF.md).
public enum SourceID: String, Codable, CaseIterable, Sendable, Hashable {
    case gutenberg, standardEbooks, openLibrary, librivox, internetArchive, imported

    public var name: String {
        switch self {
        case .gutenberg: "Project Gutenberg"
        case .standardEbooks: "Standard Ebooks"
        case .openLibrary: "Open Library"
        case .librivox: "LibriVox"
        case .internetArchive: "Internet Archive"
        case .imported: "Your files"
        }
    }
}

public enum BookFormat: String, Codable, CaseIterable, Sendable, Hashable {
    case epub, pdf, mobi, azw3, txt, m4b, mp3

    public var isAudio: Bool { self == .m4b || self == .mp3 }
    public var label: String { rawValue.uppercased() }
    public var fileExtension: String { rawValue }

    public init?(fileExtension ext: String) {
        switch ext.lowercased() {
        case "epub": self = .epub
        case "pdf": self = .pdf
        case "mobi": self = .mobi
        case "azw3", "azw": self = .azw3
        case "txt": self = .txt
        case "m4b", "m4a": self = .m4b
        case "mp3": self = .mp3
        default: return nil
        }
    }
}

public enum MediaType: String, Codable, Sendable, Hashable { case ebook, audiobook }

/// How an edition can be had.
public enum EditionAccess: Codable, Sendable, Hashable {
    /// A direct file link.
    case download(URL)
    /// The file link has to be looked up first (Internet Archive item files, LibriVox tracks).
    case resolve(String)
    /// Lending library: read in the browser, needs an archive.org login.
    case borrow(URL)
    /// Only the catalogue entry exists (no free copy anywhere we look).
    case unavailable
}

/// One downloadable (or borrowable) copy of a book.
public struct Edition: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var source: SourceID
    public var format: BookFormat?
    public var sizeBytes: Int64?
    public var language: String?
    /// Short extra, e.g. "256 pages", "15 chapters · 6 h 59 m", "read by Aegist".
    public var detail: String?
    public var access: EditionAccess
    public var pageURL: URL?

    public init(id: String, source: SourceID, format: BookFormat?, sizeBytes: Int64? = nil, language: String? = nil,
                detail: String? = nil, access: EditionAccess, pageURL: URL? = nil) {
        self.id = id; self.source = source; self.format = format; self.sizeBytes = sizeBytes
        self.language = language; self.detail = detail; self.access = access; self.pageURL = pageURL
    }

    public var isDownloadable: Bool {
        switch access { case .download, .resolve: true; default: false }
    }
}

public struct Book: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var authors: [String]
    public var narrator: String?
    public var year: Int?
    public var language: String?
    public var coverURL: URL?
    public var summary: String?
    public var subjects: [String]
    public var mediaType: MediaType
    /// Total running time for audiobooks.
    public var duration: TimeInterval?
    public var editions: [Edition]
    /// Catalogue extras (Open Library), when known.
    public var pages: Int?
    public var rating: Double?
    public var ratingCount: Int?

    public init(id: String, title: String, subtitle: String? = nil, authors: [String], narrator: String? = nil, year: Int? = nil,
                language: String? = nil, coverURL: URL? = nil, summary: String? = nil, subjects: [String] = [],
                mediaType: MediaType = .ebook, duration: TimeInterval? = nil, editions: [Edition] = []) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.authors = authors; self.narrator = narrator
        self.year = year; self.language = language; self.coverURL = coverURL; self.summary = summary
        self.subjects = subjects; self.mediaType = mediaType; self.duration = duration; self.editions = editions
    }

    public var authorLine: String { authors.isEmpty ? "Unknown author" : authors.prefix(2).joined(separator: ", ") }

    /// "Summary of ..." books are tagged "Summary, not the book" in search.
    public var isSummary: Bool {
        let t = title.lowercased()
        return t.hasPrefix("summary of") || t.hasPrefix("summary:") || t.contains("| summary") || t.hasPrefix("workbook for")
    }

    /// Key that matches the same work across sources: normalized title + first author's last name.
    public var matchKey: String {
        let author = authors.first.map(BookText.lastName) ?? ""
        return BookText.normalizedTitle(title) + "|" + BookText.fold(author)
    }

    public var isEnglish: Bool { language.map(BookText.isEnglish) ?? true }

    /// Open Library work key ("OL17930368W") for catalogue books.
    public var openLibraryWork: String? { id.hasPrefix("ol:") ? String(id.dropFirst(3)) : nil }
    public var hasFreeCopy: Bool { editions.contains(where: \.isDownloadable) }
}

/// A track of an audiobook (LibriVox section or Internet Archive file).
public struct AudioTrack: Codable, Sendable, Hashable, Identifiable {
    public var index: Int
    public var title: String
    public var url: URL
    public var duration: TimeInterval?
    public var sizeBytes: Int64?
    public var id: Int { index }

    public init(index: Int, title: String, url: URL, duration: TimeInterval? = nil, sizeBytes: Int64? = nil) {
        self.index = index; self.title = title; self.url = url; self.duration = duration; self.sizeBytes = sizeBytes
    }
}

public enum SourceError: Error, Sendable, Equatable, CustomStringConvertible {
    case http(Int)
    case parse(String)
    case notFound
    case invalidFile(String)

    public var description: String {
        switch self {
        case .http(let code): "The site answered with error \(code)"
        case .parse(let what): "Couldn't read the site's answer (\(what))"
        case .notFound: "Not found"
        case .invalidFile(let why): why
        }
    }
}

/// Text helpers shared by the sources.
public enum BookText {
    public static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Title without subtitle, leading article or punctuation.
    public static func normalizedTitle(_ title: String) -> String {
        var t = title.lowercased()
        for sep in [":", " - ", " — ", "(", ";"] { if let r = t.range(of: sep) { t = String(t[..<r.lowerBound]) } }
        for article in ["the ", "a ", "an "] where t.hasPrefix(article) { t.removeFirst(article.count) }
        return fold(t)
    }

    public static func lastName(_ author: String) -> String {
        if author.contains(",") { return String(author.split(separator: ",")[0]).trimmingCharacters(in: .whitespaces) }
        return author.split(separator: " ").last.map(String.init) ?? author
    }

    /// "Austen, Jane" → "Jane Austen"; leaves "Marcus Aurelius" alone. Drops dates like ", 1775-1817".
    public static func displayAuthor(_ raw: String) -> String {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.rangeOfCharacter(from: .decimalDigits) == nil }
        if parts.count >= 2, !parts[1].lowercased().hasPrefix("emperor") { return parts[1] + " " + parts[0] }
        return parts.first ?? raw
    }

    public static func isEnglish(_ code: String) -> Bool {
        let c = code.lowercased()
        return c == "en" || c == "eng" || c == "english" || c.hasPrefix("en-") || c.hasPrefix("en_")
    }

    public static func languageName(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        if isEnglish(code) { return "English" }
        let map = ["spa": "es", "fre": "fr", "fra": "fr", "ger": "de", "deu": "de", "ita": "it", "por": "pt", "rus": "ru",
                   "jpn": "ja", "chi": "zh", "zho": "zh", "dut": "nl", "nld": "nl", "lat": "la", "grc": "el", "gre": "el"]
        let two = map[code.lowercased()] ?? code
        return Locale(identifier: "en").localizedString(forLanguageCode: two) ?? code
    }

    public static func stripHTML(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&nbsp;": " ", "&#8217;": "’", "&#8220;": "“", "&#8221;": "”"] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "6:59:20" / "12:04" / "25160" → seconds.
    public static func seconds(_ s: String?) -> TimeInterval? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if !s.contains(":") { return TimeInterval(s) }
        var total: TimeInterval = 0
        for part in s.split(separator: ":") { total = total * 60 + (TimeInterval(part) ?? 0) }
        return total
    }

    /// Cleans file names like "Israel's Edge - Author (z-library.sk, 1lib.sk, z-lib.sk).epub".
    public static func cleanFileTitle(_ fileName: String) -> (title: String, author: String?) {
        var name = (fileName as NSString).deletingPathExtension
        name = name.replacingOccurrences(of: "\\s*[\\(\\[][^\\)\\]]*(z-?lib|1lib|libgen|anna|\\.sk|\\.org|\\.com)[^\\)\\]]*[\\)\\]]", with: "",
                                         options: [.regularExpression, .caseInsensitive])
        name = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 2 {
            return (parts[0].trimmingCharacters(in: .whitespaces), parts[1...].joined(separator: " - ").trimmingCharacters(in: .whitespaces))
        }
        return (name, nil)
    }

    public static func formatSize(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        if bytes < 1_000_000 { return "\(max(1, bytes / 1000)) KB" }
        return String(format: bytes < 100_000_000 ? "%.1f MB" : "%.0f MB", Double(bytes) / 1_000_000)
    }

    /// "6 h 12 m" / "21 m" / "45 s".
    public static func formatDuration(_ t: TimeInterval?) -> String? {
        guard let t, t > 0 else { return nil }
        let h = Int(t) / 3600, m = (Int(t) % 3600) / 60
        if h > 0 { return "\(h) h \(m) m" }
        if m > 0 { return "\(m) m" }
        return "\(Int(t)) s"
    }

    /// "12:04" or "1:02:03".
    public static func clock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
