import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import os

public actor NIOProxyServer: ProxyServer {
    private static let logger = Logger(subsystem: "proxy_woman", category: "NIOProxyServer")
    private static let maxBodyBytes = 64 * 1024 * 1024
    static let eventBufferLimit = 4096
    static let webSocketBufferLimit = 128

    public nonisolated let events: AsyncStream<FlowEvent>
    private let continuation: AsyncStream<FlowEvent>.Continuation
    private let ruleEngine: RuleEngine
    private let breakpointCenter: BreakpointCenter
    public nonisolated let breakpointHits: AsyncStream<BreakpointHit>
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

    public init(
        upstreamConnectTimeout: Duration = .seconds(10),
        upstreamReadTimeout: Duration = .seconds(30),
        clientHelloTimeout: Duration = .seconds(10),
        sslProxying: SSLProxyingConfiguration? = nil,
        rules: RuleSet = RuleSet(),
        breakpointTimeout: Duration = .seconds(300)
    ) {
        ruleEngine = RuleEngine(rules)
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
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try HTTPProxyHandler.addHTTPServerHandlers(
                        to: channel.pipeline.syncOperations,
                        makeHandler: { eofReader in
                            HTTPProxyHandler(
                                events: sink,
                                rules: ruleEngine,
                                mapRemoteTLS: mapRemoteTLS,
                                breakpoints: breakpointCenter,
                                maxBodyBytes: Self.maxBodyBytes,
                                timeouts: timeouts,
                                lifecycle: lifecycle,
                                eofReader: eofReader,
                                mode: .forwardProxy(interceptor),
                                clientResolver: clientResolver
                            )
                        },
                        maxBodyBytes: Self.maxBodyBytes
                    )
                }
            }
        do {
            let channel = try await bootstrap.bind(host: host, port: port).get()
            self.group = group
            self.channel = channel
            let boundPort = channel.localAddress?.port ?? port
            Self.logger.notice("listening on \(host, privacy: .public):\(boundPort)")
            return boundPort
        } catch {
            try? await group.shutdownGracefully()
            throw error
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
        breakpointCenter.cancelAll()
        let channel = channel
        let group = group
        self.channel = nil
        self.group = nil
        try? await channel?.close()
        try await group?.shutdownGracefully()
        continuation.finish()
        webSocketContinuation.finish()
        Self.logger.notice("stopped")
    }
}
