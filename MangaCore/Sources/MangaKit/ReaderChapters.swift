import Foundation
import MangaCore

// MARK: Wording

public extension MergedChapterList {
    /// Count exactly the rows shown under All. Split and unnumbered releases can be canonical.
    var entryHeading: String {
        let count = chapters.count
        guard count == mainChapterCount else { return count == 1 ? "1 Entry" : "\(count) Entries" }
        return "\(count) \(count == 1 ? series.kind.chapterWord : series.kind.chaptersWord)"
    }

    var entrySummary: String {
        let numbered = mainChapterCount
        let other = chapters.count - numbered
        if other == 0 || numbered == 0 { return entryHeading.lowercased() }
        let kind = numbered == 1 ? series.kind.chapterWord : series.kind.chaptersWord
        return "\(numbered) \(kind.lowercased()) + \(other) other \(other == 1 ? "entry" : "entries")"
    }
}

public extension MediaKind {
    /// What one entry in the chapter list is called: comics have issues, everything else chapters.
    var chapterWord: String { self == .comic ? "Issue" : "Chapter" }
    var chaptersWord: String { self == .comic ? "Issues" : "Chapters" }

    /// Reader defaults for a kind the reader hasn't been set up for yet: webtoons scroll vertically,
    /// comics read left to right, manga and doujinshi right to left in the platform's page mode.
    func defaultReaderSettings(pageMode: ReadingMode) -> ReaderSettings {
        switch self {
        case .webtoon: ReaderSettings(mode: .vertical, direction: .leftToRight)
        case .comic: ReaderSettings(mode: pageMode == .vertical ? .single : pageMode, direction: .leftToRight)
        case .manga, .doujinshi, .novel: ReaderSettings(mode: pageMode, direction: .rightToLeft)
        }
    }

    /// Kinds that share reader settings (doujinshi read like manga).
    var readerGroup: String {
        switch self {
        case .webtoon: "webtoon"
        case .comic: "comic"
        case .manga, .doujinshi, .novel: "manga"
        }
    }
}

public extension MergedChapter {
    /// "Issue #12" for comics, "Chapter 12" otherwise; the chapter's own title for unnumbered ones.
    func shortLabel(for kind: MediaKind) -> String {
        guard let number else { return title ?? kind.chapterWord }
        return kind == .comic ? "Issue #\(Self.format(number))" : "Chapter \(Self.format(number))"
    }

    /// "Issue #12: Title" / "Chapter 12: Title".
    func displayTitle(for kind: MediaKind) -> String {
        guard kind == .comic else { return displayTitle }
        switch (number, title) {
        case let (n?, t?): return "Issue #\(Self.format(n)): \(t)"
        case let (n?, nil): return "Issue #\(Self.format(n))"
        case let (nil, t?): return t
        case (nil, nil): return "Untitled issue"
        }
    }
}

// MARK: Reader settings per kind

public extension AppModel {
    /// Switches `settings` to the ones for `kind`'s reader group (webtoon / comic / manga), remembering the
    /// current group's settings first. The first time a group is used it starts from `defaultReaderSettings`.
    /// The readers call this when they open, so a webtoon opens in vertical scroll and a comic left to right,
    /// and changing the mode in one only changes it for that kind.
    func useReaderSettings(for kind: MediaKind, pageMode: ReadingMode) {
        let defaults = UserDefaults.standard
        let groupKey = "readerSettingsGroup"
        let current = defaults.string(forKey: groupKey) ?? "manga"
        let target = kind.readerGroup
        guard current != target else { return }
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: "readerSettings.\(current)") }
        defaults.set(target, forKey: groupKey)
        if let data = defaults.data(forKey: "readerSettings.\(target)"),
           let saved = try? JSONDecoder().decode(ReaderSettings.self, from: data) {
            settings = saved
        } else {
            settings = kind.defaultReaderSettings(pageMode: pageMode)
        }
    }
}

// MARK: Chapter list in the reader

public extension ReaderModel {
    var kind: MediaKind { series.kind }

    func isRead(_ c: MergedChapter) -> Bool { app.library.entry(series.id)?.readChapters.contains(c.id) ?? false }
    func isDownloaded(_ c: MergedChapter) -> Bool { app.downloads.localPages(series: series.id, chapter: c.id) != nil }
    func isCurrent(_ c: MergedChapter) -> Bool { c.id == chapter.id }

    /// Jumps to any chapter from the reader's chapter list.
    func jump(to c: MergedChapter) async {
        guard c.id != chapter.id else { return }
        await open(c)
    }

    var previousChapterItem: MergedChapter? { index.flatMap { $0 > 0 ? chapters[$0 - 1] : nil } }
    var nextChapterItem: MergedChapter? { index.flatMap { $0 + 1 < chapters.count ? chapters[$0 + 1] : nil } }
}
