import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import os
import Scripting

public actor NIOProxyServer: ProxyServer {
    private static let logger = Logger(subsystem: "mercury", category: "NIOProxyServer")
    private static let maxBodyBytes = 64 * 1024 * 1024
    static let eventBufferLimit = 4096
    static let webSocketBufferLimit = 128

    public nonisolated let events: AsyncStream<FlowEvent>
    private let continuation: AsyncStream<FlowEvent>.Continuation
    private let ruleEngine: RuleEngine
    private let breakpointCenter: BreakpointCenter
    public nonisolated let breakpointHits: AsyncStream<BreakpointHit>
    public nonisolated let remoteAccessRequests: AsyncStream<RemoteAccessRequest>
    nonisolated let remoteGate: RemoteAccessGate
    private nonisolated let scriptHost = ScriptHost()
    private nonisolated let dryRunHost = ScriptHost()
    private var wildcardChannel: Channel?
    private var reconciling = false
    private var reconcileAgain = false
    public nonisolated let webSocketMessages: AsyncStream<(flowID: UUID, message: WebSocketMessage)>
    private let webSocketContinuation: AsyncStream<(flowID: UUID, message: WebSocketMessage)>.Continuation
    private let breakpointTimeout: TimeAmount
    private var group: MultiThreadedEventLoopGroup?
    private var channel: Channel?
    private let lifecycle = ProxyLifecycle()

    private let upstreamConnectTimeout: TimeAmount
    private let upstreamReadTimeout: TimeAmount
    private let clientHelloTimeout: TimeAmount
    private var sslProxying: SSLProxyingConfiguration?
    private var interceptor: TLSInterceptor?
    private let networkPolicy: NetworkPolicy
    private var factory: HandlerFactory?
    private var bindHost = "127.0.0.1"
    private var proxyPort: Int?
    private var socksChannel: Channel?
    private var reverseChannels: [UUID: (rule: ReverseProxyRule, channel: Channel)] = [:]

    struct HandlerFactory: Sendable {
        let sink: FlowSink
        let rules: RuleEngine
        let scripts: ScriptHost
        let network: NetworkPolicy
        let mapRemoteTLS: NIOSSLContext?
        let breakpoints: BreakpointCenter
        let timeouts: HTTPProxyHandler.Timeouts
        let lifecycle: ProxyLifecycle
        let clientResolver: ClientAppResolver
        let interceptor: TLSInterceptor?
        let maxBodyBytes: Int
        let remoteGate: RemoteAccessGate
        let certificatePage: CertificatePage

        func make(
            eofReader: ClientEOFReader?,
            reverse: HTTPProxyHandler.ReverseProxyTarget? = nil,
            socks: Bool = false,
            remote: RemoteAccessGate.Verdict? = nil
        ) -> HTTPProxyHandler {
            HTTPProxyHandler(
                events: sink,
                rules: rules,
                scripts: scripts,
                network: network,
                mapRemoteTLS: mapRemoteTLS,
                breakpoints: breakpoints,
                maxBodyBytes: maxBodyBytes,
                timeouts: timeouts,
                lifecycle: lifecycle,
                eofReader: eofReader,
                mode: reverse.map { .reverse($0) } ?? .forwardProxy(interceptor),
                clientResolver: clientResolver,
                socksMode: socks,
                remote: remote,
                certificatePage: certificatePage
            )
        }
    }

    public init(
        upstreamConnectTimeout: Duration = .seconds(10),
        upstreamReadTimeout: Duration = .seconds(30),
        clientHelloTimeout: Duration = .seconds(10),
        sslProxying: SSLProxyingConfiguration? = nil,
        rules: RuleSet = RuleSet(),
        breakpointTimeout: Duration = .seconds(300),
        network: NetworkSettings = NetworkSettings(),
        remoteAccess: RemoteAccessSettings = RemoteAccessSettings()
    ) {
        let gate = RemoteAccessGate(remoteAccess)
        remoteGate = gate
        remoteAccessRequests = gate.requests
        ruleEngine = RuleEngine(rules)
        networkPolicy = NetworkPolicy(network, trustRootsDER: sslProxying?.upstreamTrustRootsDER)
        let center = BreakpointCenter()
        breakpointCenter = center
        breakpointHits = center.hits
        (webSocketMessages, webSocketContinuation) = AsyncStream.makeStream(
            of: (flowID: UUID, message: WebSocketMessage).self,
            bufferingPolicy: .bufferingNewest(Self.webSocketBufferLimit)
        )
        self.breakpointTimeout = TimeAmount(breakpointTimeout)
        self.clientHelloTimeout = TimeAmount(clientHelloTimeout)
        (events, continuation) = AsyncStream.makeStream(of: FlowEvent.self, bufferingPolicy: .bufferingNewest(Self.eventBufferLimit))
        self.sslProxying = sslProxying
        self.upstreamConnectTimeout = TimeAmount(upstreamConnectTimeout)
        self.upstreamReadTimeout = TimeAmount(upstreamReadTimeout)
    }

    public func start(host: String, port: Int) async throws -> Int {
        let interceptor = try sslProxying.map { try TLSInterceptor(configuration: $0) }
        self.interceptor = interceptor
        let clientResolver = ClientAppResolver()
        let ruleEngine = ruleEngine
        let breakpointCenter = breakpointCenter
        var mapRemoteClient = TLSConfiguration.makeClientConfiguration()
        mapRemoteClient.applicationProtocols = ["http/1.1"]
        let mapRemoteTLS = try interceptor?.upstreamContext ?? NIOSSLContext(configuration: mapRemoteClient)
        let group = MultiThreadedEventLoopGroup(numberOfThreads: System.coreCount)
        let sink = FlowSink(continuation, webSocket: webSocketContinuation)
        let lifecycle = lifecycle
        let timeouts = HTTPProxyHandler.Timeouts(
            connect: upstreamConnectTimeout,
            read: upstreamReadTimeout,
            clientHello: clientHelloTimeout,
            breakpoint: breakpointTimeout
        )
        let factory = HandlerFactory(
            sink: sink,
            rules: ruleEngine,
            scripts: scriptHost,
            network: networkPolicy,
            mapRemoteTLS: mapRemoteTLS,
            breakpoints: breakpointCenter,
            timeouts: timeouts,
            lifecycle: lifecycle,
            clientResolver: clientResolver,
            interceptor: interceptor,
            maxBodyBytes: Self.maxBodyBytes,
            remoteGate: remoteGate,
            certificatePage: CertificatePage(provider: sslProxying?.certificates)
        )
        self.factory = factory
        let bootstrap = Self.httpBootstrap(group: group, factory: factory, reverse: nil)
        do {
            let channel = try await bootstrap.bind(host: host, port: port).checkedValue()
            self.group = group
            self.channel = channel
            let boundPort = channel.localAddress?.port ?? port
            bindHost = host
            proxyPort = boundPort
            Self.logger.notice("listening on \(host, privacy: .public):\(boundPort)")
            await reconcileListeners()
            return boundPort
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
    }

    public var remoteAccessListening: Bool {
        wildcardChannel != nil || (channel != nil && (bindHost == "0.0.0.0" || bindHost == "::"))
    }

    public var socksPort: Int? {
        socksChannel?.localAddress?.port
    }

    public func reverseProxyPort(for id: UUID) -> Int? {
        reverseChannels[id]?.channel.localAddress?.port
    }

    public func updateNetworkSettings(_ settings: NetworkSettings) async {
        networkPolicy.update(settings)
        for issue in networkPolicy.clientCertificateIssues {
            Self.logger.error("client certificate skipped: \(issue, privacy: .public)")
        }
        await reconcileListeners()
        Self.logger.notice("network settings updated")
    }

    private static func httpBootstrap(group: EventLoopGroup, factory: HandlerFactory, reverse: HTTPProxyHandler.ReverseProxyTarget?) -> ServerBootstrap {
        ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                let remote = factory.remoteGate.verdict(for: channel.remoteAddress)
                return channel.eventLoop.makeCompletedFuture {
                    try HTTPProxyHandler.addHTTPServerHandlers(
                        to: channel.pipeline.syncOperations,
                        makeHandler: { eofReader in factory.make(eofReader: eofReader, reverse: reverse, remote: remote) },
                        maxBodyBytes: factory.maxBodyBytes
                    )
                }
            }
    }

    public func updateRemoteAccess(_ settings: RemoteAccessSettings) async {
        remoteGate.update(settings)
        await reconcileListeners()
        Self.logger.notice("remote access \(settings.isEnabled ? "on" : "off", privacy: .public), \(settings.allowedClients.count) allowed entries")
    }

    public nonisolated func runScript(_ rule: ScriptRule, on flow: Flow) async -> ScriptDryRunResult {
        let request = ScriptMessage(
            method: flow.request.method,
            url: flow.request.rawURL ?? flow.request.url.absoluteString,
            headers: flow.request.headers,
            body: flow.requestBody
        )
        let host = dryRunHost
        let requestResult = await withCheckedContinuation { continuation in
            host.onRequest(rule, request: request) { continuation.resume(returning: $0) }
        }
        let editedRequest = requestResult.message ?? request
        var logs = flow.bodyTruncated ? ["[chạy thử] body trong flow đã bị cắt ở \(Flow.maxStoredBodyBytes / 1024 / 1024) MB"] : []
        logs += requestResult.logs
        var head = flow.request
        head.method = editedRequest.method ?? head.method
        head.headers = editedRequest.headers
        if let text = editedRequest.url, text != request.url, let url = URL(string: text) {
            head.url = url
            head.rawURL = text
        }
        var result = ScriptDryRunResult(
            request: head,
            requestBody: editedRequest.body,
            response: flow.response,
            responseBody: flow.response == nil ? nil : flow.responseBody,
            requestChanges: requestResult.changed,
            logs: logs,
            error: requestResult.error
        )
        guard requestResult.error == nil, let response = flow.response else { return result }
        let message = ScriptMessage(status: response.statusCode, headers: response.headers, body: flow.responseBody)
        let responseResult = await withCheckedContinuation { continuation in
            host.onResponse(rule, request: editedRequest, response: message) { continuation.resume(returning: $0) }
        }
        result.logs += responseResult.logs
        result.error = responseResult.error
        result.responseChanges = responseResult.changed
        if let edited = responseResult.message {
            result.response = HTTPResponseHead(statusCode: edited.status ?? response.statusCode, headers: edited.headers)
            result.responseBody = edited.body
        }
        return result
    }

    public func approveRemote(ip: String) async {
        remoteGate.approve(ip)
        Self.logger.notice("remote device approved: \(ip, privacy: .public)")
    }

    public func denyRemote(ip: String) async {
        remoteGate.deny(ip)
        Self.logger.notice("remote device denied: \(ip, privacy: .public)")
    }

    private func reconcileListeners() async {
        if reconciling {
            reconcileAgain = true
            return
        }
        reconciling = true
        repeat {
            reconcileAgain = false
            await reconcileOnce()
        } while reconcileAgain
        reconciling = false
    }

    private func reconcileOnce() async {
        guard let group, let factory, let proxyPort else { return }
        let wantsWildcard = remoteGate.settings.isEnabled && bindHost != "0.0.0.0" && bindHost != "::"
        if !wantsWildcard, let wildcardChannel {
            try? await wildcardChannel.close().checkedValue()
            self.wildcardChannel = nil
        }
        if wantsWildcard, wildcardChannel == nil {
            do {
                wildcardChannel = try await Self.httpBootstrap(group: group, factory: factory, reverse: nil).bind(host: "0.0.0.0", port: proxyPort).checkedValue()
                Self.logger.notice("remote access listening on 0.0.0.0:\(proxyPort)")
            } catch {
                Self.logger.error("remote access listener failed on 0.0.0.0:\(proxyPort): \(String(describing: error), privacy: .public)")
            }
        }
        let settings = networkPolicy.settings
        let wantedSocksPort = settings.socks.isEnabled ? (settings.socks.port ?? proxyPort + 1) : nil
        if let socksChannel, wantedSocksPort == nil || (settings.socks.port.map { $0 != 0 } == true && socksChannel.localAddress?.port != wantedSocksPort) {
            try? await socksChannel.close().checkedValue()
            self.socksChannel = nil
        }
        if let wantedSocksPort, socksChannel == nil {
            do {
                socksChannel = try await ServerBootstrap(group: group)
                    .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                    .childChannelOption(.allowRemoteHalfClosure, value: true)
                    .childChannelInitializer { channel in
                        channel.eventLoop.makeCompletedFuture {
                            try channel.pipeline.syncOperations.addHandler(SOCKS5ServerHandler(handshakeTimeout: factory.timeouts.clientHello) {
                                factory.make(eofReader: nil, socks: true)
                            })
                        }
                    }
                    .bind(host: bindHost, port: wantedSocksPort)
                    .checkedValue()
                Self.logger.notice("SOCKS5 listening on \(self.bindHost, privacy: .public):\(wantedSocksPort)")
            } catch {
                Self.logger.error("SOCKS5 listener failed on \(wantedSocksPort): \(String(describing: error), privacy: .public)")
            }
        }
        let wanted = Dictionary(settings.reverseProxies.filter(\.isEnabled).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, entry) in reverseChannels where wanted[id] != entry.rule {
            try? await entry.channel.close().checkedValue()
            reverseChannels[id] = nil
        }
        for (id, rule) in wanted where reverseChannels[id] == nil {
            guard let target = HTTPProxyHandler.ReverseProxyTarget(rule) else {
                Self.logger.error("reverse proxy target is invalid: \(rule.target, privacy: .public)")
                continue
            }
            do {
                let channel = try await Self.httpBootstrap(group: group, factory: factory, reverse: target).bind(host: bindHost, port: rule.listenPort).checkedValue()
                reverseChannels[id] = (rule, channel)
                Self.logger.notice("reverse proxy \(rule.listenPort) → \(rule.target, privacy: .public)")
            } catch {
                Self.logger.error("reverse proxy listener failed on \(rule.listenPort): \(String(describing: error), privacy: .public)")
            }
        }
    }

    public func resolveBreakpoint(_ id: UUID, _ decision: BreakpointDecision) async {
        breakpointCenter.resolve(id, decision)
    }

    public func updateRules(_ ruleSet: RuleSet) async {
        ruleEngine.update(ruleSet)
        Self.logger.notice("rules updated: \(ruleSet.rules.filter(\.isEnabled).count) enabled, allow list \(ruleSet.allowListEnabled ? "on" : "off", privacy: .public)")
    }

    public func updateSSLHostPatterns(_ patterns: [String]) async {
        guard sslProxying != nil else {
            Self.logger.error("ignoring SSL host update: proxy was created without a CA")
            return
        }
        sslProxying?.hostPatterns = patterns
        interceptor?.updatePatterns(patterns)
        Self.logger.notice("SSL proxying list now: \(patterns.joined(separator: ", "), privacy: .public)")
    }

    public func stop() async throws {
        lifecycle.markStopping()
        try? await wildcardChannel?.close().checkedValue()
        wildcardChannel = nil
        try? await socksChannel?.close().checkedValue()
        socksChannel = nil
        for entry in reverseChannels.values {
            try? await entry.channel.close().checkedValue()
        }
        reverseChannels.removeAll()
        breakpointCenter.cancelAll()
        let channel = channel
        let group = group
        self.channel = nil
        self.group = nil
        try? await channel?.close().checkedValue()
        try await group?.shutdownGracefully()
        continuation.finish()
        webSocketContinuation.finish()
        Self.logger.notice("stopped")
    }
}
