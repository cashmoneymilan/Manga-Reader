import SwiftUI
import UIKit
import MangaCore
import MangaKit

/// Section heading with an optional trailing link ("See All").
struct SectionHeader: View {
    @Environment(\.sectionAccent) private var accent
    let title: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Theme.Font.section).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Spacer()
            if let action, let onAction {
                Button(action, action: onAction)
                    .font(Theme.Font.body)
                    .foregroundStyle(accent)
                    .frame(minHeight: 44)
            }
        }
        .sidePadding(20)
        .frame(minHeight: 28)
    }
}

/// 40 pt round frosted button (reader controls), with a 44 pt tap area.
struct RoundButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { RoundIcon(icon: icon) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }
}

struct RoundIcon: View {
    let icon: String
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(width: 40, height: 40)
            .background(Circle().fill(.ultraThinMaterial))
            .background(Circle().fill(Color(red: 40/255, green: 42/255, blue: 48/255).opacity(0.5)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

/// Cover tile for horizontal rows and grids: cover, title, one meta line.
struct CoverTile: View {
    let title: String
    let cover: URL?
    var meta: String? = nil
    var badge: Int = 0
    var width: TileWidth = .row
    var zoomID: String? = nil
    @Environment(\.wideLayout) private var wide

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverView(cover, badge: badge)
                .zoomSource(zoomID)
            Text(title)
                .font(Theme.Font.bodyStrong)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .padding(.top, 8)
            if let meta, !meta.isEmpty {
                Text(meta).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1)
            }
        }
        .frame(width: width.points(wide: wide))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(badge > 0 ? "\(badge) new" : "")
    }
}

/// Grey tile while a row loads.
struct SkeletonTile: View {
    var width: TileWidth = .row
    @Environment(\.wideLayout) private var wide
    var body: some View {
        let w = width.points(wide: wide)
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: Theme.coverRadius, style: .continuous).fill(Theme.surface).aspectRatio(2/3, contentMode: .fit)
            if let w {
                RoundedRectangle(cornerRadius: 6).fill(Theme.surface2).frame(width: w * 0.8, height: 12)
            } else {
                RoundedRectangle(cornerRadius: 6).fill(Theme.surface2).frame(height: 12).padding(.trailing, 24)
            }
        }
        .frame(width: w)
        .shimmer()
        .accessibilityHidden(true)
    }
}

/// A slow light sweep over loading placeholders.
private struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, .white.opacity(0.06), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.6)
                            .offset(x: phase * g.size.width * 1.6)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

extension View {
    func shimmer() -> some View { modifier(Shimmer()) }

    /// Card look shared by Home cards: continuous corners, hairline edge, soft drop shadow.
    func cardChrome(radius: CGFloat = Theme.cardRadius) -> some View {
        self
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.hair2, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
    }
}

/// Centered message for empty and error states.
struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil
    @Environment(\.wideLayout) private var wide

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 36, weight: .light)).foregroundStyle(Theme.ink3)
                .padding(.bottom, 4)
            Text(title).font(Theme.Font.section).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
            Text(message).font(Theme.Font.body).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
                .frame(maxWidth: wide ? 440 : nil)
            if let action, let onAction {
                Button(action, action: onAction)
                    .buttonStyle(PillButtonStyle(primary: true))
                    .padding(.top, 8)
            }
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
    }
}

/// Rounded pill button (accent or grey).
struct PillButtonStyle: ButtonStyle {
    @Environment(\.sectionAccent) private var accent
    var primary = false
    var height: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Font.bodyStrong)
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(minHeight: height)
            .background(Capsule().fill(primary ? accent.opacity(configuration.isPressed ? 0.8 : 1) : Theme.surface3))
            .opacity(configuration.isPressed && !primary ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// Presses cards down slightly, like the system's own cards.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// Page dots under a paged row; the current one stretches into a pill.
struct PageDots: View {
    let count: Int
    let current: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == current ? Theme.ink : Theme.ink3.opacity(0.45))
                    .frame(width: i == current ? 18 : 6, height: 6)
            }
        }
        .animation(.snappy(duration: 0.25), value: current)
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

/// Frosted banner for one-off notices ("Added 152 series from your saved list").
struct Banner: View {
    let icon: String
    let text: String
    let onClose: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.accent)
            Text(text).font(Theme.Font.bodyStrong).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.ultraThinMaterial))
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface2.opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hair2, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
        .padding(.horizontal, 16)
        .onTapGesture(perform: onClose)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityHint("Tap to dismiss")
    }
}

// MARK: - Haptics

@MainActor enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}

// MARK: - Cover context menu

/// Long-press menu shared by every cover: Follow, Mark All as Read, Download Next 5, Remove from Continue Reading.
private struct SeriesMenu: ViewModifier {
    let series: SeriesMatch
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        content.contextMenu {
            let followed = app.library.isFollowed(series.id)
            Button(followed ? "Unfollow" : "Follow", systemImage: followed ? "minus.circle" : "plus.circle") {
                Actions.toggleFollow(series, app: app)
            }
            Button("Mark All as Read", systemImage: "checkmark.circle") {
                Task {
                    let list = await app.chapters(for: series)
                    guard !list.chapters.isEmpty else { return }
                    app.library.setRead(list.chapters.map(\.id), in: list.series, read: true)
                    Haptics.success()
                }
            }
            Button("Download Next 5", systemImage: "arrow.down.circle") {
                Haptics.tap()
                Task { await app.downloadNext(5, of: series) }
            }
            Button("Download Unread", systemImage: "square.stack.3d.down.right") {
                Haptics.tap()
                Task { await app.downloadUnread(of: series) }
            }
            let savedCount = app.downloads.downloadedCount(for: series.id)
            if savedCount > 0 {
                Button("Delete Downloads (\(savedCount))", systemImage: "trash", role: .destructive) {
                    app.downloads.deleteAll(series: series.id)
                }
            }
            if app.library.entry(series.id)?.progress != nil {
                Button("Remove from Continue Reading", systemImage: "eye.slash", role: .destructive) {
                    withAnimation(.snappy) { app.library.removeProgress(series.id) }
                }
            }
        }
    }
}

extension View {
    func seriesMenu(_ series: SeriesMatch) -> some View { modifier(SeriesMenu(series: series)) }
}

@MainActor enum Actions {
    /// Follows right away; a series known from only one source is then widened to every source,
    /// so update checks and fallbacks can use them all.
    static func toggleFollow(_ series: SeriesMatch, app: AppModel) {
        let on = !app.library.isFollowed(series.id)
        app.library.follow(series, on)
        Haptics.success()
        guard on, series.sources.count < 2 else { return }
        Task {
            let full = await app.expand(series)
            if full.sources.count > series.sources.count, app.library.isFollowed(series.id) { app.library.follow(full) }
        }
    }

    static func downloadNext(_ n: Int, of series: SeriesMatch, app: AppModel) async {
        let list = await app.chapters(for: series)
        guard let next = app.nextChapter(in: list),
              let i = list.chapters.firstIndex(where: { $0.id == next.chapter.id }) else { return }
        app.downloads.enqueue(list.series, Array(list.chapters[i..<min(i + n, list.chapters.count)]))
    }
}

// MARK: - Text

/// The amber "a source didn't answer" text for a list of failures.
@MainActor func sourceFailureText(_ failures: [SourceFailure], total: Int, app: AppModel) -> String {
    let names = failures.map { app.sourceName($0.sourceID) }
    let who = names.count <= 2 ? names.joined(separator: " and ") : "\(names.count) sources"
    let when = failures.allSatisfy(\.isTimeout) ? " in time" : ""
    let answered = max(total - failures.count, 0)
    return "\(who) didn't answer\(when). Showing \(answered) of \(total) sources."
}

extension ReadingProgress {
    var chapterLabel: String { chapterNumber.map { "Chapter \(MergedChapter.format($0))" } ?? chapterTitle }
    /// "Chapter 205, Page 12 of 31"
    var placeLabel: String {
        if isFinished { return "\(chapterLabel), finished" }
        return pageCount > 0 ? "\(chapterLabel), \(positionLabel)" : chapterLabel
    }
}

enum Formatters {
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        return f
    }()

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    /// "Today", "Yesterday", "3 days ago", or a date.
    static func short(_ date: Date?) -> String {
        guard let date else { return "" }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: .now)).day ?? 0
        if days < 7 { return "\(days) days ago" }
        return day.string(from: date)
    }

    /// "12 min ago", "3 hr ago", "2 days ago".
    static func ago(_ date: Date?) -> String {
        guard let date else { return "" }
        let s = Date.now.timeIntervalSince(date)
        if s < 60 { return "Just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) hr ago" }
        let d = Int(s / 86400)
        return d == 1 ? "Yesterday" : (d < 7 ? "\(d) days ago" : day.string(from: date))
    }
}

extension LatestRelease {
    /// The series this release belongs to, as the library knows it if followed (more sources).
    @MainActor func series(in app: AppModel) -> SeriesMatch {
        let id = Aggregator.normalize(manga.title)
        return app.library.entry(id)?.series ?? SeriesMatch(id: id, title: manga.title, sources: [manga])
    }
}

// MARK: - Files Export (iOS / iPadOS)

@MainActor enum PhoneExport {
    private static func stagingDirectory() -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MangaExport-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func exportOne(_ seriesID: String, from store: DownloadStore) {
        guard let stage = stagingDirectory(),
              let folder = try? store.exportSeries(seriesID, to: stage) else { return }
        presentExporter(for: [folder])
    }

    static func exportSeries(_ seriesIDs: [String], subfolder: String, from store: DownloadStore) {
        guard let stage = stagingDirectory(),
              let folder = try? store.exportSeries(seriesIDs, subfolder: subfolder, to: stage) else { return }
        presentExporter(for: [folder])
    }

    static func exportAll(from store: DownloadStore, name: String = "Manga Downloads") {
        let ids = store.bySeries.map(\.seriesID)
        guard !ids.isEmpty else { return }
        exportSeries(ids, subfolder: name, from: store)
    }

    private static func presentExporter(for urls: [URL]) {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.shouldShowFileExtensions = true
        top.present(picker, animated: true)
    }
}
