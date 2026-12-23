import Foundation

/// Checks a downloaded file is what it claims to be. Shadow mirrors and lending sites often hand back a web
/// page (login, "slow down", captcha) with a .pdf name; those get thrown away instead of filling the library.
public enum FileCheck {
    public enum Kind: Equatable, Sendable { case epub, pdf, mobi, mp3, m4b, zip, html, text, unknown }

    public static func sniff(_ head: Data) -> Kind {
        let b = [UInt8](head.prefix(128))
        func at(_ offset: Int, _ s: String) -> Bool {
            let bytes = Array(s.utf8)
            return b.count >= offset + bytes.count && Array(b[offset..<offset + bytes.count]) == bytes
        }
        if at(0, "%PDF") { return .pdf }
        if b.count >= 4, b[0] == 0x50, b[1] == 0x4B, b[2] == 0x03, b[3] == 0x04 {
            // EPUB: first entry is the uncompressed "mimetype" file holding application/epub+zip.
            return at(30, "mimetype") && at(38, "application/epub+zip") ? .epub : .zip
        }
        if at(60, "BOOKMOBI") { return .mobi }
        if at(4, "ftyp") { return .m4b }
        if at(0, "ID3") || (b.count >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) { return .mp3 }
        let text = String(decoding: head.prefix(512), as: UTF8.self).lowercased()
        if text.contains("<!doctype html") || text.contains("<html") || text.contains("<head") { return .html }
        if !b.isEmpty, b.allSatisfy({ $0 == 9 || $0 == 10 || $0 == 13 || (32...126).contains($0) || $0 >= 0x80 }) { return .text }
        return .unknown
    }

    /// Throws `SourceError.invalidFile` with a plain reason when the bytes don't match the expected format.
    public static func validate(_ head: Data, expected: BookFormat, size: Int64) throws {
        let kind = sniff(head)
        let sizeText = BookText.formatSize(size) ?? "\(size) bytes"
        let ok: Bool
        switch expected {
        case .epub: ok = kind == .epub || kind == .zip   // some valid EPUBs compress the mimetype entry
        case .pdf: ok = kind == .pdf
        case .mobi, .azw3: ok = kind == .mobi
        case .mp3: ok = kind == .mp3
        case .m4b: ok = kind == .m4b
        case .txt: ok = kind == .text
        }
        if ok { return }
        if kind == .html { throw SourceError.invalidFile("Got a \(sizeText) web page instead of \(article(expected)) \(expected.label), so it was thrown away") }
        throw SourceError.invalidFile("The file isn't a real \(expected.label) (\(sizeText)), so it was thrown away")
    }

    static func article(_ f: BookFormat) -> String { [.epub, .mp3, .m4b].contains(f) ? "an" : "a" }

    /// Reads the first bytes of a file on disk.
    public static func head(of url: URL, count: Int = 128) -> Data {
        guard let h = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? h.close() }
        return (try? h.read(upToCount: count)) ?? Data()
    }
}
