import SwiftUI
import AppKit
import MangaCore
import MangaKit

struct SettingsView: View {

    var body: some View {
        Group {
                MainMacSettingsForm()
        }
        .frame(width: 500)
        .preferredColorScheme(.dark)
    }
}

private struct MainMacSettingsForm: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            ContentFilterSettingsSection(app: app)
            DownloadsSettingsSection(downloads: app.downloads)
            MacAppIconSettingsSection()
        }
        .formStyle(.grouped)
        .frame(minHeight: 460)
    }
}

struct ContentFilterSettingsSection: View {
    let app: AppModel
    @State private var tagInput = ""

    private var filter: ContentFilter { app.contentFilter }
    private var allSourceIDs: [SourceID] { app.aggregator.sources.map(\.id) }

    var body: some View {
        SwiftUI.Section("Content") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Blocked Tags").font(Theme.Font.bodyStrong)
                HStack(spacing: 8) {
                    TextField("Add tag to hide…", text: $tagInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addTyped() }
                    Button("Add") { addTyped() }
                        .disabled(tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                let suggestions = filter.suggestions(for: tagInput)
                if !tagInput.trimmingCharacters(in: .whitespaces).isEmpty && !suggestions.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(suggestions.prefix(8), id: \.self) { s in
                            Button("+ \(s)") {
                                filter.addBlockedTag(s)
                                tagInput = ""
                            }
                            .buttonStyle(.plain)
                            .font(Theme.Font.meta)
                            .foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(Capsule().fill(Theme.surface2))
                        }
                    }
                }
                if !filter.blockedTags.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(filter.blockedTags, id: \.self) { tag in
                            HStack(spacing: 4) {
                                Text(tag)
                                Button { filter.removeBlockedTag(tag) } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                }
                                .buttonStyle(.plain)
                            }
                            .font(Theme.Font.meta)
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(Capsule().fill(Theme.red.opacity(0.22)))
                        }
                    }
                    .padding(.top, 2)
                } else {
                    Text("No blocked tags.").font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("Sources").font(Theme.Font.bodyStrong)
                ForEach(app.sourceNames, id: \.id) { s in
                    Toggle(s.name, isOn: Binding(
                        get: { filter.isSourceEnabled(s.id) },
                        set: { filter.setSource(s.id, enabled: $0, among: allSourceIDs) }
                    ))
                    .disabled(filter.isSourceEnabled(s.id) && !filter.canDisable(s.id, among: allSourceIDs))
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func addTyped() {
        let t = tagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        filter.addBlockedTag(t)
        tagInput = ""
    }
}

/// Offline downloads storage and cleanup.
struct DownloadsSettingsSection: View {
    let downloads: DownloadStore
    @State private var confirmDelete = false

    var body: some View {
        let count = downloads.saved.count
        SwiftUI.Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Offline Downloads")
                    Text(count == 0
                         ? "No chapters saved on this Mac"
                         : "\(count == 1 ? "1 chapter" : "\(count) chapters") · \(Fmt.bytes(downloads.totalBytes))")
                        .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
                }
                Spacer(minLength: 12)
                if downloads.activeCount > 0 {
                    Button("Cancel (\(downloads.activeCount))") { downloads.cancelAll() }
                }
                if count > 0 {
                    Button("Delete All", role: .destructive) { confirmDelete = true }
                }
            }
        } footer: {
            Text("Downloaded chapters and their covers stay on this Mac so you can read without a connection.")
                .font(Theme.Font.meta).foregroundStyle(Theme.ink3)
        }
        .confirmationDialog("Delete all downloaded chapters?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(count == 1 ? "1 Chapter" : "All \(count) Chapters")", role: .destructive) {
                downloads.deleteAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Frees \(Fmt.bytes(downloads.totalBytes)) on this Mac. Your library and reading progress are kept.")
        }
    }
}

/// Dock icon choice for Manga on Mac (M Dark, M Light, Panels Dark, Panels Light).
enum MacAppIcon: String, CaseIterable, Identifiable {
    case mDark = "MacIconMDark"
    case mLight = "MacIconMLight"
    case panelsDark = "MacIconPanelsDark"
    case panelsLight = "MacIconPanelsLight"

    static let defaultsKey = "macAppIcon"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .mDark: "M Dark"
        case .mLight: "M Light"
        case .panelsDark: "Panels Dark"
        case .panelsLight: "Panels Light"
        }
    }

    @MainActor static var current: MacAppIcon {
        get { MacAppIcon(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .mDark }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            apply(newValue)
        }
    }

    @MainActor static func applySaved() { apply(current) }

    @MainActor static func apply(_ icon: MacAppIcon) {
        if let img = NSImage(named: icon.rawValue) {
            NSApp.applicationIconImage = img
        }
    }
}

struct MacAppIconSettingsSection: View {
    @State private var selected: MacAppIcon = MacAppIcon.current

    var body: some View {
        SwiftUI.Section("App Icon") {
            HStack(spacing: 16) {
                ForEach(MacAppIcon.allCases) { icon in
                    let on = selected == icon
                    Button {
                        selected = icon
                        MacAppIcon.current = icon
                    } label: {
                        VStack(spacing: 6) {
                            Image(icon.rawValue).resizable().interpolation(.high)
                                .frame(width: 56, height: 56)
                                .padding(3)
                                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .strokeBorder(on ? Theme.accent : .clear, lineWidth: 2))
                            Text(icon.label).font(Theme.Font.meta).foregroundStyle(on ? Theme.ink : Theme.ink3)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
    }
}
