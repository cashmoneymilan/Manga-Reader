import Foundation
import SwiftSoup

enum Parsing {
    /// First decimal number after "Chapter"/"Ch." in `text`, e.g. "Chapter 21.5" -> 21.5.
    static func chapterNumber(inText text: String) -> Double? {
        guard let match = text.firstMatch(of: /(?i)(?:chapter|ch\.?)\s*(\d+(?:\.\d+)?)/) else { return nil }
        return Double(match.1)
    }

    /// Number from a URL path segment like `/c220/` or `/c1053.4`.
    static func chapterNumber(inPath path: String) -> Double? {
        guard let match = path.firstMatch(of: /\/c(\d+(?:\.\d+)?)(?:\/|$)/) else { return nil }
        return Double(match.1)
    }

    /// Resolves protocol-relative (`//host/x`), root-relative (`/x`) and `http:` links to absolute https URLs.
    static func absoluteURL(_ raw: String, base: URL) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        guard !s.isEmpty, !s.hasPrefix("javascript:"), s != "#" else { return nil }
        if s.hasPrefix("//") { s = "https:" + s }
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        if s.hasPrefix("https://") { return URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? s) }
        guard let url = URL(string: s, relativeTo: base)?.absoluteURL else { return nil }
        if url.scheme == "http", var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.scheme = "https"
            return comps.url
        }
        return url
    }

    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func nonEmpty(_ text: String?) -> String? {
        guard let text else { return nil }
        let c = clean(text)
        return c.isEmpty ? nil : c
    }

    /// Text of an element with `<br>` turned into newlines.
    static func multilineText(_ element: Element) throws -> String {
        let html = try element.html()
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        let text = try SwiftSoup.parseBodyFragment(html).text(trimAndNormaliseWhitespace: false)
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { clean(String($0)) }
            .joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func date(_ text: String, format: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return f.date(from: clean(text))
    }

    static func url(_ base: URL, path: String, query: [URLQueryItem]) -> URL {
        var comps = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        comps.queryItems = query
        return comps.url!
    }

    /// Ascending by number; chapters without a number keep their relative order at the end.
    static func sortedAscending(_ chapters: [Chapter]) -> [Chapter] {
        chapters.enumerated().sorted { a, b in
            switch (a.element.number, b.element.number) {
            case let (x?, y?): x == y ? a.offset < b.offset : x < y
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.offset < b.offset
            }
        }.map(\.element)
    }
}

// MARK: Novels

/// Text chapters: paragraphs out of a chapter's HTML, with italics kept and site boilerplate removed.
public enum NovelText {
    /// Wraps italic runs inside a paragraph (`<em>`, `<i>`). The readers render them in italics;
    /// `plain(_:)` strips them for counting.
    public static let italicOpen: Character = "\u{E000}"
    public static let italicClose: Character = "\u{E001}"

    public static func plain(_ paragraph: String) -> String {
        paragraph.filter { $0 != italicOpen && $0 != italicClose }
    }

    public static func wordCount(_ paragraphs: [String]) -> Int {
        paragraphs.reduce(0) { $0 + plain($1).split(whereSeparator: \.isWhitespace).count }
    }

    /// Minutes at ~230 words a minute (never 0).
    public static func minutes(words: Int) -> Int { max(1, Int((Double(words) / 230).rounded())) }

    /// Paragraphs from the element holding a chapter. Uses `<p>` elements when there are any,
    /// otherwise splits the text on line breaks.
    static func paragraphs(in container: Element) throws -> [String] {
        try container.select("script, style, ins, iframe, noscript, button, form, .ads, .adsbygoogle, [style*=display:none], [style*=display: none]").remove()
        for el in try container.select("em, i") where try !el.text().isEmpty {
            _ = try el.prependText(String(italicOpen))
            _ = try el.appendText(String(italicClose))
        }
        var out: [String]
        let ps = try container.select("p")
        if !ps.isEmpty() {
            out = try ps.array().map { Parsing.clean(try $0.text()) }
        } else {
            out = try Parsing.multilineText(container).components(separatedBy: "\n").map(Parsing.clean)
        }
        return clean(out)
    }

    static func paragraphs(html: String) throws -> [String] {
        let doc = try SwiftSoup.parseBodyFragment(html)
        guard let body = doc.body() else { return [] }
        return try paragraphs(in: body)
    }

    /// Drops empty paragraphs, empty italic markers, translator/editor credits and site notices.
    static func clean(_ paragraphs: [String]) -> [String] {
        paragraphs.compactMap { p in
            var s = p.replacingOccurrences(of: "\(italicOpen)\(italicClose)", with: "")
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            // Italic markers hugging the edges of whitespace: "<em> text </em>".
            s = s.replacingOccurrences(of: "\(italicOpen) ", with: " \(italicOpen)").replacingOccurrences(of: " \(italicClose)", with: "\(italicClose) ")
            s = Parsing.clean(s)
            let text = plain(s).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !isBoilerplate(text) else { return nil }
            return s
        }
    }

    static func isBoilerplate(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.count < 160, t.firstMatch(of: /^(translator|editor|translated by|edited by|tl|ed|proofreader|tl ?note|t\/n)\s*[:：]/) != nil { return true }
        let sites = ["novelfire", "novelbuddy", "readnovelfull", "novelphoenix", "lightnovelpub", "novelbin", "freewebnovel", "webnovel.com"]
        if t.count < 220, sites.contains(where: { t.contains($0) }) { return true }
        if t.count < 220, t.contains("report chapter") || t.contains("broken links") || t.contains("enable javascript") { return true }
        return false
    }

    /// "Chapter 12 - The Fool" → "The Fool" (the list shows "Chapter <n>" itself); nil when nothing is left.
    static func chapterTitle(_ name: String) -> String? {
        var s = Parsing.clean(name)
        if let m = s.firstMatch(of: /^(?i)(?:chapter|ch\.?)\s*\d+(?:\.\d+)?\s*(?:[-–—:.]\s*)?/) {
            s = String(s[m.range.upperBound...])
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:."))
        return s.isEmpty ? nil : s
    }
}

extension NovelText {
    /// Drops a first paragraph that only repeats the chapter heading ("Chapter 12: The Fool",
    /// "1432 Bonus Chapter: That Corner (2)"); the readers draw their own heading.
    public static func dropHeading(_ paragraphs: [String], number: Double?, title: String?) -> [String] {
        guard let first = paragraphs.first.map(plain) else { return paragraphs }
        let f = Aggregator.normalize(first)
        guard !f.isEmpty, first.count <= 140, paragraphs.count > 1 else { return paragraphs }
        var heading = false
        if f.hasPrefix("chapter") || f.hasPrefix("ch ") { heading = true }
        if let title, !title.isEmpty {
            let t = Aggregator.normalize(title)
            if !t.isEmpty, f == t || f.hasSuffix(t) || (t.count > 6 && f.contains(t)) { heading = true }
        }
        if let n = number, f == MergedChapter.format(n) { heading = true }
        return heading ? Array(paragraphs.dropFirst()) : paragraphs
    }
}
