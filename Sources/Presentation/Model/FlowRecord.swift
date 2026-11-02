import Darwin
import Domain
import Foundation

public enum FlowScheme: String, Sendable, CaseIterable, Codable {
    case http
    case https
    case websocket
}

public enum HTTPProtocol: String, Sendable, CaseIterable, Codable {
    case h1
    case h2

    init(version: String) {
        self = version.uppercased().hasPrefix("HTTP/2") ? .h2 : .h1
    }
}

public enum ContentKind: String, Sendable, CaseIterable, Codable {
    case json
    case form
    case image
    case other
}

public enum StatusClass: String, Sendable, CaseIterable {
    case informational
    case success
    case redirect
    case clientError
    case serverError
}

public enum FlowMark: String, CaseIterable, Sendable, Identifiable {
    case red, orange, yellow, green, blue, purple

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .red: "Đỏ"
        case .orange: "Cam"
        case .yellow: "Vàng"
        case .green: "Xanh lá"
        case .blue: "Xanh dương"
        case .purple: "Tím"
        }
    }
}

public struct FlowAnnotation: Equatable, Sendable {
    public var pinned: Bool
    public var mark: FlowMark?
    public var comment: String?

    public init(pinned: Bool = false, mark: FlowMark? = nil, comment: String? = nil) {
        self.pinned = pinned
        self.mark = mark
        self.comment = comment
    }

    public var isEmpty: Bool { !pinned && mark == nil && (comment ?? "").isEmpty }
}

public struct FlowRecord: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let number: Int
    public private(set) var flow: Flow
    public private(set) var isCompleted: Bool
    public private(set) var revision = 0
    public private(set) var annotation = FlowAnnotation()
    public private(set) var isPaused = false

    public private(set) var host: String
    public private(set) var port: Int?
    public private(set) var displayURL: String
    public private(set) var isConnect: Bool
    public private(set) var appKey: String?
    public private(set) var appName: String?
    public private(set) var rootDomain: String
    public private(set) var pathAndQuery: String
    public private(set) var searchText: String
    public private(set) var headerLines: [String] = []
    public private(set) var bodyText = ""
    public private(set) var bodyTextPending = false
    public private(set) var methodLower: String
    public private(set) var statusText: String
    public private(set) var scheme: FlowScheme
    public private(set) var httpProtocol: HTTPProtocol = .h1
    public private(set) var contentKind: ContentKind
    public private(set) var statusClass: StatusClass?
    public private(set) var isTunnel: Bool
    public private(set) var isDecrypted: Bool
    public private(set) var isError: Bool
    public private(set) var isModified: Bool = false
    public private(set) var isWebSocket: Bool = false
    public private(set) var isBlocked: Bool = false
    public private(set) var remoteIP: String?
    public private(set) var isRemoteNotAllowed = false
    public private(set) var isScriptError = false
    public private(set) var estimatedBytes: Int
    public private(set) var spooledRequestBody: Data?
    public private(set) var spooledResponseBody: Data?
    public private(set) var spooledBytes = 0

    public var isSpooled: Bool { spooledBytes > 0 }
    public var requestBody: Data { spooledRequestBody ?? flow.requestBody }
    public var responseBody: Data { spooledResponseBody ?? flow.responseBody }

    public var fullFlow: Flow {
        guard spooledRequestBody != nil || spooledResponseBody != nil else { return flow }
        return Self.rebuilt(flow, request: requestBody, response: responseBody, webSocket: flow.webSocketMessages)
    }

    static func rebuilt(_ flow: Flow, request: Data, response: Data, webSocket: [WebSocketMessage]) -> Flow {
        Flow(
            id: flow.id,
            connectionID: flow.connectionID,
            request: flow.request,
            response: flow.response,
            startedAt: flow.startedAt,
            duration: flow.duration,
            requestBodyBytes: flow.requestBodyBytes,
            responseBodyBytes: flow.responseBodyBytes,
            requestBody: request,
            responseBody: response,
            bodyTruncated: flow.bodyTruncated,
            stages: flow.stages,
            reason: flow.reason,
            failure: flow.failure,
            failureCode: flow.failureCode,
            client: flow.client,
            appliedRules: flow.appliedRules,
            webSocketMessages: webSocket,
            scriptLogs: flow.scriptLogs
        )
    }

    mutating func attachSpool(_ result: SpoolResult) {
        var messages = flow.webSocketMessages
        for index in messages.indices {
            if let mapped = result.webSocket[messages[index].id] { messages[index].payload = mapped }
        }
        spooledRequestBody = result.request ?? spooledRequestBody
        spooledResponseBody = result.response ?? spooledResponseBody
        flow = Self.rebuilt(
            flow,
            request: spooledRequestBody == nil ? flow.requestBody : Data(),
            response: spooledResponseBody == nil ? flow.responseBody : Data(),
            webSocket: messages
        )
        spooledBytes += result.bytes
        estimatedBytes = Self.estimate(flow: flow, record: self)
    }

    public init(number: Int, flow: Flow, isCompleted: Bool) {
        self.id = flow.id
        self.number = number
        self.flow = flow
        self.isCompleted = isCompleted
        host = ""
        port = nil
        displayURL = ""
        isConnect = false
        appKey = nil
        appName = nil
        rootDomain = ""
        pathAndQuery = ""
        searchText = ""
        methodLower = ""
        statusText = ""
        scheme = .http
        contentKind = .other
        statusClass = nil
        isTunnel = false
        isDecrypted = false
        isError = false
        estimatedBytes = 0
        refresh()
    }

    mutating func update(flow: Flow, completed: Bool) {
        self.flow = flow
        spooledRequestBody = nil
        spooledResponseBody = nil
        spooledBytes = 0
        self.isCompleted = isCompleted || completed
        revision += 1
        refresh()
    }

    mutating func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        revision += 1
    }

    mutating func annotate(_ annotation: FlowAnnotation) {
        guard annotation != self.annotation else { return }
        self.annotation = annotation
        revision += 1
    }

    public static func == (lhs: FlowRecord, rhs: FlowRecord) -> Bool {
        lhs.id == rhs.id && lhs.revision == rhs.revision && lhs.number == rhs.number
    }

    private mutating func refresh() {
        let request = flow.request
        let method = request.method.uppercased()
        let parts = RawURLParts(request: request)
        isConnect = method == "CONNECT"
        httpProtocol = HTTPProtocol(version: request.httpVersion)
        remoteIP = ClientDisplay.remoteIP(flow)
        if let remoteIP {
            appKey = ClientDisplay.deviceKey(remoteIP)
            appName = ClientDisplay.deviceName(remoteIP)
        } else {
            appKey = flow.client.map(ClientDisplay.key)
            appName = flow.client.map(ClientDisplay.name)
        }
        host = parts.host.lowercased()
        port = parts.port
        displayURL = parts.display
        rootDomain = Self.rootDomain(of: host)
        pathAndQuery = isConnect ? "" : parts.pathAndQuery
        scheme = (isConnect || parts.scheme == "https" || flow.reason == .decrypted) ? .https : .http
        isTunnel = flow.reason == .tunneledNotInSSLList
        isDecrypted = flow.reason == .decrypted
        isBlocked = flow.failureCode == Self.blockedCode
        isRemoteNotAllowed = flow.failureCode == Self.remoteNotAllowedCode
        isScriptError = flow.failureCode == Self.scriptErrorCode
        isModified = !flow.appliedRules.isEmpty
        isWebSocket = flow.response?.statusCode == 101 || HeaderLookup.value("Upgrade", in: request.headers)?.lowercased() == "websocket"
        isError = flow.failureCode != Self.proxyStoppedCode && !isBlocked && !isRemoteNotAllowed && !isScriptError && (flow.failure != nil || Self.errorReasons.contains(flow.reason))
        statusClass = isConnect ? nil : flow.response.map { Self.statusClass(for: $0.statusCode) }
        contentKind = Self.contentKind(request: request.headers, response: flow.response?.headers ?? [])
        let status = flow.response.map { String($0.statusCode) } ?? ""
        methodLower = method.lowercased()
        statusText = status
        searchText = "\(method) \(displayURL.lowercased()) \(request.url.absoluteString.lowercased()) \(status)"
        let responseHeaders = flow.response?.headers ?? []
        headerLines = (request.headers + responseHeaders).map { $0.name.lowercased() + ":" + $0.value.trimmingCharacters(in: .whitespaces).lowercased() }
        if flow.requestBody.count + flow.responseBody.count <= Self.inlineBodyTextLimit {
            bodyText = Self.bodyText(request: flow.requestBody, requestHeaders: request.headers, response: flow.responseBody, responseHeaders: responseHeaders)
            bodyTextPending = false
        } else {
            bodyText = ""
            bodyTextPending = true
        }
        estimatedBytes = Self.estimate(flow: flow, record: self)
    }

    public static let recordOverhead = 1024
    public static let inlineBodyTextLimit = 8 * 1024

    nonisolated static func bodyText(request: Data, requestHeaders: [HTTPHeader], response: Data, responseHeaders: [HTTPHeader]) -> String {
        let requestText = searchableBody(request, headers: requestHeaders)
        let responseText = searchableBody(response, headers: responseHeaders)
        return requestText.isEmpty ? responseText : (responseText.isEmpty ? requestText : requestText + "\n" + responseText)
    }

    public var searchableBodyText: String {
        guard bodyTextPending else { return bodyText }
        return Self.bodyText(request: requestBody, requestHeaders: flow.request.headers, response: responseBody, responseHeaders: flow.response?.headers ?? [])
    }

    var bodyTextJob: BodyTextJob? {
        guard bodyTextPending else { return nil }
        return BodyTextJob(id: id, revision: revision, request: requestBody, requestHeaders: flow.request.headers, response: responseBody, responseHeaders: flow.response?.headers ?? [])
    }

    mutating func attachBodyText(_ text: String) {
        bodyText = text
        bodyTextPending = false
        estimatedBytes = Self.estimate(flow: flow, record: self)
    }
    public static let spoolWeight = 64

    static func allocated(_ bytes: Int) -> Int {
        bytes == 0 ? 0 : malloc_good_size(bytes)
    }

    static func estimate(flow: Flow, record: FlowRecord) -> Int {
        func headers(_ list: [HTTPHeader]) -> Int { list.reduce(0) { $0 + $1.name.utf8.count + $1.value.utf8.count + 64 } }
        let bodies = allocated(flow.requestBody.count) + allocated(flow.responseBody.count) + record.spooledBytes / spoolWeight
        let strings = allocated(record.bodyText.utf8.count) + record.searchText.utf8.count + record.displayURL.utf8.count * 2 + record.headerLines.reduce(0) { $0 + $1.utf8.count + 32 }
        let heads = headers(flow.request.headers) + headers(flow.response?.headers ?? []) + (flow.request.rawURL?.utf8.count ?? 0) + flow.request.url.absoluteString.utf8.count
        let stages = flow.stages.reduce(0) { $0 + ($1.detail?.utf8.count ?? 0) + 96 }
        let extras = flow.scriptLogs.reduce(0) { $0 + $1.utf8.count + 32 } + flow.webSocketMessages.reduce(0) { $0 + ($1.payload.count > BodySpool.threshold && record.isSpooled ? 0 : $1.payload.count) + 96 } + flow.appliedRules.count * 256 + (flow.failure?.utf8.count ?? 0)
        return bodies + strings + heads + stages + extras + recordOverhead
    }

    public static let bodySearchLimit = 16 * 1024
    static let bodySearchDecodeLimit = 512 * 1024
    static let binaryTypePrefixes = ["image/", "audio/", "video/", "font/"]
    static let binaryTypeMarkers = ["octet-stream", "protobuf", "grpc", "zip", "pdf"]

    static func searchableBody(_ data: Data, headers: [HTTPHeader]) -> String {
        guard !data.isEmpty else { return "" }
        let type = HeaderLookup.value("Content-Type", in: headers)?.lowercased() ?? ""
        if binaryTypePrefixes.contains(where: type.hasPrefix) || binaryTypeMarkers.contains(where: type.contains) { return "" }
        var bytes = data
        if let encoding = HeaderLookup.value("Content-Encoding", in: headers), encoding.lowercased() != "identity" {
            guard data.count <= bodySearchDecodeLimit, let decoded = try? BodyDecoder.decode(data, headers: headers) else { return "" }
            bytes = decoded
        }
        let prefix = bytes.prefix(bodySearchLimit)
        if prefix.prefix(512).contains(where: { $0 < 0x09 || ($0 > 0x0D && $0 < 0x20) }) { return "" }
        if !prefix.contains(where: { $0 >= 0x80 }) {
            return String(unsafeUninitializedCapacity: prefix.count) { buffer in
                var index = 0
                for byte in prefix {
                    buffer[index] = (byte >= 0x41 && byte <= 0x5A) ? byte + 0x20 : byte
                    index += 1
                }
                return index
            }
        }
        return String(decoding: prefix, as: UTF8.self).lowercased()
    }

    static let proxyStoppedCode = "proxy_stopped"
    static let blockedCode = "blocked_by_rule"
    static let remoteNotAllowedCode = "remote_not_allowed"
    static let scriptErrorCode = "script_error"

    static let errorReasons: Set<FlowReason> = [
        .clientRejectedCertificate, .upstreamTLSFailed, .upstreamUnreachable,
        .upstreamTimeout, .clientCancelled, .badRequest,
    ]

    static func statusClass(for code: Int) -> StatusClass {
        switch code {
        case ..<200: .informational
        case 200..<300: .success
        case 300..<400: .redirect
        case 400..<500: .clientError
        default: .serverError
        }
    }

    static func rootDomain(of host: String) -> String {
        if host.isEmpty || host.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) { return host }
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        return labels.suffix(2).joined(separator: ".")
    }

    static func contentKind(request: [HTTPHeader], response: [HTTPHeader]) -> ContentKind {
        let responseType = HeaderLookup.value("Content-Type", in: response)?.lowercased() ?? ""
        let requestType = HeaderLookup.value("Content-Type", in: request)?.lowercased() ?? ""
        if responseType.contains("json") { return .json }
        if responseType.hasPrefix("image/") { return .image }
        if requestType.contains("x-www-form-urlencoded") || requestType.contains("multipart/form-data") { return .form }
        if requestType.contains("json") { return .json }
        return .other
    }
}

enum HeaderLookup {
    static func value(_ name: String, in headers: [HTTPHeader]) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    static func values(_ name: String, in headers: [HTTPHeader]) -> [String] {
        headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }
}

public struct RawURLParts: Equatable, Sendable {
    public var scheme: String?
    public var host: String
    public var port: Int?
    public var pathAndQuery: String
    public var display: String

    public init(request: HTTPRequestHead) {
        let url = request.url
        let fallbackHost = url.host ?? ""
        guard let raw = request.rawURL, !raw.isEmpty else {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = components?.percentEncodedPath ?? url.path
            let query = components?.percentEncodedQuery.map { "?\($0)" } ?? ""
            scheme = url.scheme?.lowercased()
            host = fallbackHost.isEmpty ? url.absoluteString : fallbackHost
            port = url.port
            pathAndQuery = (path.isEmpty ? "/" : path) + query
            display = url.absoluteString
            return
        }
        if raw.hasPrefix("/") {
            scheme = url.scheme?.lowercased()
            host = fallbackHost
            port = url.port
            pathAndQuery = raw
            let authority = fallbackHost + (url.port.map { ":\($0)" } ?? "")
            display = (scheme.map { "\($0)://" } ?? "") + authority + raw
            return
        }
        var rest = Substring(raw)
        if let schemeEnd = rest.range(of: "://") {
            scheme = rest[..<schemeEnd.lowerBound].lowercased()
            rest = rest[schemeEnd.upperBound...]
        } else {
            scheme = nil
        }
        let authorityEnd = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        let authority = rest[..<authorityEnd]
        let path = rest[authorityEnd...]
        let (parsedHost, parsedPort) = Self.split(authority: authority)
        host = parsedHost.isEmpty ? fallbackHost : parsedHost
        port = parsedPort
        pathAndQuery = path.isEmpty ? (scheme == nil ? "" : "/") : String(path)
        display = raw
    }

    static func split(authority: Substring) -> (String, Int?) {
        if authority.hasPrefix("["), let close = authority.firstIndex(of: "]") {
            let host = String(authority[authority.index(after: authority.startIndex)..<close])
            let after = authority[authority.index(after: close)...]
            return (host, after.hasPrefix(":") ? Int(after.dropFirst()) : nil)
        }
        if let colon = authority.lastIndex(of: ":"), let port = Int(authority[authority.index(after: colon)...]) {
            return (String(authority[..<colon]), port)
        }
        return (String(authority), nil)
    }
}

public enum ClientDisplay {
    public static func remoteIP(_ flow: Flow) -> String? {
        guard let detail = flow.stages.first(where: { $0.kind == .accept })?.detail else { return nil }
        let address = String(detail.prefix { $0 != " " })
        let host: Substring
        if address.hasPrefix("["), let end = address.firstIndex(of: "]") {
            host = address[address.index(after: address.startIndex)..<end]
        } else if let colon = address.lastIndex(of: ":"), address.filter({ $0 == ":" }).count == 1 {
            host = address[..<colon]
        } else {
            return nil
        }
        let ip = String(host).lowercased()
        guard !ip.isEmpty, ip.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return nil }
        if ip.hasPrefix("127.") || ip == "::1" || ip.hasPrefix("::ffff:127.") || ip == "0.0.0.0" { return nil }
        return ip.hasPrefix("::ffff:") ? String(ip.dropFirst(7)) : ip
    }

    public static func deviceKey(_ ip: String) -> String {
        "device:" + ip
    }

    public static func deviceName(_ ip: String) -> String {
        "Thiết bị " + ip
    }

    public static func key(_ client: ClientApp) -> String {
        client.bundleIdentifier ?? client.name
    }

    public static func name(_ client: ClientApp) -> String {
        guard let path = client.bundlePath else { return client.name }
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.hasSuffix(".app") ? String(last.dropLast(4)) : last
    }

    public static func iconPath(_ client: ClientApp) -> String? {
        client.bundlePath ?? client.executablePath
    }
}

struct BodyTextJob: Sendable {
    var id: UUID
    var revision: Int
    var request: Data
    var requestHeaders: [HTTPHeader]
    var response: Data
    var responseHeaders: [HTTPHeader]

    func run() -> BodyTextResult {
        BodyTextResult(id: id, revision: revision, text: FlowRecord.bodyText(request: request, requestHeaders: requestHeaders, response: response, responseHeaders: responseHeaders))
    }
}

struct BodyTextResult: Sendable {
    var id: UUID
    var revision: Int
    var text: String
}
