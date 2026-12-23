import SwiftUI
import PDFKit
import ShelfCore

/// PDFKit view that remembers the page and reports it back.
@MainActor @Observable
public final class PDFReaderModel {
    public let document: PDFDocument?
    public let itemID: String
    public private(set) var page = 0
    public var pageCount: Int { document?.pageCount ?? 0 }
    @ObservationIgnored let library: LibraryStore
    @ObservationIgnored public let view = PDFView()
    @ObservationIgnored private var observer: NSObjectProtocol?

    public init(url: URL, itemID: String, library: LibraryStore) {
        document = PDFDocument(url: url)
        self.itemID = itemID
        self.library = library
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        #if os(iOS)
        view.backgroundColor = UIColor(white: 0.06, alpha: 1)
        view.pageShadowsEnabled = true
        #else
        view.backgroundColor = NSColor(white: 0.06, alpha: 1)
        #endif
        if let p = library.item(itemID)?.position?.chapter, let pg = document?.page(at: min(p, max(0, pageCount - 1))) {
            view.go(to: pg); page = p
        }
        observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pageChanged() }
        }
    }

    private func pageChanged() {
        guard let doc = document, let current = view.currentPage else { return }
        page = doc.index(for: current)
        let total = pageCount > 1 ? Double(page) / Double(pageCount - 1) : 1
        library.setPosition(itemID, ReadingPosition(chapter: page, progression: 0, total: total, label: "Page \(page + 1) of \(pageCount)"))
    }

    public func go(page p: Int) { if let pg = document?.page(at: p) { view.go(to: pg) } }

    public var outline: [(String, Int)] {
        guard let doc = document, let root = doc.outlineRoot else { return [] }
        var out: [(String, Int)] = []
        for i in 0..<root.numberOfChildren {
            if let c = root.child(at: i), let label = c.label, let pg = c.destination?.page { out.append((label, doc.index(for: pg))) }
        }
        return out
    }
}

#if os(iOS)
public struct PDFKitView: UIViewRepresentable {
    let model: PDFReaderModel
    public init(model: PDFReaderModel) { self.model = model }
    public func makeUIView(context: Context) -> PDFView { model.view }
    public func updateUIView(_ uiView: PDFView, context: Context) {}
}
#else
public struct PDFKitView: NSViewRepresentable {
    let model: PDFReaderModel
    public init(model: PDFReaderModel) { self.model = model }
    public func makeNSView(context: Context) -> PDFView { model.view }
    public func updateNSView(_ nsView: PDFView, context: Context) {}
}
#endif
