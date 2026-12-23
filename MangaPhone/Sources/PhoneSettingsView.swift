import SwiftUI
import MangaCore
import MangaKit

struct PhoneSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            Group {
                    MainPhoneSettingsList(dismissSheet: { dismiss() })
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .presentationDetents([.large])
    }
}

private struct MainPhoneSettingsList: View {
    @Environment(AppModel.self) private var app
    let dismissSheet: () -> Void

    var body: some View {
        Form {
            PhoneContentFilterSection(app: app)
            DownloadsSettingsSection(downloads: app.downloads)
            AppIconSettingsSection()
        }
    }
}

struct PhoneContentFilterSection: View {
    let app: AppModel

    var body: some View {
        let enabledCount = app.aggregator.sources.filter { app.contentFilter.isSourceEnabled($0.id) }.count
        Section("Content") {
            NavigationLink {
                PhoneBlockedTagsView(filter: app.contentFilter)
            } label: {
                HStack {
                    Label("Blocked Tags", systemImage: "eye.slash")
                    Spacer()
                    Text(app.contentFilter.blockedTags.isEmpty ? "None" : "\(app.contentFilter.blockedTags.count)")
                        .foregroundStyle(Theme.ink3)
                }
            }
            NavigationLink {
                PhoneSourcesFilterView(app: app)
            } label: {
                HStack {
                    Label("Sources", systemImage: "square.stack.3d.up")
                    Spacer()
                    Text("\(enabledCount) of \(app.aggregator.sources.count)")
                        .foregroundStyle(Theme.ink3)
                }
            }
        }
    }
}

private struct PhoneBlockedTagsView: View {
    let filter: ContentFilter
    @State private var input = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Add tag to block…", text: $input)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { addTyped() }
                    Button("Add") { addTyped() }
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                let suggestions = filter.suggestions(for: input)
                if !suggestions.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(suggestions.prefix(10), id: \.self) { s in
                                Button("+ \(s)") {
                                    Haptics.tap()
                                    filter.addBlockedTag(s)
                                    input = ""
                                }
                                .font(Theme.Font.meta.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                                .padding(.horizontal, 10).frame(height: 28)
                                .background(Capsule().fill(Theme.surface2))
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .scrollIndicators(.hidden)
                }
            } footer: {
                     Text("Blocked genres are hidden from Home recommendations and genre lists.")
            }

            Section("Blocked (\(filter.blockedTags.count))") {
                if filter.blockedTags.isEmpty {
                    Text("No blocked tags yet.").foregroundStyle(Theme.ink3)
                } else {
                    ForEach(filter.blockedTags, id: \.self) { tag in
                        Text(tag)
                    }
                    .onDelete { offsets in
                        for i in offsets { filter.removeBlockedTag(filter.blockedTags[i]) }
                    }
                }
            }
        }
        .navigationTitle("Blocked Tags")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func addTyped() {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        filter.addBlockedTag(t)
        input = ""
    }
}

private struct PhoneSourcesFilterView: View {
    let app: AppModel
    private var allIDs: [SourceID] { app.aggregator.sources.map(\.id) }

    var body: some View {
        List {
            Section {
                ForEach(app.sourceNames, id: \.id) { s in
                    Toggle(s.name, isOn: Binding(
                        get: { app.contentFilter.isSourceEnabled(s.id) },
                        set: { app.contentFilter.setSource(s.id, enabled: $0, among: allIDs) }
                    ))
                    .disabled(app.contentFilter.isSourceEnabled(s.id) && !app.contentFilter.canDisable(s.id, among: allIDs))
                }
            } footer: {
                Text("Turned-off sites aren't searched or browsed. Series you already follow still open from any site that has them.")
            }
        }
        .navigationTitle("Sources")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings > Downloads: storage used on this device and Delete All Downloads.
struct DownloadsSettingsSection: View {
    @Environment(\.sectionAccent) private var accent
    let downloads: DownloadStore
    @State private var confirmDelete = false

    var body: some View {
        let count = downloads.saved.count
        Section {
            HStack(spacing: 12) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Offline Downloads").foregroundStyle(Theme.ink)
                        Text(count == 0
                             ? "No chapters saved on this device"
                             : "\(count == 1 ? "1 chapter" : "\(count) chapters") · \(Formatters.bytes(downloads.totalBytes))")
                            .font(.subheadline)
                            .foregroundStyle(Theme.ink3)
                    }
                } icon: {
                    Image(systemName: "arrow.down.circle").foregroundStyle(accent)
                }
                Spacer(minLength: 8)
                if downloads.activeCount > 0 {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(minHeight: 44)
            if downloads.activeCount > 0 {
                Button("Cancel Active Downloads (\(downloads.activeCount))") {
                    downloads.cancelAll()
                }
                .frame(minHeight: 44)
            }
            if count > 0 {
                Button("Delete All Downloads", role: .destructive) {
                    confirmDelete = true
                }
                .frame(minHeight: 44)
            }
        } footer: {
            Text("Downloaded chapters and their covers stay on this device so you can read without a connection.")
        }
        .confirmationDialog("Delete all downloaded chapters?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(count == 1 ? "1 Chapter" : "All \(count) Chapters")", role: .destructive) {
                downloads.deleteAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Frees \(Formatters.bytes(downloads.totalBytes)) on this device. Your library and reading progress are kept.")
        }
    }
}

/// Settings > App Icon: switch between Metal M and Metal Panels (auto light/dark or pinned light).
struct AppIconSettingsSection: View {
    private struct Choice: Identifiable { let id: String; let preview: String; let name: String; let altName: String? }
    private let choices = [
        Choice(id: "m", preview: "IconPreviewMDark", name: "M", altName: nil),
        Choice(id: "m-light", preview: "IconPreviewMLight", name: "M Light", altName: "AppIcon-MLight"),
        Choice(id: "panels", preview: "IconPreviewPanelsDark", name: "Panels", altName: "AppIcon-Panels"),
        Choice(id: "panels-light", preview: "IconPreviewPanelsLight", name: "Panels Light", altName: "AppIcon-PanelsLight"),
    ]
    @State private var current: String? = UIApplication.shared.alternateIconName

    var body: some View {
        Section {
            HStack(spacing: 14) {
                ForEach(choices) { c in
                    let selected = current == c.altName
                    Button { choose(c.altName) } label: {
                        VStack(spacing: 6) {
                            Image(c.preview).resizable().interpolation(.high)
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                                .padding(3)
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(selected ? Theme.accent : .clear, lineWidth: 2.5))
                            Text(c.name)
                                .font(.caption)
                                .foregroundStyle(selected ? Theme.ink : Theme.ink3)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(c.name) icon")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
        } header: {
            Text("App Icon")
        } footer: {
            Text("M and Panels follow your Home Screen's Light, Dark and Tinted look. The Light options stay light in any mode.")
        }
    }

    private func choose(_ name: String?) {
        guard UIApplication.shared.supportsAlternateIcons, name != current else { return }
        Haptics.tap()
        current = name
        UIApplication.shared.setAlternateIconName(name) { error in
            if let error { NSLog("Manga: icon change failed: \(error)") }
            Task { @MainActor in current = UIApplication.shared.alternateIconName }
        }
    }
}
