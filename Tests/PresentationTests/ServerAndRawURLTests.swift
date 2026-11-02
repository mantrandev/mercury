import Domain
import Foundation
import Presentation
import Testing

actor FakeProxyServer: ProxyServer {
    nonisolated let events: AsyncStream<FlowEvent>
    nonisolated let continuation: AsyncStream<FlowEvent>.Continuation
    nonisolated let hits: AsyncStream<BreakpointHit>
    nonisolated let hitContinuation: AsyncStream<BreakpointHit>.Continuation
    private(set) var resolutions: [BreakpointDecision] = []
    private(set) var resolvedIDs: [UUID] = []

    nonisolated var breakpointHits: AsyncStream<BreakpointHit> { hits }
    nonisolated let webSocketStream: AsyncStream<(flowID: UUID, message: WebSocketMessage)>
    nonisolated let webSocketContinuation: AsyncStream<(flowID: UUID, message: WebSocketMessage)>.Continuation
    nonisolated var webSocketMessages: AsyncStream<(flowID: UUID, message: WebSocketMessage)> { webSocketStream }

    func resolveBreakpoint(_ id: UUID, _ decision: BreakpointDecision) async {
        resolvedIDs.append(id)
        resolutions.append(decision)
    }
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var patternUpdates: [[String]] = []

    init() {
        (events, continuation) = AsyncStream.makeStream(of: FlowEvent.self)
        (hits, hitContinuation) = AsyncStream.makeStream(of: BreakpointHit.self)
        (webSocketStream, webSocketContinuation) = AsyncStream.makeStream(of: (flowID: UUID, message: WebSocketMessage).self)
        (remoteStream, remoteContinuation) = AsyncStream.makeStream(of: RemoteAccessRequest.self)
    }

    func start(host: String, port: Int) async throws -> Int {
        startCount += 1
        return port == 0 ? 50_000 : port
    }

    func stop() async throws {
        stopCount += 1
        continuation.finish()
    }

    func updateSSLHostPatterns(_ patterns: [String]) async {
        patternUpdates.append(patterns)
    }

    private(set) var networkUpdates: [NetworkSettings] = []
    private(set) var remoteUpdates: [RemoteAccessSettings] = []
    private(set) var approvedIPs: [String] = []
    private(set) var deniedIPs: [String] = []
    nonisolated let remoteStream: AsyncStream<RemoteAccessRequest>
    nonisolated let remoteContinuation: AsyncStream<RemoteAccessRequest>.Continuation
    nonisolated var remoteAccessRequests: AsyncStream<RemoteAccessRequest> { remoteStream }

    func updateRemoteAccess(_ settings: RemoteAccessSettings) async {
        remoteUpdates.append(settings)
    }

    func approveRemote(ip: String) async {
        approvedIPs.append(ip)
    }

    func denyRemote(ip: String) async {
        deniedIPs.append(ip)
    }

    private(set) var scriptRuns: [(ScriptRule, Flow)] = []

    func runScript(_ rule: ScriptRule, on flow: Flow) async -> ScriptDryRunResult {
        scriptRuns.append((rule, flow))
        var request = flow.request
        request.headers.append(HTTPHeader(name: "X-Debug", value: "1"))
        var response = flow.response
        response?.statusCode = 299
        return ScriptDryRunResult(
            request: request,
            requestBody: Data(#"{"coupon":"FALL26"}"#.utf8),
            response: response,
            responseBody: nil,
            requestChanges: ["headers", "body"],
            responseChanges: ["status"],
            logs: ["onRequest " + flow.request.method, "error: sample"],
            error: rule.source.contains("throw") ? "Error: boom, dòng 1" : nil
        )
    }

    func updateNetworkSettings(_ settings: NetworkSettings) async {
        networkUpdates.append(settings)
    }
}

@MainActor
final class FactoryLog {
    var calls: [(patterns: [String], server: FakeProxyServer)] = []
    var saved: [String]?
}

@MainActor
struct ServerRestartTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func enableDecryptionUpdatesPatternsWithoutRestartingServer() async throws {
        let log = FactoryLog()
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.onPatternsChanged = { log.saved = $0 }
        model.start(patterns: ["*.acme.dev"], host: "127.0.0.1", port: 9091) { patterns in
            let server = FakeProxyServer()
            log.calls.append((patterns, server))
            return server
        }
        try await waitUntil { model.proxyState == .running(host: "127.0.0.1", port: 9091) }
        #expect(log.calls.count == 1)
        #expect(log.calls[0].patterns == ["*.acme.dev"])

        await model.enableDecryption(for: "Maps.Apple.com")
        let server = log.calls[0].server
        #expect(log.calls.count == 1)
        #expect(await server.stopCount == 0)
        #expect(await server.startCount == 1)
        #expect(await server.patternUpdates == [["*.acme.dev", "maps.apple.com"]])
        #expect(model.sslPatterns == ["*.acme.dev", "maps.apple.com"])
        #expect(log.saved == ["*.acme.dev", "maps.apple.com"])
        #expect(model.notice == "Đã bật giải mã cho maps.apple.com. Áp dụng cho kết nối mới.")
        #expect(model.proxyState == .running(host: "127.0.0.1", port: 9091))

        server.continuation.yield(.completed(makeFlow(url: "https://maps.apple.com/tiles", reason: .decrypted)))
        try await waitUntil { model.totalCount == 1 }
        #expect(model.totalCount == 1)

        await model.enableDecryption(for: "maps.apple.com")
        #expect(await server.patternUpdates.count == 1)
    }
}

struct RawURLTests {
    private func head(_ method: String, _ url: String, raw: String?) -> HTTPRequestHead {
        HTTPRequestHead(method: method, url: URL(string: url)!, headers: [], rawURL: raw)
    }

    @Test func connectAuthority() {
        let parts = RawURLParts(request: head("CONNECT", "https://example.com:443", raw: "example.com:443"))
        #expect(parts.host == "example.com")
        #expect(parts.port == 443)
        #expect(parts.pathAndQuery == "")
        #expect(parts.display == "example.com:443")
    }

    @Test func absoluteFormKeepsPercentEncoding() {
        let raw = "http://Example.com:8080/a%2Fb/%7Euser?q=%20x&y=%2B"
        let parts = RawURLParts(request: head("GET", "http://example.com:8080/a%2Fb/~user?q=%20x&y=+", raw: raw))
        #expect(parts.scheme == "http")
        #expect(parts.host == "Example.com")
        #expect(parts.port == 8080)
        #expect(parts.pathAndQuery == "/a%2Fb/%7Euser?q=%20x&y=%2B")
        #expect(parts.display == raw)
    }

    @Test func originFormUsesURLForAuthority() {
        let parts = RawURLParts(request: head("GET", "https://api.acme.dev/v1/x?y=%41", raw: "/v1/x?y=%41"))
        #expect(parts.host == "api.acme.dev")
        #expect(parts.pathAndQuery == "/v1/x?y=%41")
        #expect(parts.display == "https://api.acme.dev/v1/x?y=%41")
    }

    @Test func missingRawFallsBackToURL() {
        let parts = RawURLParts(request: head("GET", "http://example.com/a?b=1", raw: nil))
        #expect(parts.host == "example.com")
        #expect(parts.pathAndQuery == "/a?b=1")
        #expect(parts.display == "http://example.com/a?b=1")
    }

    @Test func ipv6Authority() {
        let parts = RawURLParts(request: head("GET", "http://[::1]:3000/", raw: "http://[::1]:3000/health"))
        #expect(parts.host == "::1")
        #expect(parts.port == 3000)
        #expect(parts.pathAndQuery == "/health")
    }

    @Test func recordUsesRawURLAndIgnoresConnectStatus() {
        var flow = makeFlow(method: "CONNECT", url: "https://maps.apple.com:443", status: 200, reason: .tunneledNotInSSLList)
        flow.request.rawURL = "maps.apple.com:443"
        let record = FlowRecord(number: 1, flow: flow, isCompleted: true)
        #expect(record.host == "maps.apple.com")
        #expect(record.port == 443)
        #expect(record.displayURL == "maps.apple.com:443")
        #expect(record.statusClass == nil)
        #expect(!FilterState(tokens: [.status(.s2xx)]).matches(record))
        #expect(FilterState(tokens: [.pipeline(.tunnel)]).matches(record))

        var get = makeFlow(url: "http://example.com/a%2Fb", reason: .plainHTTP)
        get.request.rawURL = "http://example.com/a%2Fb?x=%20"
        let getRecord = FlowRecord(number: 2, flow: get, isCompleted: true)
        #expect(getRecord.pathAndQuery == "/a%2Fb?x=%20")
        #expect(FilterState(searchText: "x=%20").matches(getRecord))
    }
}

@MainActor
struct ClientAppTests {
    private let brave = ClientApp(pid: 1, name: "Brave Browser Helper", bundleIdentifier: "com.brave.Browser", bundlePath: "/Applications/Brave Browser.app")
    private let curl = ClientApp(pid: 2, name: "curl", executablePath: "/usr/bin/curl")

    private func flow(_ url: String, method: String = "GET", reason: FlowReason = .decrypted, client: ClientApp?) -> FlowEvent {
        var flow = makeFlow(method: method, url: url, status: method == "CONNECT" ? nil : 200, reason: reason)
        flow.client = client
        return .completed(flow)
    }

    @Test func groupsByMainAppAndFiltersByAppScopes() {
        let model = WorkspaceModel()
        model.ingest([
            flow("https://api.acme.dev/a", client: brave),
            flow("https://cdn.acme.dev/b", client: brave),
            flow("https://maps.apple.com:443", method: "CONNECT", reason: .tunneledNotInSSLList, client: brave),
            flow("http://example.com/", reason: .plainHTTP, client: curl),
            flow("http://example.org/", reason: .plainHTTP, client: nil),
        ])
        #expect(model.appGroups.map(\.key) == ["com.brave.Browser", "curl"])
        #expect(model.appGroups[0].name == "Brave Browser")
        #expect(model.appGroups[0].iconPath == "/Applications/Brave Browser.app")
        #expect(model.appGroups[0].domains.map(\.host) == ["acme.dev", "apple.com"])
        #expect(model.appGroups[1].iconPath == "/usr/bin/curl")
        model.filter.scope = .app("com.brave.Browser")
        #expect(model.visible.count == 3)
        model.filter.scope = .appDomain("com.brave.Browser", "apple.com")
        #expect(model.visible.count == 1)
        #expect(model.visible[0].isTunnel)
    }

    @Test func enableDecryptionForAppAddsEveryTunneledHostInOneUpdate() async throws {
        let log = FactoryLog()
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.start(patterns: [], host: "127.0.0.1", port: 9091) { patterns in
            let server = FakeProxyServer()
            log.calls.append((patterns, server))
            return server
        }
        for _ in 0..<200 where model.proxyState != .running(host: "127.0.0.1", port: 9091) {
            try await Task.sleep(for: .milliseconds(5))
        }
        model.ingest([
            flow("https://maps.apple.com:443", method: "CONNECT", reason: .tunneledNotInSSLList, client: brave),
            flow("https://tiles.apple.com:443", method: "CONNECT", reason: .tunneledNotInSSLList, client: brave),
            flow("https://api.acme.dev/a", client: brave),
            flow("https://other.dev:443", method: "CONNECT", reason: .tunneledNotInSSLList, client: curl),
        ])
        #expect(model.tunneledHostCount(forApp: "com.brave.Browser") == 2)
        await model.enableDecryption(forApp: "com.brave.Browser")
        #expect(log.calls.count == 1)
        #expect(await log.calls[0].server.stopCount == 0)
        #expect(await log.calls[0].server.patternUpdates == [["maps.apple.com", "tiles.apple.com"]])
        #expect(model.notice == "Đã bật giải mã cho 2 domain của Brave Browser. Áp dụng cho kết nối mới.")
    }
}
