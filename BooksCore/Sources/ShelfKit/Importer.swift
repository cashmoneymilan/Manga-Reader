import Foundation
import PDFKit
import ShelfCore

/// Brings local files (EPUB, PDF, MOBI, MP3/M4B) into the library: copies them into Files/, reads title,
/// author and cover from the file, cleans messy download names, and refuses files whose bytes don't match.
@MainActor
public enum Importer {
    public static let extensions = ["epub", "pdf", "mobi", "azw3", "m4b", "mp3"]

    public struct Report: Sendable {
        public var added: [String] = []; public var skipped: [String] = []
        /// Library ids of the added items (same order as `added`).
        public var ids: [String] = []
        mutating func merge(_ r: Report) { added += r.added; skipped += r.skipped; ids += r.ids }
    }
    static let audioExtensions: Set<String> = ["mp3", "m4b", "m4a"]

    public static func importFiles(_ urls: [URL], into library: LibraryStore) -> Report {
        var report = Report()
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                // A folder (e.g. Apple Books' folder): import every book inside, one level of .epub packages too.
                let files = (FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?
                    .compactMap { $0 as? URL } ?? [])
                // A folder holding several MP3 / M4A files (a LibriVox ZIP, a ripped CD) is one audiobook, not one per track.
                let audioByFolder = Dictionary(grouping: files.filter { audioExtensions.contains($0.pathExtension.lowercased()) }) { $0.deletingLastPathComponent().standardizedFileURL }
                var asAudiobook: Set<URL> = []
                for (folder, tracks) in audioByFolder where tracks.count > 1 {
                    report.merge(importAudioFolder(folder, tracks: tracks, into: library))
                    asAudiobook.formUnion(tracks)
                }
                for f in files where extensions.contains(f.pathExtension.lowercased()) && !asAudiobook.contains(f) {
                    report.merge(importOne(f, into: library))
                }
                continue
            }
            report.merge(importOne(url, into: library))
        }
        return report
    }

    static func importOne(_ url: URL, into library: LibraryStore) -> Report {
        var report = Report()
        let name = url.lastPathComponent
        guard let format = BookFormat(fileExtension: url.pathExtension) else { report.skipped.append(name); return report }
        let fm = FileManager.default
        // Apple Books stores EPUBs as unzipped folders named *.epub.
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)
        if !isDir.boolValue {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            do { try FileCheck.validate(FileCheck.head(of: url), expected: format, size: size) } catch {
                report.skipped.append(name); return report
            }
        }
        let id = "file:" + LibraryStore.safe(url.deletingPathExtension().lastPathComponent).prefix(80) + "-\(stableHash(name) % 100000)"
        if library.contains(id) { report.skipped.append(name); return report }
        let fileName = LibraryStore.safe(id) + "." + format.fileExtension
        let dest = library.filesDirectory.appendingPathComponent(fileName)
        do {
            try? fm.removeItem(at: dest)
            if isDir.boolValue {
                try fm.zipItem(at: url, to: dest, shouldKeepParent: false)   // rezip the package so the reader treats it like any EPUB
            } else {
                try fm.copyItem(at: url, to: dest)
            }
        } catch { report.skipped.append(name); return report }

        let cleaned = BookText.cleanFileTitle(name)
        var book = Book(id: id, title: cleaned.title, authors: cleaned.author.map { [$0] } ?? [], language: nil,
                        mediaType: format.isAudio ? .audiobook : .ebook,
                        editions: [Edition(id: id, source: .imported, format: format, access: .unavailable)])
        if format == .epub, let epub = try? EpubBook.open(dest, key: id) {
            if let t = epub.title, !t.isEmpty { book.title = t }
            if !epub.authors.isEmpty { book.authors = epub.authors }
            book.language = epub.language
            if let cover = epub.coverImage { book.coverURL = saveCover(cover, id: id, library: library) }
        } else if format == .pdf, let doc = PDFDocument(url: dest) {
            let attrs = doc.documentAttributes ?? [:]
            if let t = attrs[PDFDocumentAttribute.titleAttribute] as? String, t.count > 2, !t.lowercased().hasPrefix("microsoft") { book.title = t }
            if let a = attrs[PDFDocumentAttribute.authorAttribute] as? String, !a.isEmpty { book.authors = [a] }
        }
        var item = ShelfItem(book: book, format: format, file: fileName)
        if format.isAudio {
            item.tracks = [AudioTrack(index: 0, title: book.title, url: dest)]
            item.file = fileName
        }
        library.upsert(item)
        report.added.append(book.title)
        report.ids.append(id)
        return report
    }

    /// Several audio files in one folder → one audiobook, tracks in file-name order, copied into Files/<id>/.
    static func importAudioFolder(_ folder: URL, tracks files: [URL], into library: LibraryStore) -> Report {
        var report = Report()
        let fm = FileManager.default
        let name = folder.lastPathComponent
        let id = "file:" + LibraryStore.safe(name).prefix(80) + "-\(files.count)-\(stableHash(name) % 100000)"
        if library.contains(id) { report.skipped.append(name); return report }
        let sorted = files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .filter { url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                let format = BookFormat(fileExtension: url.pathExtension) ?? .mp3
                return (try? FileCheck.validate(FileCheck.head(of: url), expected: format, size: size)) != nil
            }
        guard !sorted.isEmpty else { report.skipped.append(name); return report }
        let dir = library.filesDirectory.appendingPathComponent(LibraryStore.safe(id), isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var tracks: [AudioTrack] = []
        for (i, f) in sorted.enumerated() {
            let dest = dir.appendingPathComponent(String(format: "%03d.%@", i, f.pathExtension.lowercased()))
            try? fm.removeItem(at: dest)
            guard (try? fm.copyItem(at: f, to: dest)) != nil else { continue }
            let size = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            tracks.append(AudioTrack(index: i, title: BookText.cleanFileTitle(f.lastPathComponent).title, url: dest, sizeBytes: size))
        }
        let cleaned = BookText.cleanFileTitle(name)
        let book = Book(id: id, title: cleaned.title, authors: cleaned.author.map { [$0] } ?? [], mediaType: .audiobook,
                        editions: [Edition(id: id, source: .imported, format: .mp3, access: .unavailable)])
        var item = ShelfItem(book: book, format: .mp3, file: LibraryStore.safe(id))
        item.tracks = tracks
        library.upsert(item)
        report.added.append(book.title)
        report.ids.append(id)
        return report
    }

    /// Same file name → same id on every launch (String.hashValue changes per launch), so a re-download isn't added twice.
    static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    static func saveCover(_ src: URL, id: String, library: LibraryStore) -> URL? {
        let dir = library.filesDirectory.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(LibraryStore.safe(id) + "." + (src.pathExtension.isEmpty ? "jpg" : src.pathExtension))
        try? FileManager.default.removeItem(at: dest)
        return (try? FileManager.default.copyItem(at: src, to: dest)) != nil ? dest : nil
    }

    /// Apple Books' iCloud folder on the Mac (readable only if the user picks it in an open panel; the app is sandboxed).
    #if os(macOS)
    public static var appleBooksFolder: URL {
        // The sandbox's home is the container; Apple Books' folder is under the real home.
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir)) } ?? FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Mobile Documents/iCloud~com~apple~iBooks/Documents")
    }
    #endif
}
