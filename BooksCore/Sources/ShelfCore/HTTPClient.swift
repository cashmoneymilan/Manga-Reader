import Foundation

public protocol HTTPClient: Sendable {
    func get(_ url: URL, headers: [String: String]) async throws -> Data
}

extension HTTPClient {
    public func get(_ url: URL) async throws -> Data { try await get(url, headers: [:]) }

    func json<T: Decodable>(_ type: T.Type, _ url: URL) async throws -> T {
        let data = try await get(url, headers: ["Accept": "application/json"])
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw SourceError.parse(url.host() ?? "json")
        }
    }
}

public struct URLSessionHTTPClient: HTTPClient {
    public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private let session: URLSession

    public init(timeout: TimeInterval = 20) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: config)
    }

    public func get(_ url: URL, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw SourceError.http(http.statusCode) }
        return data
    }
}

/// Minimal DOM for Atom/OPDS/OPF/NCX: Foundation's XMLParser into a tree. Namespace prefixes are kept in `name`
/// ("dc:title"); `local` drops them.
public final class XNode: @unchecked Sendable {
    public let name: String
    public var attributes: [String: String]
    public var children: [XNode] = []
    public var text = ""
    public weak var parent: XNode?

    init(name: String, attributes: [String: String]) { self.name = name; self.attributes = attributes }

    public var local: String { name.split(separator: ":").last.map(String.init) ?? name }
    public subscript(attr: String) -> String? { attributes[attr] }

    public func child(_ local: String) -> XNode? { children.first { $0.local == local } }
    public func all(_ local: String) -> [XNode] { children.filter { $0.local == local } }

    /// Every descendant with this local name, depth first.
    public func descendants(_ local: String) -> [XNode] {
        var out: [XNode] = []
        for c in children {
            if c.local == local { out.append(c) }
            out += c.descendants(local)
        }
        return out
    }

    public var allText: String { text + children.map(\.allText).joined() }
    public var trimmed: String { allText.trimmingCharacters(in: .whitespacesAndNewlines) }

    public static func parse(_ data: Data) throws -> XNode {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), let root = builder.root else {
            throw SourceError.parse(parser.parserError?.localizedDescription ?? "xml")
        }
        return root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XNode?
        var stack: [XNode] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let node = XNode(name: qualifiedName ?? name, attributes: attributes)
            node.parent = stack.last
            stack.last?.children.append(node)
            if root == nil { root = node }
            stack.append(node)
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { _ = stack.popLast() }
        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { stack.last?.text += String(decoding: data, as: UTF8.self) }
    }
}

extension URL {
    /// URL with percent-encoded query items, for building API calls.
    static func make(_ base: String, _ items: [(String, String)]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        // "+" is legal in query values but some APIs read it as a space; encode it.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }
}
