import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ShelfCore
import ShelfKit

enum MacAppMode: String, CaseIterable {
    case manga = "Manga"
    case books = "Books"
}

/// Top-of-sidebar segmented toggle that flips the whole Mac app between Manga (blue) and Books (orange).
struct MacModeToggle: View {
    let rail: Bool
    @AppStorage("appMode") private var modeRaw = MacAppMode.manga.rawValue

    private var mode: MacAppMode { MacAppMode(rawValue: modeRaw) ?? .manga }

    var body: some View {
        if rail {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    modeRaw = (mode == .manga ? MacAppMode.books : MacAppMode.manga).rawValue
                }
            } label: {
                Image(systemName: mode == .manga ? "book.closed.fill" : "books.vertical.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(mode == .manga ? Color(red: 0.24, green: 0.55, blue: 1.0) : ShelfKit.Theme.accent)
                    .frame(maxWidth: .infinity).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help(mode == .manga ? "Switch to Books (⌘⇧B)" : "Switch to Manga (⌘⇧B)")
        } else {
            HStack(spacing: 2) {
                pill(.manga, color: Color(red: 0.24, green: 0.55, blue: 1.0))
                pill(.books, color: ShelfKit.Theme.accent)
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.07)))
            .padding(.bottom, 8)
        }
    }

    private func pill(_ target: MacAppMode, color: Color) -> some View {
        let on = mode == target
        return Button {
            withAnimation(.snappy(duration: 0.22)) { modeRaw = target.rawValue }
        } label: {
            Text(target.rawValue)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? (target == .books ? Color.black : Color.white) : ShelfKit.Theme.ink2)
                .frame(maxWidth: .infinity).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? color : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Books Mac Root

struct BooksMacRootView: View {
    enum Tab: Hashable { case all, ebooks, audiobooks, finished, search }

    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(\.openWindow) private var openWindow
    @State private var tab: Tab = .all
    @State private var importing = false
    @State private var sidebarCollapsed = false

    private var sidebarWidth: CGFloat { sidebarCollapsed ? 54 : 186 }
    private var leadingInset: CGFloat { sidebarWidth + 28 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ShelfKit.Theme.canvas.ignoresSafeArea()

            Group {
                if tab == .search {
                    BooksMacSearchView(leading: leadingInset)
                } else {
                    BooksMacLibraryView(filter: libraryFilter, leading: leadingInset, onImport: { importing = true })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            sidebar
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) { BooksMacNoticeBanner() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [.epub, .pdf, .mp3, .folder,
                                  UTType(filenameExtension: "m4b") ?? .audio,
                                  UTType(filenameExtension: "mobi") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            let r = Importer.importFiles(urls, into: books.library)
            books.notice = r.added.isEmpty
                ? "Nothing imported (EPUB, PDF, MOBI, MP3, M4B)"
                : "Added \(r.added.count) book\(r.added.count == 1 ? "" : "s")"
        }
        .task {
            if books.standardNew.isEmpty && books.gutenbergPopular.isEmpty {
                await books.loadShelves()
            }
        }
    }

    private var libraryFilter: LibraryFilter {
        switch tab {
        case .all, .search: .all
        case .ebooks: .books
        case .audiobooks: .audiobooks
        case .finished: .finished
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            MacModeToggle(rail: sidebarCollapsed)
            row(.all, title: "All Books", icon: "books.vertical", count: books.library.count(.all))
            row(.ebooks, title: "Ebooks", icon: "book", count: books.library.count(.books))
            row(.audiobooks, title: "Audiobooks", icon: "headphones", count: books.library.count(.audiobooks))
            row(.finished, title: "Finished", icon: "checkmark.circle", count: books.library.count(.finished))
            Divider().overlay(ShelfKit.Theme.hair).padding(.vertical, 8).padding(.horizontal, 6)
            row(.search, title: "Free Books", icon: "magnifyingglass", count: 0)
            Button { importing = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ShelfKit.Theme.accent)
                        .frame(width: 20)
                    if !sidebarCollapsed {
                        Text("Import Files…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ShelfKit.Theme.ink)
                        Spacer()
                    }
                }
                .padding(.horizontal, 8).frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("i", modifiers: .command)

            Spacer(minLength: 12)

            if books.player.itemID != nil, !sidebarCollapsed {
                BooksMacSidebarPlayer()
            }
        }
        .padding(.top, sidebarCollapsed ? 76 : 44).padding(.horizontal, 8).padding(.bottom, 8)
        .overlay(alignment: sidebarCollapsed ? .top : .topTrailing) {
            Button {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { sidebarCollapsed.toggle() }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 15))
                    .foregroundStyle(ShelfKit.Theme.ink3)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .padding(.top, sidebarCollapsed ? 40 : 9).padding(.trailing, sidebarCollapsed ? 0 : 8)
        }
        .frame(width: sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Color(red: 22/255, green: 23/255, blue: 27/255).opacity(0.78)))
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.45), radius: 15, y: 8)
        }
        .padding(8)
    }

    private func row(_ t: Tab, title: String, icon: String, count: Int) -> some View {
        let on = tab == t
        return Button { tab = t } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(on ? ShelfKit.Theme.accent : ShelfKit.Theme.ink2)
                    .frame(width: 20)
                if !sidebarCollapsed {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(on ? ShelfKit.Theme.ink : ShelfKit.Theme.ink2)
                    Spacer(minLength: 4)
                    if count > 0 {
                        Text("\(count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(ShelfKit.Theme.ink3).monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 8).frame(maxWidth: sidebarCollapsed ? .infinity : nil).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Color.white.opacity(0.11) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let valid = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !valid.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            for p in valid {
                if let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
                   let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                let r = Importer.importFiles(urls, into: books.library)
                books.notice = r.added.isEmpty
                    ? "Nothing imported (EPUB, PDF, MOBI, MP3, M4B)"
                    : "Added \(r.added.count) book\(r.added.count == 1 ? "" : "s")"
            }
        }
        return true
    }
}

private struct BooksMacNoticeBanner: View {
    @Environment(ShelfKit.AppModel.self) private var books
    var body: some View {
        if let text = books.notice {
            Text(text)
                .font(ShelfKit.Theme.Font.bodyStrong)
                .foregroundStyle(ShelfKit.Theme.ink)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(ShelfKit.Theme.surface2))
                .overlay(Capsule().strokeBorder(ShelfKit.Theme.hair2))
                .padding(.top, 16)
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation { books.notice = nil }
                }
        }
    }
}

// MARK: - Books Mac Library

private struct BooksMacLibraryView: View {
    let filter: LibraryFilter
    let leading: CGFloat
    let onImport: () -> Void
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(\.openWindow) private var openWindow

    private let columns = [GridItem(.adaptive(minimum: 136, maximum: 170), spacing: 22)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text(filter.rawValue)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(ShelfKit.Theme.ink)
                    Spacer()
                    Button(action: onImport) {
                        Label("Import", systemImage: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(Capsule().fill(ShelfKit.Theme.accent))
                    }
                    .buttonStyle(.plain)
                }

                let items = books.library.filtered(filter)
                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(ShelfKit.Theme.ink3)
                        Text("No books yet")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(ShelfKit.Theme.ink)
                        Text("Drop EPUB, PDF, MP3 or M4B files onto this window, click Import, or search Free Books.")
                            .font(.body)
                            .foregroundStyle(ShelfKit.Theme.ink3)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 100)
                } else {
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(items) { item in
                            Button { open(item) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .bottomTrailing) {
                                        CoverView(item.book, width: 140, height: item.isAudio ? 140 : 206)
                                        if item.isAudio {
                                            Image(systemName: "headphones")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(.black)
                                                .padding(6)
                                                .background(Circle().fill(ShelfKit.Theme.accent))
                                                .padding(8)
                                        }
                                    }
                                    Text(item.book.title)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(ShelfKit.Theme.ink)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    if !item.book.authorLine.isEmpty {
                                        Text(item.book.authorLine)
                                            .font(.system(size: 11))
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
                }
            }
            .padding(.leading, leading).padding(.trailing, 32).padding(.top, 36).padding(.bottom, 48)
        }
    }

    private func open(_ item: ShelfItem) {
        if item.isAudio {
            if !item.tracks.isEmpty {
                books.player.open(item)
                openWindow(id: "books-player")
            } else {
                Task {
                    await books.play(item.book)
                    if books.player.itemID != nil { openWindow(id: "books-player") }
                }
            }
        } else if books.library.localURL(item) != nil {
            openWindow(id: "books-reader", value: item.id)
        } else {
            books.get(item.book)
        }
    }
}

// MARK: - Books Mac Search

private struct BooksMacSearchView: View {
    let leading: CGFloat
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var search = books.search
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Free Books & Audiobooks")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(ShelfKit.Theme.ink)

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(ShelfKit.Theme.ink3)
                    TextField("Search Standard Ebooks, Gutenberg, LibriVox, Internet Archive…", text: $search.query)
                        .textFieldStyle(.plain)
                        .onSubmit { books.search.run() }
                    if !search.query.isEmpty {
                        Button("Search") { books.search.run() }
                            .buttonStyle(.borderedProminent)
                            .tint(ShelfKit.Theme.accent)
                            .foregroundStyle(.black)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShelfKit.Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ShelfKit.Theme.hair))

                if search.isSearching {
                    ProgressView().tint(ShelfKit.Theme.accent).padding(.vertical, 40)
                } else if !search.lastQuery.isEmpty {
                    let list = search.free
                    if list.isEmpty {
                        Text("No free copies found for “\(search.lastQuery)”.")
                            .foregroundStyle(ShelfKit.Theme.ink3)
                            .padding(.top, 20)
                    } else {
                        bookRows(list)
                    }
                } else {
                    if !books.standardNew.isEmpty {
                        Text("Standard Ebooks").font(.title3.weight(.semibold)).foregroundStyle(ShelfKit.Theme.ink)
                        bookRows(Array(books.standardNew.prefix(8)))
                    }
                    if !books.libriVoxPopular.isEmpty {
                        Text("LibriVox Audiobooks").font(.title3.weight(.semibold)).foregroundStyle(ShelfKit.Theme.ink).padding(.top, 8)
                        bookRows(Array(books.libriVoxPopular.prefix(8)))
                    }
                }
            }
            .padding(.leading, leading).padding(.trailing, 32).padding(.top, 36).padding(.bottom, 48)
        }
    }

    private func bookRows(_ list: [Book]) -> some View {
        VStack(spacing: 10) {
            ForEach(list) { book in
                let item = books.library.item(book.id)
                let dlState = books.downloads.state(book.id)
                let isLocal = item.flatMap { books.library.localURL($0) } != nil
                HStack(spacing: 14) {
                    CoverView(book, width: 44, height: book.mediaType == .audiobook ? 44 : 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(book.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(ShelfKit.Theme.ink).lineLimit(1)
                        Text(book.authorLine).font(.system(size: 12)).foregroundStyle(ShelfKit.Theme.ink3).lineLimit(1)
                        Text(book.mediaType == .audiobook ? "Audiobook" : "Ebook").font(.caption2.weight(.semibold)).foregroundStyle(ShelfKit.Theme.accent)
                    }
                    Spacer()
                    if case .downloading(let progress, _, _) = dlState {
                        ProgressView(value: progress).frame(width: 60).tint(ShelfKit.Theme.accent)
                    } else if case .queued = dlState {
                        ProgressView().controlSize(.small).tint(ShelfKit.Theme.accent)
                    } else if book.mediaType == .audiobook {
                        Button("Listen") {
                            Task {
                                await books.play(book)
                                if books.player.itemID != nil { openWindow(id: "books-player") }
                            }
                        }
                        .buttonStyle(.borderedProminent).tint(ShelfKit.Theme.accent).foregroundStyle(.black)
                    } else if isLocal, let item {
                        Button("Read") { openWindow(id: "books-reader", value: item.id) }
                            .buttonStyle(.borderedProminent).tint(ShelfKit.Theme.accent).foregroundStyle(.black)
                    } else {
                        Button("Get") { books.get(book) }
                            .buttonStyle(.bordered).tint(ShelfKit.Theme.accent)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShelfKit.Theme.surface))
            }
        }
    }
}

// MARK: - Sidebar Mini Player & Mac Windows (Reader + Player)

private struct BooksMacSidebarPlayer: View {
    @Environment(ShelfKit.AppModel.self) private var books
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let p = books.player
        HStack(spacing: 8) {
            if let item = p.item { CoverView(item.book, width: 32, height: 32) }
            VStack(alignment: .leading, spacing: 1) {
                Text(p.item?.book.title ?? "").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(p.track?.title ?? "").font(.system(size: 10)).foregroundStyle(ShelfKit.Theme.ink3).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { p.toggle() } label: {
                Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 14)).frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShelfKit.Theme.surface2))
        .contentShape(Rectangle())
        .onTapGesture { openWindow(id: "books-player") }
    }
}

struct BooksMacReaderWindow: View {
    @Environment(ShelfKit.AppModel.self) private var books
    let itemID: String
    @State private var epub: EpubReaderModel?
    @State private var pdf: PDFReaderModel?
    @State private var error: String?
    @State private var showContents = false
    @State private var showSettings = false

    var body: some View {
        Group {
            if let epub {
                epubView(epub)
            } else if let pdf {
                PDFKitView(model: pdf)
            } else if let error {
                Text(error).foregroundStyle(ShelfKit.Theme.ink2).padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(ShelfKit.Theme.canvas)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(ShelfKit.Theme.canvas)
            }
        }
        .frame(minWidth: 760, minHeight: 560)
        .navigationTitle(books.library.item(itemID)?.book.title ?? "Book Reader")
        .task { await open() }
    }

    private func epubView(_ model: EpubReaderModel) -> some View {
        @Bindable var m = model
        let bg = Color(hex: m.settings.theme.background), fg = Color(hex: m.settings.theme.text)
        return VStack(spacing: 0) {
            HStack {
                Button { showContents.toggle() } label: { Image(systemName: "list.bullet") }
                    .popover(isPresented: $showContents) {
                        List { ContentsRows(model: m, tab: .contents) { showContents = false } }
                            .frame(width: 280, height: 380)
                    }
                Spacer()
                Text(m.item?.book.title ?? "").font(.headline).foregroundStyle(fg.opacity(0.8)).lineLimit(1)
                Spacer()
                Button { showSettings.toggle() } label: { Image(systemName: "textformat.size") }
                    .popover(isPresented: $showSettings) {
                        VStack(spacing: 16) {
                            TextSizeStepper(size: $m.settings.fontSize)
                            ThemeGrid(theme: $m.settings.theme)
                        }
                        .padding(16).frame(width: 280)
                    }
                Button { m.toggleBookmark() } label: {
                    Image(systemName: m.isBookmarked ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(m.isBookmarked ? ShelfKit.Theme.accent : fg)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(fg)
            .padding(.horizontal, 16).padding(.vertical, 10)

            EpubWebView(model: m)
                .opacity(m.ready ? 1 : 0.01)

            HStack {
                Button("Previous") { m.previous() }.buttonStyle(.plain)
                Spacer()
                Text("\(Int((m.total * 100).rounded()))%").font(.caption.monospacedDigit())
                Spacer()
                Button("Next") { m.next() }.buttonStyle(.plain)
            }
            .foregroundStyle(fg.opacity(0.75))
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .background(bg)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.rightArrow) { m.next(); return .handled }
        .onKeyPress(.leftArrow) { m.previous(); return .handled }
        .onKeyPress(.space) { m.next(); return .handled }
        .onAppear { m.start() }
    }

    private func open() async {
        guard let item = books.library.item(itemID), let url = books.library.localURL(item) else {
            error = "The file isn't downloaded on this Mac."
            return
        }
        books.library.update(itemID) { $0.lastOpened = .now }
        switch item.format {
        case .pdf?:
            pdf = PDFReaderModel(url: url, itemID: itemID, library: books.library)
        case .epub?, nil:
            do {
                let book = try await EpubBook.openAsync(url, key: itemID)
                epub = EpubReaderModel(book: book, itemID: itemID, library: books.library, defaultLayout: .spread)
            } catch {
                self.error = "This EPUB couldn't be read (\(error.localizedDescription))."
            }
        default:
            error = "\(item.format?.label ?? "This format") isn't supported for reading."
        }
    }
}

struct BooksMacPlayerWindow: View {
    @Environment(ShelfKit.AppModel.self) private var books
    @State private var scrub: Double?

    var body: some View {
        let p = books.player
        VStack(spacing: 20) {
            if let item = p.item {
                PlayerArtCard(item.book, size: 220)
                VStack(spacing: 4) {
                    Text(item.book.title).font(.headline).foregroundStyle(.white).lineLimit(2)
                    Text(p.track?.title ?? item.book.authorLine).font(.subheadline).foregroundStyle(ShelfKit.Theme.ink3).lineLimit(1)
                }
                Scrubber(
                    value: Binding(get: { scrub ?? p.time }, set: { scrub = $0 }),
                    duration: max(p.trackDuration, p.track?.duration ?? 1)
                ) { t in
                    scrub = nil
                    p.seek(to: t)
                }
                TransportRow(player: p, big: true)
                HStack(spacing: 20) {
                    Picker("Speed", selection: Binding(get: { p.rate }, set: { p.rate = $0 })) {
                        ForEach([Float(0.75), 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { r in
                            Text("\(r, specifier: "%.2g")×").tag(r)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 80)
                }
            } else {
                Text("Nothing playing").foregroundStyle(ShelfKit.Theme.ink3)
            }
        }
        .padding(24)
        .frame(width: 360, height: 480)
        .background(ShelfKit.Theme.canvas)
    }
}
