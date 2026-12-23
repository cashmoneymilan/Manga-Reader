import SwiftUI
import UniformTypeIdentifiers
import ShelfCore
import ShelfKit

enum AppMode: String, CaseIterable {
    case manga = "Manga"
    case books = "Books"
}

/// Top-bar segmented toggle that flips the whole app between Manga (blue) and Books (orange).
struct AppModeToggle: View {
    @AppStorage("appMode") private var modeRaw = AppMode.manga.rawValue

    private var mode: Binding<AppMode> {
        Binding(
            get: { AppMode(rawValue: modeRaw) ?? .manga },
            set: { newValue in
                withAnimation(.snappy(duration: 0.22)) { modeRaw = newValue.rawValue }
            }
        )
    }

    var body: some View {
        Picker("Mode", selection: mode) {
            Text("Manga").tag(AppMode.manga)
            Text("Books").tag(AppMode.books)
        }
        .pickerStyle(.segmented)
        .frame(width: 164)
        .accessibilityLabel("Switch between Manga and Books")
    }
}

// MARK: - Books Router

@MainActor @Observable
final class BooksRouter {
    enum Tab: Hashable { case library, search }
    struct ReaderID: Identifiable { let id: String }

    var tab: Tab = .library
    var reader: ReaderID?
    var showPlayer = false
    var showImporter = false

    func open(_ item: ShelfItem, app: ShelfKit.AppModel) {
        if item.isAudio {
            if !item.tracks.isEmpty {
                app.player.open(item)
                showPlayer = true
            } else {
                Task {
                    await app.play(item.book)
                    if app.player.itemID != nil { showPlayer = true }
                }
            }
        } else if app.library.localURL(item) != nil {
            reader = ReaderID(id: item.id)
        } else {
            app.get(item.book)
        }
    }
}

// MARK: - Books Root (iPhone / iPad)

struct BooksRootView: View {
    @Environment(ShelfKit.AppModel.self) private var books
    @State private var router = BooksRouter()

    static let importTypes: [UTType] = [
        .epub, .pdf, .mp3, .mpeg4Audio, .folder,
        UTType(filenameExtension: "mobi") ?? .data,
        UTType(filenameExtension: "m4b") ?? .audio
    ]

    var body: some View {
        TabView(selection: $router.tab) {
            SwiftUI.Tab("Library", systemImage: "books.vertical.fill", value: BooksRouter.Tab.library) {
                NavigationStack {
                    BooksLibraryView()
                }
            }
            .badge(books.downloads.active.count)

            SwiftUI.Tab("Search", systemImage: "magnifyingglass", value: BooksRouter.Tab.search, role: .search) {
                NavigationStack {
                    BooksSearchView()
                }
            }
        }
        .environment(router)
        .tint(ShelfKit.Theme.accent)
        .booksMiniPlayer(visible: books.player.itemID != nil) {
            BooksMiniPlayer()
                .environment(books)
                .environment(router)
        }
        .fullScreenCover(item: $router.reader) { req in
            BooksReaderScreen(itemID: req.id)
                .environment(books)
        }
        .fullScreenCover(isPresented: $router.showPlayer) {
            BooksPlayerView()
                .environment(books)
        }
        .fileImporter(isPresented: $router.showImporter, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            let r = Importer.importFiles(urls, into: books.library)
            books.notice = r.added.isEmpty
                ? "Nothing imported (EPUB, PDF, MOBI, MP3, M4B)"
                : "Added \(r.added.count) book\(r.added.count == 1 ? "" : "s")"
        }
        .overlay(alignment: .top) { BooksNoticeBanner() }
        .task {
            if books.standardNew.isEmpty && books.gutenbergPopular.isEmpty {
                await books.loadShelves()
            }
        }
    }
}

private extension View {
    @ViewBuilder func booksMiniPlayer<C: View>(visible: Bool, @ViewBuilder content: () -> C) -> some View {
        if #available(iOS 26.0, *) {
            if visible {
                self.tabViewBottomAccessory { content() }.tabBarMinimizeBehavior(.onScrollDown)
            } else {
                self.tabBarMinimizeBehavior(.onScrollDown)
            }
        } else {
            self.safeAreaInset(edge: .bottom) {
                if visible {
                    content()
                        .padding(.horizontal, 12)
                        .padding(.bottom, 52)
                }
            }
        }
    }
}

private struct BooksNoticeBanner: View {
    @Environment(ShelfKit.AppModel.self) private var books
    var body: some View {
        if let text = books.notice {
            Text(text)
                .font(ShelfKit.Theme.Font.bodyStrong)
                .foregroundStyle(ShelfKit.Theme.ink)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(ShelfKit.Theme.surface2))
                .overlay(Capsule().strokeBorder(ShelfKit.Theme.hair2))
                .padding(.top, 8).padding(.horizontal, 20)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation { books.notice = nil }
                }
        }
    }
}

// MARK: - Books Library

private struct BooksLibraryView: View {
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(BooksRouter.self) private var router
    @State private var filter: LibraryFilter = .all

    private let columns = [GridItem(.adaptive(minimum: 112, maximum: 156), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !books.library.continueItems.isEmpty && filter == .all {
                    continueSection
                }

                Picker("Filter", selection: $filter) {
                    Text("All").tag(LibraryFilter.all)
                    Text("Ebooks").tag(LibraryFilter.books)
                    Text("Audiobooks").tag(LibraryFilter.audiobooks)
                    Text("Finished").tag(LibraryFilter.finished)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                let items = books.library.filtered(filter)
                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 38, weight: .light))
                            .foregroundStyle(ShelfKit.Theme.ink3)
                        Text(filter == .all ? "No books yet" : "Nothing in \(filter.rawValue)")
                            .font(ShelfKit.Theme.Font.section)
                            .foregroundStyle(ShelfKit.Theme.ink)
                        Text("Import EPUB, PDF, MP3 or M4B files you own, or search free classics.")
                            .font(ShelfKit.Theme.Font.body)
                            .foregroundStyle(ShelfKit.Theme.ink3)
                            .multilineTextAlignment(.center)
                        Button {
                            router.showImporter = true
                        } label: {
                            Label("Import Book or Audiobook", systemImage: "square.and.arrow.down")
                                .font(ShelfKit.Theme.Font.bodyStrong)
                                .foregroundStyle(.black)
                                .padding(.horizontal, 18).padding(.vertical, 11)
                                .background(Capsule().fill(ShelfKit.Theme.accent))
                        }
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 56)
                    .padding(.horizontal, 32)
                } else {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(items) { item in
                            BookGridTile(item: item) {
                                router.open(item, app: books)
                            }
                            .contextMenu {
                                Button(item.finished ? "Mark Unfinished" : "Mark Finished") {
                                    books.library.update(item.id) { $0.finished.toggle() }
                                }
                                Button("Remove from Library", role: .destructive) {
                                    books.library.remove(item.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(ShelfKit.Theme.canvas.ignoresSafeArea())
        .navigationTitle("Books")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .principal) { AppModeToggle() }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    router.showImporter = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Import books")
            }
        }
    }

    private var continueSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Continue")
                .font(ShelfKit.Theme.Font.section)
                .foregroundStyle(ShelfKit.Theme.ink)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(books.library.continueItems.prefix(8)) { item in
                        Button {
                            router.open(item, app: books)
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(item.book, width: 58, height: 86)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.book.title)
                                        .font(ShelfKit.Theme.Font.bodyStrong)
                                        .foregroundStyle(ShelfKit.Theme.ink)
                                        .lineLimit(2)
                                    if !item.book.authorLine.isEmpty {
                                        Text(item.book.authorLine)
                                            .font(ShelfKit.Theme.Font.meta)
                                            .foregroundStyle(ShelfKit.Theme.ink3)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    ProgressView(value: item.progress)
                                        .tint(ShelfKit.Theme.accent)
                                    Text("\(Int((item.progress * 100).rounded()))%")
                                        .font(ShelfKit.Theme.Font.meta)
                                        .foregroundStyle(ShelfKit.Theme.ink3)
                                        .monospacedDigit()
                                }
                                .frame(width: 150, alignment: .leading)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ShelfKit.Theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(ShelfKit.Theme.hair))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

private struct BookGridTile: View {
    let item: ShelfItem
    let action: () -> Void
    @Environment(ShelfKit.AppModel.self) private var books

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    CoverView(item.book, width: 118, height: item.isAudio ? 118 : 174)
                        .frame(maxWidth: .infinity)
                    if item.isAudio {
                        Image(systemName: "headphones")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(6)
                            .background(Circle().fill(ShelfKit.Theme.accent))
                            .padding(6)
                    } else if books.library.localURL(item) == nil {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(Circle().fill(.black.opacity(0.65)))
                            .padding(6)
                    }
                }
                Text(item.book.title)
                    .font(ShelfKit.Theme.Font.bodyStrong)
                    .foregroundStyle(ShelfKit.Theme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !item.book.authorLine.isEmpty {
                    Text(item.book.authorLine)
                        .font(ShelfKit.Theme.Font.meta)
                        .foregroundStyle(ShelfKit.Theme.ink3)
                        .lineLimit(1)
                }
                if item.progress > 0 {
                    ProgressView(value: item.progress)
                        .tint(ShelfKit.Theme.accent)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Books Free Catalog Search

private struct BooksSearchView: View {
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(BooksRouter.self) private var router

    var body: some View {
        @Bindable var search = books.search
        List {
            if search.isSearching {
                HStack {
                    Spacer()
                    ProgressView().tint(ShelfKit.Theme.accent)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else if !search.lastQuery.isEmpty {
                let list = search.free
                if list.isEmpty {
                    Text("No free copies found for “\(search.lastQuery)”. You can import EPUB, PDF, MP3 or M4B files from Library.")
                        .font(ShelfKit.Theme.Font.body)
                        .foregroundStyle(ShelfKit.Theme.ink3)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(list) { book in
                        BookSearchRow(book: book)
                            .listRowBackground(ShelfKit.Theme.surface)
                    }
                }
            } else {
                if !books.standardNew.isEmpty {
                    SwiftUI.Section("Standard Ebooks — New") {
                        ForEach(books.standardNew.prefix(12)) { book in
                            BookSearchRow(book: book)
                                .listRowBackground(ShelfKit.Theme.surface)
                        }
                    }
                }
                if !books.libriVoxPopular.isEmpty {
                    SwiftUI.Section("LibriVox — Popular Audiobooks") {
                        ForEach(books.libriVoxPopular.prefix(12)) { book in
                            BookSearchRow(book: book)
                                .listRowBackground(ShelfKit.Theme.surface)
                        }
                    }
                }
                if !books.gutenbergPopular.isEmpty {
                    SwiftUI.Section("Project Gutenberg — Popular") {
                        ForEach(books.gutenbergPopular.prefix(12)) { book in
                            BookSearchRow(book: book)
                                .listRowBackground(ShelfKit.Theme.surface)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(ShelfKit.Theme.canvas.ignoresSafeArea())
        .navigationTitle("Free Books")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $search.query, prompt: "Title or author (free classics & audiobooks)")
        .onSubmit(of: .search) { books.search.run() }
        .toolbar {
            ToolbarItem(placement: .principal) { AppModeToggle() }
        }
    }
}

private struct BookSearchRow: View {
    let book: Book
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(BooksRouter.self) private var router

    var body: some View {
        let item = books.library.item(book.id)
        let dlState = books.downloads.state(book.id)
        let isLocal = item.flatMap { books.library.localURL($0) } != nil
        HStack(spacing: 12) {
            CoverView(book, width: 48, height: book.mediaType == .audiobook ? 48 : 72)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title)
                    .font(ShelfKit.Theme.Font.bodyStrong)
                    .foregroundStyle(ShelfKit.Theme.ink)
                    .lineLimit(2)
                if !book.authorLine.isEmpty {
                    Text(book.authorLine)
                        .font(ShelfKit.Theme.Font.meta)
                        .foregroundStyle(ShelfKit.Theme.ink3)
                        .lineLimit(1)
                }
                Text(book.mediaType == .audiobook ? "Audiobook" : "Ebook")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ShelfKit.Theme.accent)
            }
            Spacer(minLength: 8)
            if case .downloading(let progress, _, _) = dlState {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .tint(ShelfKit.Theme.accent)
            } else if case .queued = dlState {
                ProgressView().tint(ShelfKit.Theme.accent)
            } else if book.mediaType == .audiobook {
                Button("Listen") {
                    Task {
                        await books.play(book)
                        if books.player.itemID != nil { router.showPlayer = true }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(ShelfKit.Theme.accent)
                .foregroundStyle(.black)
            } else if isLocal, let item {
                Button("Read") {
                    router.open(item, app: books)
                }
                .buttonStyle(.borderedProminent)
                .tint(ShelfKit.Theme.accent)
                .foregroundStyle(.black)
            } else {
                Button("Get") {
                    books.get(book)
                }
                .buttonStyle(.bordered)
                .tint(ShelfKit.Theme.accent)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Mini Player & Full Audiobook Player

private struct BooksMiniPlayer: View {
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(BooksRouter.self) private var router

    var body: some View {
        let p = books.player
        HStack(spacing: 12) {
            if let item = p.item { CoverView(item.book, width: 36, height: 36) }
            VStack(alignment: .leading, spacing: 2) {
                Text(p.item?.book.title ?? "").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(p.miniLine).font(.system(size: 13)).foregroundStyle(ShelfKit.Theme.ink3).lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: 4)
            Button { p.toggle() } label: {
                Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 20)).frame(width: 40, height: 40)
            }
            Button { p.skip(30) } label: {
                Image(systemName: "goforward.30").font(.system(size: 20)).frame(width: 40, height: 40)
            }
        }
        .foregroundStyle(ShelfKit.Theme.ink)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onTapGesture { router.showPlayer = true }
    }
}

private struct BooksPlayerView: View {
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(\.dismiss) private var dismiss
    @State private var scrub: Double?
    @State private var showChapters = false

    var body: some View {
        let p = books.player
        NavigationStack {
            VStack(spacing: 24) {
                if let item = p.item {
                    Spacer(minLength: 8)
                    PlayerArtCard(item.book, size: 280)
                    VStack(spacing: 4) {
                        Text(item.book.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(p.track?.title ?? item.book.authorLine)
                            .font(.subheadline)
                            .foregroundStyle(ShelfKit.Theme.ink3)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 24)

                    Scrubber(
                        value: Binding(get: { scrub ?? p.time }, set: { scrub = $0 }),
                        duration: max(p.trackDuration, p.track?.duration ?? 1)
                    ) { t in
                        scrub = nil
                        p.seek(to: t)
                    }
                    .padding(.horizontal, 24)

                    TransportRow(player: p, big: true)
                        .padding(.horizontal, 16)

                    HStack(spacing: 24) {
                        Menu {
                            ForEach([Float(0.75), 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { r in
                                Button("\(r, specifier: "%.2g")×") { p.rate = r }
                            }
                        } label: {
                            Text("\(p.rate, specifier: "%.2g")×")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ShelfKit.Theme.accent)
                        }

                        Menu {
                            Button("Off") { p.setSleep(.off) }
                            Button("15 min") { p.setSleep(.at(.now.addingTimeInterval(15 * 60))) }
                            Button("30 min") { p.setSleep(.at(.now.addingTimeInterval(30 * 60))) }
                            Button("End of Chapter") { p.setSleep(.endOfChapter) }
                        } label: {
                            Label(p.sleep.label ?? "Sleep", systemImage: "moon.zzz")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(p.sleep == .off ? ShelfKit.Theme.ink2 : ShelfKit.Theme.accent)
                        }

                        if p.tracks.count > 1 {
                            Button { showChapters = true } label: {
                                Label("Chapters", systemImage: "list.bullet")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ShelfKit.Theme.ink2)
                            }
                        }
                    }
                    Spacer()
                } else {
                    Text("Nothing playing").foregroundStyle(ShelfKit.Theme.ink3)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShelfKit.Theme.canvas.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .tint(ShelfKit.Theme.accent)
                }
            }
            .sheet(isPresented: $showChapters) {
                NavigationStack {
                    List(Array(p.tracks.enumerated()), id: \.offset) { idx, track in
                        Button {
                            p.jump(to: idx)
                            showChapters = false
                        } label: {
                            HStack {
                                Text(track.title)
                                    .foregroundStyle(idx == p.trackIndex ? ShelfKit.Theme.accent : ShelfKit.Theme.ink)
                                Spacer()
                                if idx == p.trackIndex {
                                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(ShelfKit.Theme.accent)
                                }
                            }
                        }
                        .listRowBackground(ShelfKit.Theme.surface)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(ShelfKit.Theme.canvas)
                    .navigationTitle("Chapters")
                    .navigationBarTitleDisplayMode(.inline)
                }
                .preferredColorScheme(.dark)
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - EPUB & PDF Reader Screen

private struct BooksReaderScreen: View {
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(\.dismiss) private var dismiss
    let itemID: String
    @State private var epub: EpubReaderModel?
    @State private var pdf: PDFReaderModel?
    @State private var error: String?

    var body: some View {
        Group {
            if let epub {
                BooksEpubScreen(model: epub, close: { dismiss() })
            } else if let pdf {
                BooksPDFScreen(model: pdf, title: books.library.item(itemID)?.book.title ?? "", close: { dismiss() })
            } else if let error {
                VStack(spacing: 16) {
                    Text("Can't open this book").font(ShelfKit.Theme.Font.section).foregroundStyle(ShelfKit.Theme.ink)
                    Text(error).font(ShelfKit.Theme.Font.body).foregroundStyle(ShelfKit.Theme.ink3).multilineTextAlignment(.center)
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .tint(ShelfKit.Theme.accent)
                        .foregroundStyle(.black)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ShelfKit.Theme.canvas.ignoresSafeArea())
            } else {
                ProgressView().tint(ShelfKit.Theme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ShelfKit.Theme.canvas.ignoresSafeArea())
            }
        }
        .task { await open() }
    }

    private func open() async {
        guard let item = books.library.item(itemID), let url = books.library.localURL(item) else {
            error = "The file isn't downloaded on this device."
            return
        }
        books.library.update(itemID) { $0.lastOpened = .now }
        switch item.format {
        case .pdf?:
            pdf = PDFReaderModel(url: url, itemID: itemID, library: books.library)
        case .epub?, nil:
            do {
                let book = try await EpubBook.openAsync(url, key: itemID)
                epub = EpubReaderModel(book: book, itemID: itemID, library: books.library, defaultLayout: .single)
            } catch {
                self.error = "This EPUB couldn't be read (\(error.localizedDescription))."
            }
        default:
            error = "\(item.format?.label ?? "This format") isn't supported for reading."
        }
    }
}

private struct BooksEpubScreen: View {
    @Bindable var model: EpubReaderModel
    let close: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var chrome = true
    @State private var showContents = false
    @State private var showSettings = false

    var body: some View {
        let theme = model.settings.theme
        let bg = Color(hex: theme.background), fg = Color(hex: theme.text)
        ZStack {
            bg.ignoresSafeArea()
            EpubWebView(model: model)
                .padding(.top, 48).padding(.bottom, 34)
                .opacity(model.ready ? 1 : 0.01)
            if !model.ready { ProgressView().tint(fg) }

            VStack(spacing: 0) {
                HStack {
                    if chrome {
                        Button(action: close) {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(fg)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(fg.opacity(0.12)))
                        }
                    }
                    Spacer()
                    Text(model.item?.book.title ?? "")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(fg.opacity(0.75))
                        .lineLimit(1)
                    Spacer()
                    if chrome || model.isBookmarked {
                        Button { model.toggleBookmark() } label: {
                            Image(systemName: model.isBookmarked ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(model.isBookmarked ? ShelfKit.Theme.accent : fg)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(fg.opacity(0.12)))
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8)

                Spacer()

                if chrome {
                    HStack(spacing: 16) {
                        Button { showContents = true } label: {
                            Image(systemName: "list.bullet").foregroundStyle(fg)
                                .frame(width: 38, height: 38).background(Circle().fill(fg.opacity(0.12)))
                        }
                        Spacer()
                        Text("\(Int((model.total * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(fg.opacity(0.7))
                        Spacer()
                        Button { showSettings = true } label: {
                            Image(systemName: "textformat.size").foregroundStyle(fg)
                                .frame(width: 38, height: 38).background(Circle().fill(fg.opacity(0.12)))
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 12)
                }
            }
        }
        .onAppear {
            model.onCenterTap = { withAnimation(.easeOut(duration: 0.18)) { chrome.toggle() } }
            model.onExternalLink = { openURL($0) }
            model.start()
        }
        .sheet(isPresented: $showContents) {
            NavigationStack {
                List {
                    ContentsRows(model: model, tab: .contents) { showContents = false }
                }
                .navigationTitle("Contents")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showContents = false } } }
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                VStack(spacing: 20) {
                    TextSizeStepper(size: $model.settings.fontSize)
                    ThemeGrid(theme: $model.settings.theme)
                    Spacer()
                }
                .padding(20)
                .background(ShelfKit.Theme.surface)
                .navigationTitle("Appearance")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } } }
            }
            .presentationDetents([.medium])
            .preferredColorScheme(.dark)
        }
    }
}

private struct BooksPDFScreen: View {
    @Bindable var model: PDFReaderModel
    let title: String
    let close: () -> Void

    var body: some View {
        NavigationStack {
            PDFKitView(model: model)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done", action: close).tint(ShelfKit.Theme.accent)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}
