import Foundation
import ShelfCore

/// Keeps progress, Want to Read, Finished, collections, bookmarks and highlights in step between the Mac and the
/// iPhone through iCloud key-value storage. One key per book ("b:<id>"), plus "collections". Files never sync.
@MainActor
public final class LibrarySync {
    private let store = NSUbiquitousKeyValueStore.default
    private weak var library: LibraryStore?
    private var pending = Set<String>()
    private var flushTask: Task<Void, Never>?
    public private(set) var lastSync: Date?

    public init(library: LibraryStore) {
        self.library = library
        library.onUserChange = { [weak self] ids in self?.queue(ids) }
        library.onCollectionsChange = { [weak self] in self?.pushCollections() }
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: store, queue: .main) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            MainActor.assumeIsolated { self?.pull(keys: keys) }
        }
        store.synchronize()
        pull(keys: nil)
        queue(Array(library.items.keys))
    }

    /// Small copy for iCloud: no description/subjects, local cover paths dropped, highlights capped.
    nonisolated static func slim(_ item: ShelfItem) -> ShelfItem {
        var e = item
        e.file = nil
        e.book.summary = e.book.summary.map { String($0.prefix(600)) }
        e.book.subjects = Array(e.book.subjects.prefix(3))
        if e.book.coverURL?.isFileURL == true { e.book.coverURL = nil }
        e.highlights = Array(e.highlights.suffix(150))
        return e
    }

    private func queue(_ ids: [String]) {
        pending.formUnion(ids)
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.flush()
        }
    }

    private func flush() {
        guard let library else { return }
        for id in pending {
            if let item = library.item(id), let data = try? JSONEncoder.shelf.encode(Self.slim(item)) {
                store.set(data, forKey: "books.b:" + id)
            } else {
                store.removeObject(forKey: "books.b:" + id)
            }
        }
        pending.removeAll()
        store.synchronize()
        lastSync = .now
    }

    private func pushCollections() {
        guard let library else { return }
        store.set(library.collections, forKey: "books.collections")
        store.synchronize()
    }

    private func pull(keys: [String]?) {
        guard let library else { return }
        let all = keys ?? Array(store.dictionaryRepresentation.keys)
        var remote: [ShelfItem] = []
        var removed: [String] = []
        for key in all where key.hasPrefix("books.b:") {
            if let data = store.data(forKey: key), let item = try? JSONDecoder.shelf.decode(ShelfItem.self, from: data) {
                remote.append(item)
            } else if keys != nil {
                removed.append(String(key.dropFirst(8)))
            }
        }
        if !remote.isEmpty || !removed.isEmpty { library.merge(remote: remote, removed: removed); lastSync = .now }
        if all.contains("books.collections"), let names = store.array(forKey: "books.collections") as? [String] { library.mergeCollections(names) }
    }
}
