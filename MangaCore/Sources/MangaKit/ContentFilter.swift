import Foundation
import Observation
import MangaCore

@MainActor @Observable
public final class ContentFilter {
    public private(set) var blockedTags: [String] = []
    public private(set) var disabledSources: Set<SourceID> = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let tagsKey: String
    @ObservationIgnored private let sourcesKey: String

    public init(prefix: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.tagsKey = "\(prefix)blockedTags"
        self.sourcesKey = "\(prefix)disabledSources"
        self.blockedTags = defaults.stringArray(forKey: tagsKey) ?? []
        self.disabledSources = Set((defaults.stringArray(forKey: sourcesKey) ?? []).map(SourceID.init(rawValue:)))
    }

    public func addBlockedTag(_ raw: String) {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, !blockedTags.contains(clean) else { return }
        blockedTags.append(clean)
        blockedTags.sort()
        defaults.set(blockedTags, forKey: tagsKey)
    }

    public func removeBlockedTag(_ tag: String) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        blockedTags.removeAll { $0 == clean }
        defaults.set(blockedTags, forKey: tagsKey)
    }

    public func isBlocked(_ tag: String) -> Bool {
        blockedTags.contains(tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public func hasBlockedTag(in tags: [String]) -> Bool {
        guard !blockedTags.isEmpty else { return false }
        let blocked = Set(blockedTags)
        return tags.contains { blocked.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
    }

    public func hasBlockedTag(in details: [MangaDetails]) -> Bool {
        guard !blockedTags.isEmpty else { return false }
        for d in details {
            if hasBlockedTag(in: d.genres) { return true }
            if let credits = d.credits, hasBlockedTag(in: credits.map(\.name)) { return true }
        }
        return false
    }

    public func isSourceEnabled(_ id: SourceID) -> Bool {
        !disabledSources.contains(id)
    }

    /// Toggles a source on/off. Refuses to switch off the last remaining enabled source.
    @discardableResult
    public func setSource(_ id: SourceID, enabled: Bool, among allSources: [SourceID]) -> Bool {
        if enabled {
            disabledSources.remove(id)
            saveSources()
            return true
        }
        let currentlyEnabled = allSources.filter { !disabledSources.contains($0) }
        guard currentlyEnabled.count > 1 || !currentlyEnabled.contains(id) else { return false }
        disabledSources.insert(id)
        saveSources()
        return true
    }

    public func canDisable(_ id: SourceID, among allSources: [SourceID]) -> Bool {
        if disabledSources.contains(id) { return true }
        return allSources.filter { !disabledSources.contains($0) }.count > 1
    }

    public func clear() {
        blockedTags = []
        disabledSources = []
        defaults.removeObject(forKey: tagsKey)
        defaults.removeObject(forKey: sourcesKey)
    }

    private func saveSources() {
        defaults.set(disabledSources.map(\.rawValue).sorted(), forKey: sourcesKey)
    }

    /// Autocomplete suggestions while typing a tag name.
    public func suggestions(for query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool = Self.mainGenres
        let available = pool.filter { !blockedTags.contains($0) }
        if q.isEmpty { return Array(available.prefix(12)) }
        let starts = available.filter { $0.hasPrefix(q) }
        let contains = available.filter { !$0.hasPrefix(q) && $0.contains(q) }
        return Array((starts + contains).prefix(12))
    }

    public static let mainGenres: [String] = [
        "action", "adventure", "comedy", "drama", "ecchi", "fantasy", "horror",
        "mecha", "mystery", "psychological", "romance", "sci-fi", "slice of life",
        "sports", "supernatural", "thriller", "isekai", "harem", "boys' love", "girls' love",
    ]
}
