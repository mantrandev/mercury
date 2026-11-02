import Domain
import Foundation
import Observation
import Security

public struct ComposeHeader: Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var isEnabled = true
    public var name: String
    public var value: String

    public init(name: String, value: String, isEnabled: Bool = true) {
        self.name = name
        self.value = value
        self.isEnabled = isEnabled
    }
}

public enum ComposeBodyMode: String, CaseIterable, Identifiable, Sendable {
    case text
    case json
    case file

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .text: "Text"
        case .json: "JSON"
        case .file: "File"
        }
    }
}

public enum ComposeError: Error, Equatable, LocalizedError {
    case invalidURL(String)
    case invalidJSON
    case missingFile
    case proxyNotRunning

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let text): "URL không hợp lệ: " + text
        case .invalidJSON: "Body không phải JSON hợp lệ"
        case .missingFile: "Chưa chọn file body hoặc không đọc được file"
        case .proxyNotRunning: "Proxy chưa chạy"
        }
    }
}

public struct ComposeDraft: Equatable, Sendable {
    public static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
    public static let defaultTimeout: Double = 30

    public var method = "GET"
    public var url = "https://"
    public var headers: [ComposeHeader] = []
    public var bodyMode = ComposeBodyMode.text
    public var bodyText = ""
    public var bodyFile: URL?
    public var timeout = ComposeDraft.defaultTimeout

    public init() {}

    public init(flow: Flow, bodyDirectory: URL = FileManager.default.temporaryDirectory) {
        method = flow.request.method.uppercased()
        url = flow.request.rawURL.flatMap { $0.hasPrefix("http") ? $0 : nil } ?? flow.request.url.absoluteString
        headers = flow.request.headers
            .filter { !ComposeSender.skippedHeaders.contains($0.name.lowercased()) }
            .map { ComposeHeader(name: $0.name, value: $0.value) }
        let body = flow.requestBody
        guard !body.isEmpty else { return }
        let contentType = HeaderLookup.value("Content-Type", in: flow.request.headers)?.lowercased() ?? ""
        let isEncoded = HeaderLookup.value("Content-Encoding", in: flow.request.headers).map { $0.lowercased() != "identity" } ?? false
        if !isEncoded, let pretty = Self.prettyJSON(body), contentType.contains("json") || BodyInspector.looksLikeJSON(body) {
            bodyMode = .json
            bodyText = pretty
        } else if !isEncoded, let text = String(data: body, encoding: .utf8) {
            bodyText = text
        } else {
            let file = bodyDirectory.appending(path: "pw-compose-\(flow.id.uuidString).bin")
            if (try? body.write(to: file)) != nil {
                bodyMode = .file
                bodyFile = file
            }
        }
    }

    public static func prettyJSON(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return nil }
        return String(decoding: pretty, as: UTF8.self)
    }

    public mutating func formatJSON() throws {
        guard let pretty = Self.prettyJSON(Data(bodyText.utf8)) else { throw ComposeError.invalidJSON }
        bodyText = pretty
    }

    public var title: String {
        guard let components = URLComponents(string: url), let host = components.host else { return method + " " + url }
        return method + " " + host + (components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath)
    }

    public func makeRequest() throws -> URLRequest {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = URL(string: trimmed), let scheme = target.scheme?.lowercased(), ["http", "https"].contains(scheme), target.host != nil else {
            throw ComposeError.invalidURL(trimmed)
        }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: max(1, timeout))
        request.httpMethod = method.trimmingCharacters(in: .whitespaces).uppercased()
        request.httpShouldHandleCookies = false
        for header in headers where header.isEnabled {
            let name = header.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !ComposeSender.skippedHeaders.contains(name.lowercased()) else { continue }
            request.addValue(header.value, forHTTPHeaderField: name)
        }
        switch bodyMode {
        case .text:
            if !bodyText.isEmpty { request.httpBody = Data(bodyText.utf8) }
        case .json:
            guard !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { break }
            guard (try? JSONSerialization.jsonObject(with: Data(bodyText.utf8), options: [.fragmentsAllowed])) != nil else { throw ComposeError.invalidJSON }
            request.httpBody = Data(bodyText.utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        case .file:
            guard let bodyFile, let data = try? Data(contentsOf: bodyFile) else { throw ComposeError.missingFile }
            request.httpBody = data
        }
        return request
    }
}

public enum ComposeOutcome: Equatable, Sendable {
    case sending
    case response(status: Int, bytes: Int, milliseconds: Int)
    case failed(String)
}

public struct ComposeHistoryEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let draft: ComposeDraft
    public var outcome: ComposeOutcome
}

public struct ComposeTarget: Equatable, Sendable {
    public var method: String
    public var scheme: String
    public var host: String
    public var port: Int
    public var pathAndQuery: String
    public var sentAt: Date

    public init?(request: URLRequest, sentAt: Date = Date()) {
        guard let url = request.url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        method = (request.httpMethod ?? "GET").lowercased()
        self.scheme = scheme
        self.host = host
        port = url.port ?? (scheme == "https" ? 443 : 80)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = components?.percentEncodedPath ?? ""
        let query = components?.percentEncodedQuery.map { "?" + $0 } ?? ""
        pathAndQuery = (path.isEmpty ? "/" : path) + query
        self.sentAt = sentAt
    }

    func matches(_ record: FlowRecord) -> Bool {
        guard record.host == host else { return false }
        let recordPort = record.port ?? (record.scheme == .https ? 443 : 80)
        guard recordPort == port else { return false }
        if record.isConnect { return scheme == "https" }
        let recordPath = record.pathAndQuery.isEmpty ? "/" : record.pathAndQuery
        return record.methodLower == method && recordPath == pathAndQuery
    }
}

public struct ComposeEndpoint: Equatable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }
}

public enum ComposeSender {
    static let skippedHeaders: Set<String> = CurlBuilder.skippedHeaders.union(["host"])

    public static let proxyConnectFailure = "Proxy không mở được kết nối tới server. Xem flow CONNECT để biết lý do."
    public static let loopbackNote = "macOS gửi thẳng request loopback, không qua proxy. Đã đổi host thành localhost. để request đi qua proxy."

    static func isLoopback(_ host: String) -> Bool {
        let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return lower == "localhost" || lower == "::1" || (lower.hasPrefix("127.") && lower.split(separator: ".").count == 4 && lower.split(separator: ".").allSatisfy { Int($0) != nil })
    }

    public static func routedThroughProxy(_ request: URLRequest) -> (URLRequest, rewritten: Bool) {
        guard let url = request.url, url.scheme?.lowercased() == "http", let host = url.host, isLoopback(host), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return (request, false) }
        components.host = "localhost."
        guard let rewritten = components.url else { return (request, false) }
        var copy = request
        copy.url = rewritten
        return (copy, true)
    }

    public static func session(proxy: ComposeEndpoint, anchors: [Data]) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: proxy.host,
            kCFNetworkProxiesHTTPPort as String: proxy.port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: proxy.host,
            kCFNetworkProxiesHTTPSPort as String: proxy.port,
            kCFNetworkProxiesExceptionsList as String: [String](),
            kCFNetworkProxiesExcludeSimpleHostnames as String: 0,
        ]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration, delegate: ComposeSessionDelegate(anchors: anchors), delegateQueue: nil)
    }

    public static func send(_ request: URLRequest, proxy: ComposeEndpoint, anchors: [Data]) async -> ComposeOutcome {
        let session = session(proxy: proxy, anchors: anchors)
        defer { session.invalidateAndCancel() }
        let started = ContinuousClock.now
        do {
            let (data, response) = try await session.data(for: request)
            let elapsed = ContinuousClock.now - started
            let milliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return .response(status: status, bytes: data.count, milliseconds: milliseconds)
        } catch let error as NSError where error.domain == kCFErrorDomainCFNetwork as String && error.code == 310 {
            return .failed(proxyConnectFailure)
        } catch let error as URLError where error.code == .timedOut {
            return .failed("Hết thời gian chờ sau " + NumberText.decimal(request.timeoutInterval, digits: 0) + " s")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public static func certificatesDER(pem: String) -> [Data] {
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        var result: [Data] = []
        var rest = Substring(pem)
        while let start = rest.range(of: begin), let stop = rest.range(of: end, range: start.upperBound..<rest.endIndex) {
            let body = rest[start.upperBound..<stop.lowerBound].filter { !$0.isWhitespace }
            if let data = Data(base64Encoded: String(body)) { result.append(data) }
            rest = rest[stop.upperBound...]
        }
        return result
    }
}

final class ComposeSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let anchors: [Data]

    init(anchors: [Data]) {
        self.anchors = anchors
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              !anchors.isEmpty
        else { return (.performDefaultHandling, nil) }
        guard Self.trusts(trust, anchors: anchors) else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    static func trusts(_ trust: SecTrust, anchors: [Data]) -> Bool {
        let certificates = anchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        SecTrustSetAnchorCertificates(trust, certificates as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, false)
        return SecTrustEvaluateWithError(trust, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

@Observable
@MainActor
public final class ComposeModel {
    public var draft = ComposeDraft()
    public internal(set) var history: [ComposeHistoryEntry] = []
    public internal(set) var activeEntry: UUID?
    public var error: String?
    public private(set) var note: String?
    @ObservationIgnored public var endpoint: () -> ComposeEndpoint? = { nil }
    @ObservationIgnored public var anchors: () -> [Data] = { [] }
    @ObservationIgnored public var onSend: ((ComposeTarget) -> Void)?
    @ObservationIgnored public var openWindow: (() -> Void)?
    @ObservationIgnored public var historyLimit = 50

    public init() {}

    public var isSending: Bool {
        history.contains { $0.outcome == .sending }
    }

    public var lastOutcome: ComposeOutcome? {
        activeEntry.flatMap { id in history.first { $0.id == id }?.outcome }
    }

    public func newDraft() {
        draft = ComposeDraft()
        error = nil
        activeEntry = nil
        openWindow?()
    }

    public func load(_ flow: Flow) {
        draft = ComposeDraft(flow: flow)
        error = nil
        activeEntry = nil
        openWindow?()
    }

    public func restore(_ entry: ComposeHistoryEntry) {
        draft = entry.draft
        error = nil
        activeEntry = entry.id
    }

    @discardableResult
    public func send() async -> ComposeOutcome? {
        await send(draft)
    }

    @discardableResult
    public func resend(_ flow: Flow) async -> ComposeOutcome? {
        var copy = ComposeDraft(flow: flow)
        if copy.bodyMode == .json {
            copy.bodyMode = .text
            copy.bodyText = String(decoding: flow.requestBody, as: UTF8.self)
        }
        return await send(copy)
    }

    @discardableResult
    public func send(_ draft: ComposeDraft) async -> ComposeOutcome? {
        error = nil
        note = nil
        var request: URLRequest
        do {
            let routed = ComposeSender.routedThroughProxy(try draft.makeRequest())
            request = routed.0
            if routed.rewritten { note = ComposeSender.loopbackNote }
        } catch {
            self.error = error.localizedDescription
            return nil
        }
        guard let proxy = endpoint() else {
            error = ComposeError.proxyNotRunning.localizedDescription
            return nil
        }
        let entry = ComposeHistoryEntry(id: UUID(), date: Date(), draft: draft, outcome: .sending)
        history.insert(entry, at: 0)
        if history.count > historyLimit { history.removeLast(history.count - historyLimit) }
        activeEntry = entry.id
        if let target = ComposeTarget(request: request) { onSend?(target) }
        let outcome = await ComposeSender.send(request, proxy: proxy, anchors: anchors())
        if let index = history.firstIndex(where: { $0.id == entry.id }) { history[index].outcome = outcome }
        return outcome
    }
}
