import SwiftUI
import AppKit
import MangaCore
import MangaKit

/// One window: the page (full width, art runs under the sidebar), the floating sidebar on top,
/// and the reader pushed over everything.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav

    var body: some View {
        ZStack(alignment: .topLeading) {
            Theme.canvas.ignoresSafeArea()
            page
                .id(pageID)
                .transition(.opacity)
                .opacity(nav.reader == nil ? 1 : 0)
                .allowsHitTesting(nav.reader == nil)
            Sidebar()
                .opacity(nav.reader == nil ? 1 : 0)
                .allowsHitTesting(nav.reader == nil)
            if let request = nav.reader {
                ReaderHost(request: request).id(request.id)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(3)
            }
        }
        .ignoresSafeArea()
        .animation(.spring(response: 0.34, dampingFraction: 0.9), value: nav.reader?.id)
        .background(TrafficLights(x: nav.reader == nil ? 22 : 20, centerY: nav.reader == nil ? 28 : 34))
        .task {
            await app.loadTrending(); await app.loadLatest()
        }
        .task {
            // Check followed series on launch and every 30 minutes while the app is open.
            while !Task.isCancelled {
                await app.checkUpdates()
                try? await Task.sleep(for: .seconds(30 * 60))
            }
        }
    }

    private var pageID: String {
        nav.section.rawValue
            + "/" + (nav.currentSeries?.id ?? "")
            + "/\(nav.path.count)"
            + (nav.feedPage.map { "/\($0)" } ?? "")
    }

    @ViewBuilder private var page: some View {
        if let series = nav.currentSeries {
            SeriesView(series: series)
        } else if let feedPage = nav.feedPage {
            FeedPageView(page: feedPage)
        } else {
            switch nav.section {
            case .home: HomeView()
            case .search: SearchView()
            case .updates: UpdatesView()
            case .library: LibraryView()
            case .downloads: DownloadsView()
            }
        }
    }
}

// MARK: Sidebar

/// Floating 150 pt panel inset 8 pt from the window edges, traffic lights inside (mockup .side).
struct Sidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.sectionAccent) private var accent

    var body: some View {
        let rail = nav.sidebarCollapsed
        VStack(alignment: .leading, spacing: 2) {
            MacModeToggle(rail: rail)
            row(.search)
            row(.home)
            row(.updates, count: app.library.totalNew)
            if rail {
                Divider().overlay(Theme.hair).padding(.vertical, 10).padding(.horizontal, 6)
            } else {
                Text("LIBRARY").font(Theme.Font.meta.weight(.semibold)).tracking(0.3).foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 8)
            }
            row(.library)
            row(.downloads, count: app.downloads.activeCount)
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                Text("M").font(Theme.Font.label).foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(LinearGradient(colors: [Theme.accent, Color(hex: 0x7A5CFF)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                if !rail { Text("Manga").font(Theme.Font.body.weight(.medium)).foregroundStyle(Theme.ink2) }
            }
            .padding(8)
            .accessibilityElement(children: .combine)
        }
        // Rail: the toggle sits under the window buttons; full sidebar: beside them (like Finder/Notes).
        .padding(.top, rail ? 76 : 44).padding(.horizontal, 8).padding(.bottom, 8)
        .overlay(alignment: rail ? .top : .topTrailing) { sidebarToggle(rail: rail).padding(.top, rail ? 40 : 9).padding(.trailing, rail ? 0 : 8) }
        .frame(width: nav.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Color(hex: 0x16171B).opacity(0.78)))
                .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.45), radius: 15, y: 8)
        }
        .padding(Metrics.margin)
    }

    private func sidebarToggle(rail: Bool) -> some View {
        Hover { hover in
            Button { withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { nav.sidebarCollapsed.toggle() } } label: {
                Image(systemName: "sidebar.left").font(.system(size: 15))
                    .foregroundStyle(hover ? Theme.ink : Theme.ink3)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .help(rail ? "Show sidebar (⌘\\)" : "Collapse sidebar (⌘\\)")
        .keyboardShortcut("\\", modifiers: .command)
        .accessibilityLabel(rail ? "Show sidebar" : "Collapse sidebar")
    }

    private func row(_ s: Section, count: Int = 0) -> some View {
        let on = nav.section == s
        return Hover { hover in
            Button { nav.go(s) } label: {
                HStack(spacing: 8) {
                    Image(systemName: s.icon).font(.system(size: 15, weight: .regular))
                        .foregroundStyle(on ? accent : Theme.ink2).frame(width: 20)
                        .overlay(alignment: .topTrailing) {
                            if nav.sidebarCollapsed && count > 0 { Circle().fill(accent).frame(width: 7, height: 7).offset(x: 3, y: -2) }
                        }
                    if !nav.sidebarCollapsed {
                        Text(s.rawValue).font(Theme.Font.body.weight(.medium)).foregroundStyle(on ? Theme.ink : Theme.ink2)
                    }
                    if !nav.sidebarCollapsed { Spacer(minLength: 4) }
                    if count > 0 && !nav.sidebarCollapsed {
                        Text("\(count)").font(Theme.Font.meta.weight(.semibold)).foregroundStyle(Theme.ink3).monospacedDigit()
                    }
                }
                .padding(.horizontal, 8).frame(maxWidth: nav.sidebarCollapsed ? .infinity : nil).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(on ? (Color.white.opacity(0.11)) : (hover ? Color.white.opacity(0.05) : .clear)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .help(nav.sidebarCollapsed ? s.rawValue : "")
        .accessibilityLabel(count > 0 ? "\(s.rawValue), \(count) new" : s.rawValue)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Every page scrolls the full window; content starts right of the sidebar.
struct PageScroll<Content: View>: View {
    @Environment(Navigator.self) private var nav
    var top: CGFloat = 32
    /// Called when the bottom comes within a screen of view (paged lists load their next page).
    var onNearBottom: (() -> Void)? = nil
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView(.vertical) {
            content
                .padding(.leading, nav.leading).padding(.trailing, Metrics.trailing)
                .padding(.top, top).padding(.bottom, 48)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
        .onScrollGeometryChange(for: Bool.self) { g in
            g.contentSize.height > g.containerSize.height && g.contentOffset.y + g.containerSize.height > g.contentSize.height - max(600, g.containerSize.height)
        } action: { _, near in
            if near { onNearBottom?() }
        }
    }
}

/// Back button for pushed pages (mockup .round on the series page).
struct BackButton: View {
    @Environment(Navigator.self) private var nav
    var body: some View {
        Button { nav.back() } label: {
            Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
        }
        .buttonStyle(RoundButtonStyle(size: 36, fill: Color(hex: 0x282A30).opacity(0.72)))
        .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        .help("Back (⌘[)")
        .accessibilityLabel("Back")
        .keyboardShortcut("[", modifiers: .command)
    }
}
