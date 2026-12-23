import Foundation
import SwiftUI
import WebKit
import Observation
import ShelfCore

/// Drives the EPUB web view: loads spine files, paginates with CSS columns (reader.js), turns pages across
/// chapters, applies themes/fonts/margins, saves progress, bookmarks and highlights.
@MainActor @Observable
public final class EpubReaderModel: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    public let book: EpubBook
    public let itemID: String
    public private(set) var chapter = 0
    public private(set) var page = 0
    public private(set) var pages = 1
    public private(set) var progression: Double = 0
    public private(set) var ready = false
    public var selection: String = ""
    public var selectionRect: CGRect?
    public var tappedHighlight: String?
    public var settings: ReaderSettings { didSet { if settings != oldValue { settings.save(); spreadShown = autoSpread && settings.layout == .single; applySettings() } } }
    /// Set by the view: called for taps in the middle (show/hide controls).
    @ObservationIgnored public var onCenterTap: (() -> Void)?
    @ObservationIgnored public var onExternalLink: ((URL) -> Void)?

    @ObservationIgnored public private(set) var webView: WKWebView!
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private var pendingProgression: Double = 0
    @ObservationIgnored private var pendingFragment: String?

    public init(book: EpubBook, itemID: String, library: LibraryStore, defaultLayout: ReaderLayout) {
        self.book = book
        self.itemID = itemID
        self.library = library
        self.settings = ReaderSettings.load(defaultLayout: defaultLayout)
        super.init()
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakHandler(self), name: "shelf")
        config.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        #if os(iOS)
        config.dataDetectorTypes = []
        #endif
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        #if os(iOS)
        wv.scrollView.isScrollEnabled = settings.layout == .scroll
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.showsHorizontalScrollIndicator = false
        wv.isOpaque = false
        #else
        wv.setValue(false, forKey: "drawsBackground")
        #endif
        wv.allowsLinkPreview = false
        #if DEBUG
        wv.isInspectable = true
        #endif
        webView = wv
        if let pos = library.item(itemID)?.position {
            chapter = min(max(pos.chapter, 0), book.spine.count - 1)
            pendingProgression = pos.progression
        }
    }

    static let script: String = {
        if let url = Bundle.module.url(forResource: "reader", withExtension: "js"), let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        return ""
    }()

    // MARK: Position

    public var total: Double { book.total(chapter: chapter, progression: progression) }
    public var chapterTitle: String? { book.chapterTitle(chapter) }
    /// "12 pages left in chapter" style line.
    public var pagesLeftInChapter: Int { max(0, pages - page - 1) }

    @ObservationIgnored public var openedAt: Date? = Date()
    public func start() { load(chapter, progression: pendingProgression) }

    public func load(_ index: Int, progression: Double = 0, fragment: String? = nil) {
        guard book.spine.indices.contains(index) else { return }
        chapter = index
        pendingProgression = progression
        pendingFragment = fragment
        ready = false
        selection = ""
        webView.loadFileURL(book.spine[index], allowingReadAccessTo: book.root)
    }

    public func next() {
        Task {
            let r = try? await webView.evaluateJavaScript("shelf.next()") as? String
            if r == "end", chapter + 1 < book.spine.count { load(chapter + 1, progression: 0) }
            else if r == "end" { library.setFinished(itemID, true) }
        }
    }

    public func previous() {
        Task {
            let r = try? await webView.evaluateJavaScript("shelf.prev()") as? String
            if r == "start", chapter > 0 { load(chapter - 1, progression: 1) }
        }
    }

    public func go(_ entry: EpubBook.TOCEntry) {
        if entry.spineIndex == chapter, let frag = entry.fragment {
            webView.evaluateJavaScript("shelf.goFragment(\(Self.js(frag)))")
        } else { load(entry.spineIndex, progression: 0, fragment: entry.fragment) }
    }

    public func go(_ b: Bookmark) {
        if b.chapter == chapter { webView.evaluateJavaScript("shelf.goProgression(\(b.progression))") } else { load(b.chapter, progression: b.progression) }
    }

    public func go(_ h: Highlight) {
        if h.chapter == chapter { webView.evaluateJavaScript("shelf.goHighlight(\(Self.js(h.id.uuidString)))") }
        else { load(h.chapter, progression: 0); pendingHighlight = h.id.uuidString }
    }
    @ObservationIgnored private var pendingHighlight: String?
    @ObservationIgnored private var pendingFind: (String, Int)?

    /// In-book search state (Search Book).
    public var searchQuery = ""
    public private(set) var searchHits: [EpubBook.SearchHit] = []
    public private(set) var searching = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    public func runSearch() {
        searchTask?.cancel()
        let q = searchQuery
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else { searchHits = []; return }
        searching = true
        searchTask = Task {
            let hits = await book.search(q)
            guard !Task.isCancelled else { return }
            searchHits = hits; searching = false
        }
    }

    public func go(_ hit: EpubBook.SearchHit) {
        let q = searchQuery.trimmingCharacters(in: .whitespaces)
        if hit.chapter == chapter && ready { webView.evaluateJavaScript("shelf.goText(\(Self.js(q)), \(hit.occurrence))") }
        else { pendingFind = (q, hit.occurrence); load(hit.chapter, progression: 0) }
    }

    /// Starts the WebKit content process before the first book opens (it took a few seconds the first time).
    @ObservationIgnored nonisolated(unsafe) private static var warm: WKWebView?
    public static func prewarm() {
        guard warm == nil else { return }
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        wv.loadHTMLString("<html><body style='font-family:\"Iowan Old Style\",Charter,Georgia'>.</body></html>", baseURL: nil)
        warm = wv
    }

    /// Jump to a whole-book fraction (slider).
    public func go(total t: Double) {
        var acc = 0.0
        for (i, w) in book.spineWeights.enumerated() {
            if t <= acc + w || i == book.spineWeights.count - 1 {
                let p = w > 0 ? (t - acc) / w : 0
                if i == chapter { webView.evaluateJavaScript("shelf.goProgression(\(max(0, min(1, p))))") } else { load(i, progression: max(0, min(1, p))) }
                return
            }
            acc += w
        }
    }

    private func save() {
        let pos = ReadingPosition(chapter: chapter, progression: progression, total: total, label: chapterTitle)
        library.setPosition(itemID, pos)
    }

    // MARK: Bookmarks & highlights

    public var item: ShelfItem? { library.item(itemID) }

    public var isBookmarked: Bool {
        guard let item else { return false }
        let step = 1.0 / Double(max(pages, 1))
        return item.bookmarks.contains { $0.chapter == chapter && abs($0.progression - progression) < step * 0.75 }
    }

    public func toggleBookmark() {
        if isBookmarked {
            let step = 1.0 / Double(max(pages, 1))
            library.update(itemID) { $0.bookmarks.removeAll { $0.chapter == chapter && abs($0.progression - progression) < step * 0.75 } }
        } else {
            let label = "\(chapterTitle ?? "Chapter \(chapter + 1)") · page \(page + 1)"
            library.update(itemID) { $0.bookmarks.append(Bookmark(chapter: chapter, progression: progression, label: label)) }
        }
    }

    public func highlight(_ color: String) {
        let id = UUID()
        Task {
            guard let text = try? await webView.evaluateJavaScript("shelf.highlightSelection(\(Self.js(color)), \(Self.js(id.uuidString)))") as? String,
                  !text.isEmpty else { return }
            var h = Highlight(chapter: chapter, text: text, color: color, chapterTitle: chapterTitle)
            h.id = id
            library.update(itemID) { $0.highlights.append(h) }
            selection = ""
        }
    }

    public func removeHighlight(_ id: UUID) {
        webView.evaluateJavaScript("shelf.remove(\(Self.js(id.uuidString)))")
        library.update(itemID) { $0.highlights.removeAll { $0.id == id } }
    }

    public func setNote(_ id: UUID, _ note: String) {
        library.update(itemID) { item in
            if let i = item.highlights.firstIndex(where: { $0.id == id }) { item.highlights[i].note = note.isEmpty ? nil : note }
        }
    }

    public func clearSelection() { webView.evaluateJavaScript("shelf.clearSelection()"); selection = "" }

    // MARK: Settings

    /// Big screens (iPad), set by the view from the reader's size; untouched elsewhere, so the iPhone and Mac never change.
    /// `spread`: the "Pages" layout shows two pages side by side (iPad landscape, like Apple Books); nothing is saved,
    /// turning the iPad back to portrait goes back to one page. `maxColumn`: longest line in points at the default
    /// 19 px text (scaled with the text size), so one page on an iPad in portrait keeps a comfortable measure.
    @ObservationIgnored public private(set) var autoSpread = false
    @ObservationIgnored public private(set) var maxColumn: Double?
    public private(set) var spreadShown = false

    public func setWideLayout(spread: Bool, maxColumn: Double?) {
        guard spread != autoSpread || maxColumn != self.maxColumn else { return }
        autoSpread = spread
        self.maxColumn = maxColumn
        spreadShown = spread && settings.layout == .single
        if webView.url != nil { applySettings() }
    }

    /// The layout reader.js lays out: the saved one, or two pages when `autoSpread` is on and the saved one is Pages.
    var effectiveLayout: ReaderLayout { autoSpread && settings.layout == .single ? .spread : settings.layout }

    var config: [String: Any] {
        let (bg, fg) = settings.theme.css
        #if os(iOS)
        let base = 22.0, v = 54.0
        #else
        let base = 56.0, v = 48.0
        #endif
        var cfg: [String: Any] = ["bg": bg, "fg": fg, "size": settings.fontSize, "lh": settings.lineHeight, "font": settings.font.css ?? "",
                "justify": settings.justify, "margin": base * settings.margin, "vmargin": v, "layout": effectiveLayout.rawValue,
                "accent": "#E07800", "sel": settings.theme.isDark ? "rgba(255,159,10,.35)" : "rgba(255,159,10,.30)"]
        if let maxColumn { cfg["maxCol"] = maxColumn }
        return cfg
    }

    private func configScript() -> String {
        let data = (try? JSONSerialization.data(withJSONObject: config)) ?? Data("{}".utf8)
        return "window.__shelfCfg = \(String(decoding: data, as: UTF8.self));"
    }

    private func applySettings() {
        #if os(iOS)
        webView.scrollView.isScrollEnabled = settings.layout == .scroll
        #endif
        let data = (try? JSONSerialization.data(withJSONObject: config)) ?? Data("{}".utf8)
        webView.evaluateJavaScript("shelf.apply(\(String(decoding: data, as: UTF8.self)))")
    }

    // MARK: WebKit

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let highlights = (item?.highlights ?? []).filter { $0.chapter == chapter }.map { ["id": $0.id.uuidString, "text": $0.text, "color": $0.color] }
        let list = String(decoding: (try? JSONSerialization.data(withJSONObject: highlights)) ?? Data("[]".utf8), as: UTF8.self)
        let frag = pendingFragment.map(Self.js) ?? "null"
        let js = "\(configScript()) if (!window.shelf) { 'no shelf' } else { shelf.start(\(pendingProgression), \(frag), \(list)); 'ok' }"
        webView.evaluateJavaScript(js) { result, error in
            if let error { NSLog("Shelf reader JS error: %@", String(describing: error)) }
            else if (result as? String) != "ok" { NSLog("Shelf reader: %@", String(describing: result)) }
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
        if url.isFileURL {
            let target = url.standardizedFileURL
            if let idx = book.spine.firstIndex(where: { $0.path == target.path }) {
                if idx == chapter, let frag = url.fragment { _ = try? await webView.evaluateJavaScript("shelf.goFragment(\(Self.js(frag)))") }
                else { load(idx, progression: 0, fragment: url.fragment) }
            }
            return .cancel
        }
        onExternalLink?(url)
        return .cancel
    }

    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready", "page":
            page = body["page"] as? Int ?? 0
            pages = body["pages"] as? Int ?? 1
            progression = body["progression"] as? Double ?? 0
            if type == "ready" {
                ready = true
                if let h = pendingHighlight { pendingHighlight = nil; webView.evaluateJavaScript("shelf.goHighlight(\(Self.js(h)))") }
                if let (q, n) = pendingFind { pendingFind = nil; webView.evaluateJavaScript("shelf.goText(\(Self.js(q)), \(n))") }
                if let t = openedAt { NSLog("Shelf reader ready in %.2f s", Date().timeIntervalSince(t)); openedAt = nil }
            }
            save()
        case "log": NSLog("Shelf reader: %@", body["text"] as? String ?? "")
        case "selection":
            selection = body["text"] as? String ?? ""
            if let r = body["rect"] as? [String: Double] { selectionRect = CGRect(x: r["x"] ?? 0, y: r["y"] ?? 0, width: r["w"] ?? 0, height: r["h"] ?? 0) } else { selectionRect = nil }
        case "tap":
            let x = body["x"] as? Double ?? 0.5
            if let h = body["highlight"] as? String { tappedHighlight = h; return }
            if settings.layout == .scroll { onCenterTap?(); return }
            if x < 0.25 { previous() } else if x > 0.75 { next() } else { onCenterTap?() }
        default: break
        }
    }

    static func js(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}

/// Avoids the retain cycle WKUserContentController → handler.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ t: any WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

#if os(iOS)
public struct EpubWebView: UIViewRepresentable {
    let model: EpubReaderModel
    public init(model: EpubReaderModel) { self.model = model }
    public func makeUIView(context: Context) -> WKWebView {
        let wv = model.webView!
        let left = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
        left.direction = .left
        let right = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
        right.direction = .right
        wv.addGestureRecognizer(left); wv.addGestureRecognizer(right)
        DispatchQueue.main.async { model.start() }
        return wv
    }
    public func updateUIView(_ uiView: WKWebView, context: Context) {}
    public func makeCoordinator() -> Coordinator { Coordinator(model) }
    @MainActor public final class Coordinator: NSObject {
        let model: EpubReaderModel
        init(_ m: EpubReaderModel) { model = m }
        @objc func swipe(_ g: UISwipeGestureRecognizer) { if model.settings.layout == .scroll { return }; g.direction == .left ? model.next() : model.previous() }
    }
}
#else
public struct EpubWebView: NSViewRepresentable {
    let model: EpubReaderModel
    public init(model: EpubReaderModel) { self.model = model }
    public func makeNSView(context: Context) -> WKWebView {
        DispatchQueue.main.async { model.start() }
        return model.webView
    }
    public func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif
