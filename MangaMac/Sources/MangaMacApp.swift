import SwiftUI
import AppKit
import MangaKit
import ShelfKit

@main
struct MangaMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @State private var app = MangaKit.AppModel(defaultMode: .double)
    @State private var books = ShelfKit.AppModel()
    @State private var nav = Navigator()
    @AppStorage("appMode") private var modeRaw = MacAppMode.manga.rawValue

    private var isBooks: Bool { MacAppMode(rawValue: modeRaw) == .books }

    var body: some Scene {
        WindowGroup("Manga", id: "main") {
            ZStack {
                if isBooks {
                    BooksMacRootView()
                        .environment(books)
                } else {
                    RootView()
                        .id("main-root")
                        .environment(app)
                        .environment(nav)
                        .environment(\.imageLoader, app.imageLoader)
                        .environment(\.sectionAccent, MangaKit.Theme.accent)
                }
            }
            .preferredColorScheme(.dark)
            .tint(isBooks ? ShelfKit.Theme.accent : MangaKit.Theme.accent)
            .foregroundStyle(MangaKit.Theme.ink)
            .frame(minWidth: 1100, minHeight: 720)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Go") {
                Button(isBooks ? "Switch to Manga" : "Switch to Books") {
                    withAnimation(.snappy(duration: 0.22)) {
                        modeRaw = (isBooks ? MacAppMode.manga : MacAppMode.books).rawValue
                    }
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                Divider()
                ForEach(Array(Section.allCases.enumerated()), id: \.element) { i, s in
                    Button(s.rawValue) {
                        modeRaw = MacAppMode.manga.rawValue
                        nav.closeReader()
                        nav.go(s)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                }
                Divider()
                Button("Find") { nav.closeReader(); nav.go(.search); nav.focusSearch += 1 }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Back") { nav.back() }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!nav.canGoBack)
            }
        }
        WindowGroup("Book Reader", id: "books-reader", for: String.self) { $itemID in
            if let itemID {
                BooksMacReaderWindow(itemID: itemID)
                    .environment(books)
                    .preferredColorScheme(.dark)
                    .tint(ShelfKit.Theme.accent)
            }
        }
        .defaultSize(width: 980, height: 760)
        Window("Audiobook Player", id: "books-player") {
            BooksMacPlayerWindow()
                .environment(books)
                .preferredColorScheme(.dark)
                .tint(ShelfKit.Theme.accent)
        }
        .windowResizability(.contentSize)
        Settings {
            SettingsView()
                .environment(app)
                .environment(\.sectionAccent, MangaKit.Theme.accent)
        }
    }
}

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MacAppIcon.applySaved()
    }
}
