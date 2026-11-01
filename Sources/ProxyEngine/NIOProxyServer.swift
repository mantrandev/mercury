import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import os

public actor NIOProxyServer: ProxyServer {
    private static let logger = Logger(subsystem: "proxy_woman", category: "NIOProxyServer")
    private static let maxBodyBytes = 64 * 1024 * 1024

    public nonisolated let events: AsyncStream<FlowEvent>
    private let continuation: AsyncStream<FlowEvent>.Continuation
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
        sslProxying: SSLProxyingConfiguration? = nil
    ) {
        self.clientHelloTimeout = TimeAmount(clientHelloTimeout)
        (events, continuation) = AsyncStream.makeStream(of: FlowEvent.self)
        self.sslProxying = sslProxying
        self.upstreamConnectTimeout = TimeAmount(upstreamConnectTimeout)
        self.upstreamReadTimeout = TimeAmount(upstreamReadTimeout)
    }

    public func start(host: String, port: Int) async throws -> Int {
        let interceptor = try sslProxying.map { try TLSInterceptor(configuration: $0) }
        self.interceptor = interceptor
        let clientResolver = ClientAppResolver()
        let group = MultiThreadedEventLoopGroup(numberOfThreads: System.coreCount)
        let continuation = continuation
        let lifecycle = lifecycle
        let timeouts = HTTPProxyHandler.Timeouts(
            connect: upstreamConnectTimeout,
            read: upstreamReadTimeout,
            clientHello: clientHelloTimeout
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
                                events: continuation,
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
        let channel = channel
        let group = group
        self.channel = nil
        self.group = nil
        try? await channel?.close()
        try await group?.shutdownGracefully()
        continuation.finish()
        Self.logger.notice("stopped")
    }
}
