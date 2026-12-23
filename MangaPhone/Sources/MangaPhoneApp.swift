import SwiftUI
import UIKit
import MangaKit
import ShelfKit

@main
struct MangaPhoneApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = MangaKit.AppModel(defaultMode: .single)
    @State private var books = ShelfKit.AppModel()
    @State private var router = Router()
    @AppStorage("appMode") private var modeRaw = AppMode.manga.rawValue
    @Environment(\.scenePhase) private var scenePhase

    private var isBooks: Bool { AppMode(rawValue: modeRaw) == .books }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if isBooks {
                    BooksRootView()
                        .environment(books)
                } else {
                    RootView()
                        .id("main-root")
                        .environment(app)
                        .environment(router)
                        .environment(\.imageLoader, app.imageLoader)
                        .environment(\.sectionAccent, MangaKit.Theme.accent)
                }
            }
            .preferredColorScheme(.dark)
            .tint(isBooks ? ShelfKit.Theme.accent : MangaKit.Theme.accent)
            .onOpenURL { url in
                let r = Importer.importFiles([url], into: books.library)
                if !r.added.isEmpty {
                    modeRaw = AppMode.books.rawValue
                    books.notice = "Added \(r.added.count) book\(r.added.count == 1 ? "" : "s")"
                }
            }
            .task { await launchWork() }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    Task { await checkUpdatesIfStale() }
                case .inactive: break
                case .background:
                    books.player.saveNow()
                @unknown default: break
                }
            }
        }
    }

    private func launchWork() async {
        #if DEBUG
        await DebugHooks.run(app: app, router: router)
        #endif
        async let trending: Void = app.loadTrending()
        async let updates: Void = checkUpdatesIfStale(force: true)
        _ = await (trending, updates)
    }

    /// Checks followed series on launch and when coming back after more than 30 minutes.
    private func checkUpdatesIfStale(force: Bool = false) async {
        let key = "lastUpdateCheck"
        let last = UserDefaults.standard.object(forKey: key) as? Date ?? .distantPast
        guard force || Date.now.timeIntervalSince(last) > 30 * 60 else { return }
        UserDefaults.standard.set(Date.now, forKey: key)
        await app.checkUpdates()
    }
}

/// Orientation rules. iPad and a large screen (the unfolded iPhone Duo: shorter side of the window at least 600 pt)
/// turn freely and are never forced. A normal screen stays in portrait except while the reader is open.
/// Re-checked whenever the window changes size (fold/unfold), see `refreshOrientations`.
final class AppDelegate: NSObject, UIApplicationDelegate {
    nonisolated(unsafe) static var readerOpen = false

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientations(for: window?.windowScene)
    }

    @MainActor static func orientations(for scene: UIWindowScene?) -> UIInterfaceOrientationMask {
        if isLargeScreen(scene) { return .all }
        return readerOpen ? .allButUpsideDown : .portrait
    }

    /// Shorter side of the scene at least 600 pt (the Duo's inner screen; not the outer screen, not other iPhones).
    /// Always true on iPad: a narrow Split View or Stage Manager window must never turn the whole iPad to portrait.
    @MainActor static func isLargeScreen(_ scene: UIWindowScene?) -> Bool {
        if UIDevice.current.userInterfaceIdiom == .pad { return true }
        guard let scene else { return false }
        let size = scene.coordinateSpace.bounds.size
        return min(size.width, size.height) >= 600
    }

    @MainActor static func allowRotation(_ allowed: Bool) {
        readerOpen = allowed
        refreshOrientations()
    }

    /// Tells every controller on screen to ask again, and on a normal screen outside the reader turns back to portrait.
    @MainActor static func refreshOrientations() {
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            for window in scene.windows {
                var controller = window.rootViewController
                while let c = controller {
                    c.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = c.presentedViewController
                }
            }
            if !readerOpen && !isLargeScreen(scene) {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
    }
}
