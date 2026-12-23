import Foundation
import SwiftUI
import CryptoKit
import ShelfCore
#if canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#else
import AppKit
public typealias PlatformImage = NSImage
#endif

/// Loads covers. Memory cache + disk cache in Caches/Shelf/images. Copied from Manga
public actor ImageLoader {
    public static let shared = ImageLoader()

    private let session: URLSession
    private let memory = NSCache<NSURL, PlatformImage>()
    private let diskDir: URL
    private var inFlight: [URL: Task<Data, Error>] = [:]

    public init(directory: URL? = nil) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config)
        memory.countLimit = 120
        diskDir = directory ?? Self.cachesRoot.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    /// Caches/Shelf.
    public nonisolated static var cachesRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Shelf", isDirectory: true)
    }

    public func clearMemory() { memory.removeAllObjects() }

    public static func defaultHeaders(for url: URL) -> [String: String] { [:] }

    public func cachedImage(_ url: URL) -> PlatformImage? { memory.object(forKey: url as NSURL) }

    public func image(_ url: URL, headers: [String: String]? = nil) async throws -> PlatformImage {
        if let img = memory.object(forKey: url as NSURL) { return img }
        let data = try await data(url, headers: headers)
        guard let img = PlatformImage(data: data) else { throw URLError(.cannotDecodeContentData) }
        memory.setObject(img, forKey: url as NSURL)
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
        memory.removeAllObjects()
    }

    static func request(_ url: URL, headers: [String: String]) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(URLSessionHTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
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

/// Async image. Shows a quiet placeholder while loading and on failure.
public struct RemoteImage: View {
    let url: URL?
    let headers: [String: String]?
    let contentMode: ContentMode
    @State private var image: PlatformImage?
    @State private var failed = false

    public init(_ url: URL?, headers: [String: String]? = nil, contentMode: ContentMode = .fill) {
        self.url = url; self.headers = headers; self.contentMode = contentMode
    }

    public var body: some View {
        ZStack {
            if let image {
                Image(platformImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Theme.surface2)
                if failed { Image(systemName: "photo").foregroundStyle(Theme.ink3) }
            }
        }
        .task(id: url) {
            image = nil
            failed = false
            guard let url else { failed = true; return }
            if let cached = await ImageLoader.shared.cachedImage(url) { image = cached; return }
            do { image = try await ImageLoader.shared.image(url, headers: headers) } catch { failed = true }
        }
    }
}
