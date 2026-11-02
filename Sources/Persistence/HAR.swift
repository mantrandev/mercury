import Domain
import Foundation

public struct HARItem: Sendable, Equatable {
    public var flow: Flow
    public var responseContent: Data?
    public var pinned: Bool
    public var color: String?
    public var comment: String?

    public init(flow: Flow, responseContent: Data? = nil, pinned: Bool = false, color: String? = nil, comment: String? = nil) {
        self.flow = flow
        self.responseContent = responseContent
        self.pinned = pinned
        self.color = color
        self.comment = comment
    }
}

public enum HARError: Error, Equatable, Sendable {
    case invalidFile(String)
}

public enum HARCodec {
    public static func encode(_ items: [HARItem], creatorVersion: String = "0.5") throws -> Data {
        let log = HARFile(log: HARLog(
            version: "1.2",
            creator: HARCreator(name: "proxy_woman", version: creatorVersion),
            entries: items.map(entry)
        ))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(log)
    }

    public static func decode(_ data: Data) throws -> [HARItem] {
        let file: HARFile
        do {
            file = try JSONDecoder().decode(HARFile.self, from: data)
        } catch {
            throw HARError.invalidFile(String(describing: error))
        }
        return file.log.entries.compactMap(item)
    }

    static func normalizedVersion(_ text: String?) -> String {
        switch text?.lowercased() {
        case "h2", "http/2", "http/2.0": "HTTP/2"
        case "http/1.0": "HTTP/1.0"
        default: "HTTP/1.1"
        }
    }

    static func entry(_ item: HARItem) -> HAREntry {
        let flow = item.flow
        let requestText = bodyText(flow.requestBody)
        let responseData = item.responseContent ?? flow.responseBody
        let responseText = bodyText(responseData)
        let requestType = header("Content-Type", in: flow.request.headers) ?? ""
        let responseType = flow.response.flatMap { header("Content-Type", in: $0.headers) } ?? ""
        let elapsed = Double(flow.durationMilliseconds)
        let components = URLComponents(url: flow.request.url, resolvingAgainstBaseURL: false)
        let request = HARRequest(
            method: flow.request.method,
            url: flow.request.url.absoluteString,
            httpVersion: flow.request.httpVersion,
            cookies: requestCookies(flow.request.headers),
            headers: flow.request.headers.map { HARHeader(name: $0.name, value: $0.value) },
            queryString: (components?.queryItems ?? []).map { HARHeader(name: $0.name, value: $0.value ?? "") },
            postData: flow.requestBody.isEmpty ? nil : HARPostData(mimeType: requestType, text: requestText.text, encoding: requestText.base64 ? "base64" : nil),
            headersSize: -1,
            bodySize: flow.requestBodyBytes
        )
        let responseHeaders = (flow.response?.headers ?? []).filter { item.responseContent == nil || $0.name.caseInsensitiveCompare("Content-Encoding") != .orderedSame }
        let response = HARResponse(
            status: flow.response?.statusCode ?? 0,
            statusText: flow.response.map { statusText($0.statusCode) } ?? "",
            httpVersion: flow.request.httpVersion,
            cookies: responseCookies(flow.response?.headers ?? []),
            headers: responseHeaders.map { HARHeader(name: $0.name, value: $0.value) },
            content: HARContent(size: responseData.count, mimeType: responseType, text: responseData.isEmpty ? nil : responseText.text, encoding: responseText.base64 ? "base64" : nil),
            redirectURL: flow.response.flatMap { header("Location", in: $0.headers) } ?? "",
            headersSize: -1,
            bodySize: flow.responseBodyBytes,
            error: flow.response == nil ? flow.failure : nil
        )
        return HAREntry(
            startedDateTime: dateFormatter.string(from: flow.startedAt),
            time: elapsed,
            request: request,
            response: response,
            cache: HARCache(),
            timings: HARTimings(blocked: -1, dns: -1, connect: -1, send: 0, wait: elapsed, receive: 0, ssl: -1),
            connection: flow.connectionID.uuidString,
            proxyWoman: HARExtra(
                id: flow.id.uuidString,
                reason: flow.reason.rawValue,
                failure: flow.failure,
                failureCode: flow.failureCode,
                rawURL: flow.request.rawURL,
                bodyTruncated: flow.bodyTruncated ? true : nil,
                pinned: item.pinned ? true : nil,
                color: item.color,
                comment: item.comment,
                stages: flow.stages.isEmpty ? nil : flow.stages.map { HARStage(kind: $0.kind.rawValue, outcome: $0.outcome.rawValue, detail: $0.detail, milliseconds: $0.duration.map(Self.milliseconds)) },
                client: flow.client.map { HARClient(pid: $0.pid, name: $0.name, bundleIdentifier: $0.bundleIdentifier, bundlePath: $0.bundlePath, executablePath: $0.executablePath) },
                appliedRules: flow.appliedRules.isEmpty ? nil : flow.appliedRules
            ),
            webSocketMessages: flow.webSocketMessages.isEmpty ? nil : flow.webSocketMessages.map(webSocketEntry)
        )
    }

    static let opcodes: [WebSocketOpcode: Int] = [.text: 1, .binary: 2, .close: 8, .ping: 9, .pong: 10]

    static func webSocketEntry(_ message: WebSocketMessage) -> HARWebSocketMessage {
        let text = message.opcode == .binary ? nil : String(data: message.payload, encoding: .utf8)
        return HARWebSocketMessage(
            type: message.direction == .clientToServer ? "send" : "receive",
            time: message.timestamp.timeIntervalSince1970,
            opcode: opcodes[message.opcode] ?? 2,
            data: text ?? message.payload.base64EncodedString()
        )
    }

    static func webSocketMessage(_ entry: HARWebSocketMessage) -> WebSocketMessage {
        let opcode = opcodes.first { $0.value == entry.opcode }?.key ?? .binary
        let payload = opcode == .binary ? (Data(base64Encoded: entry.data) ?? Data(entry.data.utf8)) : Data(entry.data.utf8)
        return WebSocketMessage(
            direction: entry.type == "send" ? .clientToServer : .serverToClient,
            opcode: opcode,
            payload: payload,
            timestamp: Date(timeIntervalSince1970: entry.time)
        )
    }

    static func item(_ entry: HAREntry) -> HARItem? {
        guard let method = entry.request.method, let urlText = entry.request.url, let url = URL(string: urlText) else { return nil }
        let extra = entry.proxyWoman
        let requestHeaders = (entry.request.headers ?? []).map { HTTPHeader(name: $0.name, value: $0.value) }
        let status = entry.response?.status ?? 0
        let responseHeaders = (entry.response?.headers ?? [])
            .map { HTTPHeader(name: $0.name, value: $0.value) }
            .filter { $0.name.caseInsensitiveCompare("Content-Encoding") != .orderedSame }
        let requestBody = data(text: entry.request.postData?.text, encoding: entry.request.postData?.encoding)
        let responseBody = data(text: entry.response?.content?.text, encoding: entry.response?.content?.encoding)
        let failure = extra?.failure ?? entry.response?.error
        let reason = extra?.reason.flatMap(FlowReason.init(rawValue:)) ?? inferredReason(method: method, url: url, status: status, failure: failure)
        let stages = (extra?.stages ?? []).compactMap { stage -> PipelineStage? in
            guard let kind = PipelineStageKind(rawValue: stage.kind), let outcome = StageOutcome(rawValue: stage.outcome) else { return nil }
            return PipelineStage(kind: kind, outcome: outcome, detail: stage.detail, duration: stage.milliseconds.map { .microseconds(Int64(($0 * 1000).rounded())) })
        }
        let client = extra?.client.map { ClientApp(pid: $0.pid, name: $0.name, bundleIdentifier: $0.bundleIdentifier, bundlePath: $0.bundlePath, executablePath: $0.executablePath) }
        let flow = Flow(
            id: extra.flatMap { UUID(uuidString: $0.id) } ?? UUID(),
            connectionID: entry.connection.flatMap(UUID.init(uuidString:)) ?? UUID(),
            request: HTTPRequestHead(method: method, url: url, headers: requestHeaders, rawURL: extra?.rawURL, httpVersion: normalizedVersion(entry.request.httpVersion ?? entry.response?.httpVersion)),
            response: status > 0 ? HTTPResponseHead(statusCode: status, headers: responseHeaders) : nil,
            startedAt: entry.startedDateTime.flatMap(parseDate) ?? Date(timeIntervalSince1970: 0),
            duration: .microseconds(Int64(((entry.time ?? 0) * 1000).rounded())),
            requestBodyBytes: max(entry.request.bodySize ?? requestBody.count, requestBody.count),
            responseBodyBytes: max(entry.response?.bodySize ?? responseBody.count, responseBody.count),
            requestBody: requestBody,
            responseBody: responseBody,
            bodyTruncated: extra?.bodyTruncated ?? false,
            stages: stages,
            reason: reason,
            failure: failure,
            failureCode: extra?.failureCode,
            client: client,
            appliedRules: extra?.appliedRules ?? [],
            webSocketMessages: (entry.webSocketMessages ?? []).map(webSocketMessage)
        )
        return HARItem(flow: flow, pinned: extra?.pinned ?? false, color: extra?.color, comment: extra?.comment)
    }

    static func inferredReason(method: String, url: URL, status: Int, failure: String?) -> FlowReason {
        if method.uppercased() == "CONNECT" { return .tunneledNotInSSLList }
        if status == 0 { return failure == nil ? .clientCancelled : .upstreamUnreachable }
        return url.scheme?.lowercased() == "https" ? .decrypted : .plainHTTP
    }

    static func bodyText(_ data: Data) -> (text: String, base64: Bool) {
        if !data.contains(0), let text = String(data: data, encoding: .utf8) { return (text, false) }
        return (data.base64EncodedString(), true)
    }

    static func data(text: String?, encoding: String?) -> Data {
        guard let text else { return Data() }
        if encoding == "base64" { return Data(base64Encoded: text) ?? Data() }
        return Data(text.utf8)
    }

    static func header(_ name: String, in headers: [HTTPHeader]) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    static func requestCookies(_ headers: [HTTPHeader]) -> [HARCookie] {
        headers.filter { $0.name.caseInsensitiveCompare("Cookie") == .orderedSame }
            .flatMap { $0.value.split(separator: ";") }
            .compactMap { pair in
                let trimmed = pair.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return nil }
                let parts = trimmed.split(separator: "=", maxSplits: 1)
                return HARCookie(name: String(parts[0]), value: parts.count > 1 ? String(parts[1]) : "")
            }
    }

    static func responseCookies(_ headers: [HTTPHeader]) -> [HARCookie] {
        headers.filter { $0.name.caseInsensitiveCompare("Set-Cookie") == .orderedSame }.compactMap { header in
            let parts = header.value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let first = parts.first, !first.isEmpty else { return nil }
            let pair = first.split(separator: "=", maxSplits: 1)
            var cookie = HARCookie(name: String(pair[0]), value: pair.count > 1 ? String(pair[1]) : "")
            for attribute in parts.dropFirst() {
                let keyValue = attribute.split(separator: "=", maxSplits: 1).map(String.init)
                switch keyValue[0].lowercased() {
                case "path": cookie.path = keyValue.count > 1 ? keyValue[1] : nil
                case "domain": cookie.domain = keyValue.count > 1 ? keyValue[1] : nil
                case "expires": cookie.expires = keyValue.count > 1 ? keyValue[1] : nil
                case "httponly": cookie.httpOnly = true
                case "secure": cookie.secure = true
                default: break
                }
            }
            return cookie
        }
    }

    static func statusText(_ code: Int) -> String {
        HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }

    nonisolated(unsafe) static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) static let plainDateFormatter = ISO8601DateFormatter()

    static func parseDate(_ text: String) -> Date? {
        dateFormatter.date(from: text) ?? plainDateFormatter.date(from: text)
    }
}

struct HARFile: Codable {
    var log: HARLog
}

struct HARLog: Codable {
    var version: String?
    var creator: HARCreator?
    var entries: [HAREntry]
}

struct HARCreator: Codable {
    var name: String
    var version: String
}

struct HAREntry: Codable {
    var startedDateTime: String?
    var time: Double?
    var request: HARRequest
    var response: HARResponse?
    var cache: HARCache?
    var timings: HARTimings?
    var connection: String?
    var proxyWoman: HARExtra?
    var webSocketMessages: [HARWebSocketMessage]?

    enum CodingKeys: String, CodingKey {
        case startedDateTime, time, request, response, cache, timings, connection
        case proxyWoman = "_proxyWoman"
        case webSocketMessages = "_webSocketMessages"
    }
}

struct HARCache: Codable {}

struct HARHeader: Codable, Equatable {
    var name: String
    var value: String
}

struct HARCookie: Codable, Equatable {
    var name: String
    var value: String
    var path: String?
    var domain: String?
    var expires: String?
    var httpOnly: Bool?
    var secure: Bool?
}

struct HARRequest: Codable {
    var method: String?
    var url: String?
    var httpVersion: String?
    var cookies: [HARCookie]?
    var headers: [HARHeader]?
    var queryString: [HARHeader]?
    var postData: HARPostData?
    var headersSize: Int?
    var bodySize: Int?
}

struct HARPostData: Codable {
    var mimeType: String?
    var text: String?
    var encoding: String?

    enum CodingKeys: String, CodingKey {
        case mimeType, text
        case encoding = "_encoding"
    }
}

struct HARResponse: Codable {
    var status: Int?
    var statusText: String?
    var httpVersion: String?
    var cookies: [HARCookie]?
    var headers: [HARHeader]?
    var content: HARContent?
    var redirectURL: String?
    var headersSize: Int?
    var bodySize: Int?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case status, statusText, httpVersion, cookies, headers, content, redirectURL, headersSize, bodySize
        case error = "_error"
    }
}

struct HARContent: Codable {
    var size: Int?
    var mimeType: String?
    var text: String?
    var encoding: String?
}

struct HARTimings: Codable {
    var blocked: Double?
    var dns: Double?
    var connect: Double?
    var send: Double?
    var wait: Double?
    var receive: Double?
    var ssl: Double?
}

struct HARWebSocketMessage: Codable {
    var type: String
    var time: Double
    var opcode: Int
    var data: String
}

struct HARStage: Codable {
    var kind: String
    var outcome: String
    var detail: String?
    var milliseconds: Double?
}

struct HARClient: Codable {
    var pid: Int32
    var name: String
    var bundleIdentifier: String?
    var bundlePath: String?
    var executablePath: String?
}

struct HARExtra: Codable {
    var id: String
    var reason: String?
    var failure: String?
    var failureCode: String?
    var rawURL: String?
    var bodyTruncated: Bool?
    var pinned: Bool?
    var color: String?
    var comment: String?
    var stages: [HARStage]?
    var client: HARClient?
    var appliedRules: [AppliedRule]?
}
