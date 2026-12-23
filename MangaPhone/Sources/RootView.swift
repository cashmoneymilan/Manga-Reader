import SwiftUI
import MangaCore
import MangaKit

/// The system tab bar (Liquid Glass on iOS 26), one navigation stack per tab, Search as the search tab.
/// iPad: the same tabs as a sidebar-adaptable tab view (a sidebar like Music and Books, with Downloads under Library
/// and Settings at the bottom); at compact width it falls back to the same tab bar as the iPhone.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Namespace private var zoom
    /// iPhone Duo side column (SideInsets.swift); 0 on other iPhones.
    @State private var sideInsets = EdgeInsets()
    @State private var showSettings = false

    var body: some View {
        @Bindable var router = router
        tabs
        .environment(\.wideLayout, PadLayout.isPad && sizeClass == .regular)
        .environment(\.zoomNamespace, zoom)
        .environment(\.screenSideInsets, sideInsets)
        // Folding or unfolding the Duo resizes the window: re-check which orientations are allowed.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in AppDelegate.refreshOrientations() }
        .overlay(alignment: .top) { importBanner }
        .fullScreenCover(item: $router.reader) { request in
            ReaderView(request: request)
        }
    }

    @ViewBuilder private var tabs: some View {
        @Bindable var router = router
        if PadLayout.isPad {
            TabView(selection: $router.tab) {
                Tab(AppTab.home.title, systemImage: "house", value: AppTab.home) { stack(.home) }
                Tab(AppTab.updates.title, systemImage: "bell", value: AppTab.updates) { stack(.updates) }
                    .badge(app.library.totalNew)
                TabSection("Library") {
                    Tab(AppTab.library.title, systemImage: "books.vertical", value: AppTab.library) { stack(.library) }
                    Tab(AppTab.downloads.title, systemImage: "arrow.down.circle", value: AppTab.downloads) { stack(.downloads) }
                        .defaultVisibility(.hidden, for: .tabBar)
                }
                Tab(AppTab.search.title, systemImage: AppTab.search.icon, value: AppTab.search, role: .search) { stack(.search) }
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabViewSidebarBottomBar {
                Button { showSettings = true } label: {
                    Label("Settings", systemImage: "gearshape")
                        .font(.body)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 12)
            }
            .sheet(isPresented: $showSettings) { PhoneSettingsView() }
        } else {
            TabView(selection: $router.tab) {
                Tab(AppTab.home.title, systemImage: AppTab.home.icon, value: AppTab.home) { stack(.home) }
                Tab(AppTab.updates.title, systemImage: AppTab.updates.icon, value: AppTab.updates) { stack(.updates) }
                    .badge(app.library.totalNew)
                Tab(AppTab.library.title, systemImage: AppTab.library.icon, value: AppTab.library) { stack(.library) }
                Tab(AppTab.search.title, systemImage: AppTab.search.icon, value: AppTab.search, role: .search) { stack(.search) }
            }
            .minimizeTabBarOnScroll()
        }
    }

    private func stack(_ tab: AppTab) -> some View {
        NavigationStack(path: router.path(tab)) {
            root(tab)
                .navigationDestination(for: SeriesRoute.self) { route in
                    if let page = route.page {
                        FeedPageView(page: page)
                    } else {
                        SeriesView(series: route.series).zoomDestination(route.zoomID)
                    }
                }
        }
        // Read inside the tab so the tab bar's own column (the Duo's vertical tab rail) is included.
        .onGeometryChange(for: EdgeInsets.self) { g in
            EdgeInsets(top: 0, leading: g.safeAreaInsets.leading, bottom: 0, trailing: g.safeAreaInsets.trailing)
        } action: { insets in
            if insets != sideInsets { sideInsets = insets }
        }
    }

    @ViewBuilder private func root(_ tab: AppTab) -> some View {
        switch tab {
        case .home: HomeView()
        case .updates: UpdatesView().toolbar { ToolbarItem(placement: .principal) { AppModeToggle() } }
        case .library: LibraryView()
        case .downloads: DownloadsView().toolbar { ToolbarItem(placement: .principal) { AppModeToggle() } }
        case .search: SearchView().toolbar { ToolbarItem(placement: .principal) { AppModeToggle() } }
        }
    }

    // MARK: One-time import notice

    @ViewBuilder private var importBanner: some View {
        if let text = app.importNotice {
            Banner(icon: "books.vertical.fill", text: text) { app.importNotice = nil }
                .frame(maxWidth: PadLayout.isPad && sizeClass == .regular ? 560 : nil)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(5))
                    withAnimation(.snappy) { app.importNotice = nil }
                }
        }
    }
}

private extension View {
    @ViewBuilder func minimizeTabBarOnScroll() -> some View {
        if #available(iOS 26.0, *) { self.tabBarMinimizeBehavior(.onScrollDown) } else { self }
    }
}
