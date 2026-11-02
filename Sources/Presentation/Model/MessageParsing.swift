import Domain
import Foundation

public struct KeyValue: Identifiable, Equatable, Sendable {
    public let id: Int
    public let key: String
    public let value: String

    public init(id: Int, key: String, value: String) {
        self.id = id
        self.key = key
        self.value = value
    }
}

public struct ResponseCookie: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let value: String
    public let attributes: [String]
}

public enum MessageParsing {
    public static func queryItems(of url: URL) -> [KeyValue] {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [] }
        return items.enumerated().map { KeyValue(id: $0.offset, key: $0.element.name, value: $0.element.value ?? "") }
    }

    public static func requestCookies(_ headers: [HTTPHeader]) -> [KeyValue] {
        let pairs = HeaderLookup.values("Cookie", in: headers)
            .flatMap { $0.split(separator: ";") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return pairs.enumerated().map { index, pair in
            let (name, value) = split(pair)
            return KeyValue(id: index, key: name, value: value)
        }
    }

    public static func responseCookies(_ headers: [HTTPHeader]) -> [ResponseCookie] {
        HeaderLookup.values("Set-Cookie", in: headers).enumerated().map { index, header in
            let parts = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            let (name, value) = split(parts.first ?? "")
            return ResponseCookie(id: index, name: name, value: value, attributes: Array(parts.dropFirst()).filter { !$0.isEmpty })
        }
    }

    private static func split(_ pair: String) -> (String, String) {
        guard let equals = pair.firstIndex(of: "=") else { return (pair, "") }
        return (String(pair[..<equals]), String(pair[pair.index(after: equals)...]))
    }

    public static func rawRequest(_ flow: Flow) -> String {
        let url = flow.request.url
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let isConnect = flow.request.method.uppercased() == "CONNECT"
        let path: String
        if isConnect {
            path = "\(url.host ?? url.absoluteString):\(url.port ?? 443)"
        } else {
            let encoded = components?.percentEncodedPath ?? "/"
            path = (encoded.isEmpty ? "/" : encoded) + (components?.percentEncodedQuery.map { "?\($0)" } ?? "")
        }
        var lines: [String]
        if isHTTP2(flow.request) {
            let authority = url.host.map { host in url.port.map { host + ":" + String($0) } ?? host } ?? ""
            lines = [":method: " + flow.request.method.uppercased()]
            if !isConnect { lines.append(":path: " + path) }
            lines.append(":authority: " + (isConnect ? path : authority))
            if !isConnect { lines.append(":scheme: " + (url.scheme ?? "https")) }
            lines += flow.request.headers.filter { !$0.name.hasPrefix(":") }.map { "\($0.name): \($0.value)" }
        } else {
            let target = flow.request.rawURL.flatMap { $0.isEmpty ? nil : $0 } ?? path
            lines = ["\(flow.request.method) \(target) \(flow.request.httpVersion)"]
            lines += flow.request.headers.map { "\($0.name): \($0.value)" }
        }
        return lines.joined(separator: "\n") + "\n\n" + rawBody(flow.requestBody, total: flow.requestBodyBytes)
    }

    public static func rawResponse(_ flow: Flow) -> String? {
        guard let response = flow.response else { return nil }
        var lines: [String]
        if isHTTP2(flow.request) {
            lines = [":status: " + String(response.statusCode)]
            lines += response.headers.filter { !$0.name.hasPrefix(":") }.map { "\($0.name): \($0.value)" }
        } else {
            lines = ["\(flow.request.httpVersion) \(response.statusCode) \(HTTPStatusText.phrase(for: response.statusCode))"]
            lines += response.headers.map { "\($0.name): \($0.value)" }
        }
        return lines.joined(separator: "\n") + "\n\n" + rawBody(flow.responseBody, total: flow.responseBodyBytes)
    }

    static func isHTTP2(_ request: HTTPRequestHead) -> Bool {
        request.httpVersion.uppercased().hasPrefix("HTTP/2")
    }

    private static func rawBody(_ data: Data, total: Int) -> String {
        if data.isEmpty { return total > 0 ? "<\(total) byte không được lưu>" : "" }
        let prefix = data.prefix(256 * 1024)
        if let text = String(data: prefix, encoding: .utf8), !text.contains("\0") { return text }
        return "<\(data.count) byte nhị phân>"
    }
}

public enum BodyKind: Equatable, Sendable {
    case empty
    case json
    case text
    case image
    case binary
}

public enum BodyInspector {
    public static func kind(of data: Data, contentType: String?) -> BodyKind {
        if data.isEmpty { return .empty }
        let type = contentType?.lowercased() ?? ""
        if type.hasPrefix("image/") { return .image }
        if type.contains("json") || looksLikeJSON(data) { return .json }
        if type.hasPrefix("text/") || type.contains("xml") || type.contains("javascript") || type.contains("x-www-form-urlencoded") {
            return .text
        }
        if String(data: data.prefix(4096), encoding: .utf8) != nil && !data.prefix(4096).contains(0) { return .text }
        return .binary
    }

    static func looksLikeJSON(_ data: Data) -> Bool {
        guard let first = data.first(where: { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09) }) else { return false }
        return (first == UInt8(ascii: "{") || first == UInt8(ascii: "[")) && (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    public static func hexDump(_ data: Data, limit: Int = 64 * 1024) -> [String] {
        let bytes = [UInt8](data.prefix(limit))
        return stride(from: 0, to: bytes.count, by: 16).map { offset in
            let chunk = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(chunk.map { (0x20..<0x7F).contains($0) ? Character(UnicodeScalar($0)) : "." })
            return String(format: "%08x  ", offset) + hex.padding(toLength: 47, withPad: " ", startingAt: 0) + "  |" + ascii + "|"
        }
    }
}

public struct JSONNode: Identifiable, Sendable {
    public let id: String
    public let key: String
    public let summary: String
    public let isString: Bool
    private let storage: Storage

    enum Storage: Sendable {
        case eager([JSONNode]?)
        case lazy(LazyJSONChildren)
    }

    public init(id: String, key: String, summary: String, children: [JSONNode]?, isString: Bool) {
        self.id = id
        self.key = key
        self.summary = summary
        self.isString = isString
        storage = .eager(children)
    }

    init(id: String, key: String, summary: String, lazy: LazyJSONChildren) {
        self.id = id
        self.key = key
        self.summary = summary
        isString = false
        storage = .lazy(lazy)
    }

    public var children: [JSONNode]? {
        switch storage {
        case .eager(let children): children
        case .lazy(let lazy): lazy.children
        }
    }

    public static func parse(_ data: Data) -> JSONNode? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return make(key: "root", value: object, path: "$")
    }

    static func make(key: String, value: Any, path: String) -> JSONNode {
        if let dictionary = value as? NSDictionary {
            return JSONNode(id: path, key: key, summary: "{ " + String(dictionary.count) + " }", lazy: LazyJSONChildren(value: dictionary, path: path))
        }
        if let array = value as? NSArray {
            return JSONNode(id: path, key: key, summary: "[ " + String(array.count) + " ]", lazy: LazyJSONChildren(value: array, path: path))
        }
        if let string = value as? NSString {
            return JSONNode(id: path, key: key, summary: "\"" + (string as String) + "\"", children: nil, isString: true)
        }
        if value is NSNull {
            return JSONNode(id: path, key: key, summary: "null", children: nil, isString: false)
        }
        if let number = value as? NSNumber {
            let text = CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
            return JSONNode(id: path, key: key, summary: text, children: nil, isString: false)
        }
        return JSONNode(id: path, key: key, summary: String(describing: value), children: nil, isString: false)
    }
}

enum HTTPStatusText {
    static let phrases: [Int: String] = [
        100: "Continue", 101: "Switching Protocols", 200: "OK", 201: "Created", 202: "Accepted",
        204: "No Content", 206: "Partial Content", 301: "Moved Permanently", 302: "Found",
        303: "See Other", 304: "Not Modified", 307: "Temporary Redirect", 308: "Permanent Redirect",
        400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed", 408: "Request Timeout", 409: "Conflict", 410: "Gone",
        413: "Content Too Large", 415: "Unsupported Media Type", 422: "Unprocessable Content",
        429: "Too Many Requests", 500: "Internal Server Error", 501: "Not Implemented",
        502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout",
    ]

    static func phrase(for code: Int) -> String {
        phrases[code] ?? HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }
}

final class LazyJSONChildren: @unchecked Sendable {
    private let value: AnyObject
    private let path: String
    private let lock = NSLock()
    private var cached: [JSONNode]?

    init(value: AnyObject, path: String) {
        self.value = value
        self.path = path
    }

    var children: [JSONNode] {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let built: [JSONNode]
        if let dictionary = value as? [String: Any] {
            built = dictionary.keys.sorted().map { JSONNode.make(key: $0, value: dictionary[$0]!, path: path + "." + $0) }
        } else if let array = value as? [Any] {
            built = array.enumerated().map { index, element in
                let label = "[" + String(index) + "]"
                return JSONNode.make(key: label, value: element, path: path + label)
            }
        } else {
            built = []
        }
        cached = built
        return built
    }
}
