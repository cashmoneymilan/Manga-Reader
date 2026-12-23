import Foundation
import SwiftUI
import CryptoKit
import os
import MangaCore
#if canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#else
import AppKit
public typealias PlatformImage = NSImage
#endif

/// Thread-safe NSCache wrapper so views can synchronously grab already-decoded page images on frame 0
/// without flashing a loading spinner for one frame before an async `.task` completes.
private final class ImageMemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSURL, PlatformImage>()

    init() {
        #if canImport(UIKit)
        cache.countLimit = 220
        cache.totalCostLimit = 220 * 1024 * 1024
        #else
        cache.countLimit = 400
        cache.totalCostLimit = 512 * 1024 * 1024
        #endif
    }

    func image(for url: URL) -> PlatformImage? {
        cache.object(forKey: url as NSURL)
    }

    func set(_ image: PlatformImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL, cost: Self.estimatedCost(of: image))
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private static func estimatedCost(of image: PlatformImage) -> Int {
        #if canImport(UIKit)
        if let cg = image.cgImage { return max(cg.bytesPerRow * cg.height, 1) }
        return max(Int(image.size.width * image.scale * image.size.height * image.scale * 4), 1)
        #else
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(cg.bytesPerRow * cg.height, 1)
        }
        return max(Int(image.size.width * image.size.height * 4), 1)
        #endif
    }
}

/// Loads cover and page images with the headers each source needs (MangaPill and MangaTown
/// refuse images without a Referer). Memory cache + disk cache in Caches/Manga/images.
public actor ImageLoader {
    /// The app's loader (Caches/Manga/images).
    public static let main = ImageLoader()
    public static var shared: ImageLoader { main }

    private let session: URLSession
    private nonisolated let memory = ImageMemoryCache()
    private let diskDir: URL
    private var inFlight: [URL: Task<Data, Error>] = [:]
    private var decoding: [URL: Task<PlatformImage, Error>] = [:]

    /// `directory` nil = Caches/Manga/images.
    public init(directory: URL? = nil) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 16
        session = URLSession(configuration: config)
        diskDir = directory ?? Self.cachesRoot.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    /// Caches/Manga.
    public nonisolated static var cachesRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Manga", isDirectory: true)
    }

    public func clearMemory() { memory.removeAll() }

    public static func defaultHeaders(for url: URL) -> [String: String] {
        let host = url.host() ?? ""
        if host.contains("readdetectiveconan") || host.contains("mangapill") { return ["Referer": "https://mangapill.com/"] }
        if host.contains("mangahere") || host.contains("mangatown") || host.contains("mfcdn") { return ["Referer": "https://www.mangatown.com/"] }
        if host.contains("mangakatana") { return ["Referer": "https://mangakatana.com/"] }
        return [:]
    }

    public nonisolated func cachedImageSync(_ url: URL) -> PlatformImage? { memory.image(for: url) }

    public func cachedImage(_ url: URL) -> PlatformImage? { memory.image(for: url) }

    func warm(_ page: Page) async throws {
        _ = try await image(page.imageURL, headers: page.headers)
    }

    /// Start just the first screen's artwork before other shelves compete for bandwidth.
    /// Uses this library's existing memory, disk and in-flight caches.
    public func primeArtwork(_ urls: [URL?]) async {
        var seen = Set<URL>()
        let first = urls.compactMap { $0 }.filter { seen.insert($0).inserted }.prefix(4)
        await withTaskGroup(of: Void.self) { group in
            for url in first where memory.image(for: url) == nil {
                group.addTask(priority: .userInitiated) { [self] in
                    guard !Task.isCancelled else { return }
                    _ = try? await image(url)
                }
            }
        }
    }

    public func image(_ url: URL, headers: [String: String]? = nil) async throws -> PlatformImage {
        if let img = memory.image(for: url) { return img }
        // A visible card may join a prefetch while the bytes are still arriving.
        if let task = decoding[url] { return try await task.value }
        let task = Task { try await self.decode(url, headers: headers) }
        decoding[url] = task
        defer { decoding[url] = nil }
        return try await task.value
    }

    private func decode(_ url: URL, headers: [String: String]?) async throws -> PlatformImage {
        let data = try await data(url, headers: headers)
        guard let decoded = PlatformImage(data: data) else { throw URLError(.cannotDecodeContentData) }
        #if canImport(UIKit)
        let img = await decoded.byPreparingForDisplay() ?? decoded
        #else
        let img = decoded
        #endif
        memory.set(img, for: url)
        return img
    }

    /// Raw bytes (used by downloads too). Local file URLs are read directly.
    public func data(_ url: URL, headers: [String: String]? = nil) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        let file = diskDir.appendingPathComponent(Self.key(url))
        if let data = try? Data(contentsOf: file) { return data }
        if let task = inFlight[url] { return try await task.value }
        let baseHeaders = headers ?? Self.defaultHeaders(for: url)
        let session = self.session
        let task = Task<Data, Error> {
            let request = Self.request(url, headers: baseHeaders)
            var lastError: Error = URLError(.unknown)
            for attempt in 0..<3 {
                do {
                    let (data, response) = try await session.data(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                    guard (200..<300).contains(status) else { throw SourceError.http(status) }
                    return data
                } catch {
                    lastError = error
                    if case SourceError.http(let s) = error, s == 403 || s == 404 { break }
                    try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
                }
            }
            // MangaDex@Home nodes are volunteer servers that sometimes 404 or time out;
            // the same file is always on MangaDex's own server.
            if url.host()?.hasSuffix("mangadex.network") == true,
               var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                comps.host = "uploads.mangadex.org"
                comps.port = nil
                if let path = comps.path.range(of: "/data") { comps.path = String(comps.path[path.lowerBound...]) }
                if let fallback = comps.url {
                    let (data, response) = try await session.data(for: Self.request(fallback, headers: [:]))
                    if let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) { return data }
                }
            }
            throw lastError
        }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        let data = try await task.value
        try? data.write(to: file, options: .atomic)
        return data
    }

    public func clearDiskCache() {
        try? FileManager.default.removeItem(at: diskDir)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        memory.removeAll()
    }

    static func request(_ url: URL, headers: [String: String]) -> URLRequest {
        var r = URLRequest(url: url)
        // MangaDex's cover host turns away browser User-Agents, like its API (MangaDexSource.apiHeaders).
        let mangaDex = url.host?.hasSuffix("mangadex.org") == true
        r.setValue(mangaDex ? MangaDexSource.apiHeaders["User-Agent"] : URLSessionHTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("image/avif,image/webp,image/png,image/jpeg,*/*;q=0.8", forHTTPHeaderField: "Accept")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    static func key(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

private struct ImageLoaderKey: EnvironmentKey {
    static let defaultValue: ImageLoader? = nil
}

public extension EnvironmentValues {
    /// The loader views use (set at the app root; falls back to `ImageLoader.shared`).
    var imageLoader: ImageLoader? {
        get { self[ImageLoaderKey.self] }
        set { self[ImageLoaderKey.self] = newValue }
    }
}

/// Async image that sends source headers. Shows a quiet placeholder while loading and on failure.
public struct RemoteImage: View {
    let url: URL?
    let headers: [String: String]?
    let contentMode: ContentMode
    private struct Request: Hashable {
        let url: URL?
        let loader: ObjectIdentifier
    }
    @State private var result: (key: Request, image: PlatformImage?)?
    @Environment(\.imageLoader) private var sectionLoader

    public init(_ url: URL?, headers: [String: String]? = nil, contentMode: ContentMode = .fill) {
        self.url = url; self.headers = headers; self.contentMode = contentMode
    }

    public var body: some View {
        let loader = sectionLoader ?? ImageLoader.shared
        let key = Request(url: url, loader: ObjectIdentifier(loader))
        let current = result?.key == key ? result?.image : nil
        let ready = current ?? url.flatMap { loader.cachedImageSync($0) }
        ZStack {
            if let ready {
                Image(platformImage: ready).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Theme.surface2)
                if url == nil || result?.key == key { Image(systemName: "photo").foregroundStyle(Theme.ink3) }
            }
        }
        .task(id: key) {
            guard let url else { result = nil; return }
            if let ready { result = (key, ready); return }
            result = nil
            let fetched = try? await loader.image(url, headers: headers)
            guard !Task.isCancelled else { return }
            result = (key, fetched)
        }
    }
}
