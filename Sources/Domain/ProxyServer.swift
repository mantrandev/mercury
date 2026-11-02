import Foundation

public protocol ProxyServer: Sendable {
    var events: AsyncStream<FlowEvent> { get }
    func start(host: String, port: Int) async throws -> Int
    func stop() async throws
    func updateSSLHostPatterns(_ patterns: [String]) async
    func updateRules(_ ruleSet: RuleSet) async
    var breakpointHits: AsyncStream<BreakpointHit> { get }
    func resolveBreakpoint(_ id: UUID, _ decision: BreakpointDecision) async
    var webSocketMessages: AsyncStream<(flowID: UUID, message: WebSocketMessage)> { get }
    func updateNetworkSettings(_ settings: NetworkSettings) async
    func updateRemoteAccess(_ settings: RemoteAccessSettings) async
    var remoteAccessRequests: AsyncStream<RemoteAccessRequest> { get }
    func approveRemote(ip: String) async
    func denyRemote(ip: String) async
    func runScript(_ rule: ScriptRule, on flow: Flow) async -> ScriptDryRunResult
}

extension ProxyServer {
    public func updateSSLHostPatterns(_ patterns: [String]) async {}
    public func updateRules(_ ruleSet: RuleSet) async {}

    public var breakpointHits: AsyncStream<BreakpointHit> {
        AsyncStream { $0.finish() }
    }

    public func resolveBreakpoint(_ id: UUID, _ decision: BreakpointDecision) async {}

    public var webSocketMessages: AsyncStream<(flowID: UUID, message: WebSocketMessage)> {
        AsyncStream { $0.finish() }
    }

    public func updateNetworkSettings(_ settings: NetworkSettings) async {}
    public func updateRemoteAccess(_ settings: RemoteAccessSettings) async {}

    public var remoteAccessRequests: AsyncStream<RemoteAccessRequest> {
        AsyncStream { $0.finish() }
    }

    public func approveRemote(ip: String) async {}
    public func denyRemote(ip: String) async {}

    public func runScript(_ rule: ScriptRule, on flow: Flow) async -> ScriptDryRunResult {
        ScriptDryRunResult(
            request: flow.request,
            requestBody: flow.requestBody,
            response: flow.response,
            responseBody: flow.response == nil ? nil : flow.responseBody,
            error: "proxy này không hỗ trợ chạy thử script"
        )
    }
}
