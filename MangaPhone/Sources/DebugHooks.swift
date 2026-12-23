#if DEBUG
import Foundation
import UIKit
import MangaCore
import MangaKit

/// Test navigation for the simulator, from launch arguments (DEBUG builds only):
///   -tab home|updates|library|search
///   -librarySegment downloads       opens Library on Downloads
///   -searchQuery "berserk"          types into Search
///   -seedTrending YES               follows everything in Popular This Week
///   -openSeries "Vinland Saga"      searches every source and opens the best match
///   -follow YES                     follows it
///   -downloadChapter 1              downloads that chapter of the opened series
///   -readChapter 220 / -readLatest YES / -readerPage 5   opens the reader
///   -failSource mangapill           that source's chapter links are broken, so the reader must fall back
///   -brokenChapter YES              every source's link for the opened chapter is broken (failed screen)
///   -landscape YES                  rotates the reader to landscape once it opens
///   -appLandscape YES               rotates the whole app to landscape at launch (iPad: no Simulator window to turn)
///   -importNotice "text"            shows the one-time import banner
@MainActor
enum DebugHooks {
    static let d = UserDefaults.standard
    static var librarySegmentApplied = false

    static func run(app: AppModel, router: Router) async {
        if d.bool(forKey: "appLandscape") {
            for scene in UIApplication.shared.connectedScenes {
                (scene as? UIWindowScene)?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
            }
        }
        if let t = d.string(forKey: "tab"), let tab = AppTab(rawValue: t) { router.tab = tab }
        if let n = d.string(forKey: "importNotice") { app.importNotice = n }
        if d.bool(forKey: "seedTrending") {
            await app.loadTrending()
            app.library.followAll(app.trending)
        }
        guard let title = d.string(forKey: "openSeries") else { return }
        let report = await app.search(title)
        guard let series = report.matches.first else { return }
        router.show(series, in: router.tab == .home ? .search : router.tab)
        let wantsReader = d.string(forKey: "readChapter") != nil || d.bool(forKey: "readLatest")
        let wantsDownload = d.string(forKey: "downloadChapter") != nil
        guard d.bool(forKey: "follow") || wantsReader || wantsDownload else { return }
        let list = await app.chapters(for: series)
        if d.bool(forKey: "follow") {
            app.library.follow(list.series)
            app.library.recordChapters(list, markSeen: true)
        }
        if let n = d.string(forKey: "downloadChapter").flatMap(Double.init),
           let c = list.chapters.first(where: { $0.number == n }) {
            app.downloads.enqueue(list.series, [c])
        }
        var chapter: MergedChapter?
        if let n = d.string(forKey: "readChapter").flatMap(Double.init) {
            chapter = list.chapters.first { $0.number == n }
        } else if d.bool(forKey: "readLatest") {
            chapter = list.latest
        }
        if let chapter { router.read(series, list: list, chapter: chapter, page: d.integer(forKey: "readerPage")) }
    }

    /// Rewrites chapter links so a source fails for real, exercising the aggregator's fallback.
    static func breakSources(_ request: ReaderRequest) -> ReaderRequest {
        let fail = d.string(forKey: "failSource").map(SourceID.init(rawValue:))
        let brokenStart = d.bool(forKey: "brokenChapter")
        guard fail != nil || brokenStart else { return request }
        func rewrite(_ c: MergedChapter) -> MergedChapter {
            let all = brokenStart && c.id == request.start.id
            let options = c.options.map { o -> Chapter in
                guard all || o.sourceID == fail else { return o }
                let bad = URL(string: "https://\(o.url.host ?? "example.com")/chapters/manga-qa-missing-\(o.id)")!
                return Chapter(sourceID: o.sourceID, id: o.id, url: bad, number: o.number, volume: o.volume,
                               title: o.title, language: o.language, scanlator: o.scanlator, uploadedAt: o.uploadedAt)
            }
            return MergedChapter(id: c.id, number: c.number, title: c.title, options: options)
        }
        return ReaderRequest(series: request.series, chapters: request.chapters.map(rewrite), start: rewrite(request.start),
                             page: request.page, source: request.source)
    }

    static func rotateIfAsked() {
        guard d.bool(forKey: "landscape") else { return }
        for scene in UIApplication.shared.connectedScenes {
            (scene as? UIWindowScene)?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
        }
    }
}
#endif
