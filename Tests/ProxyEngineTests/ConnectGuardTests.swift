import Certificates
import Domain
import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import os
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ConnectGuardTests {
    private func makeProxy(patterns: [String], helloTimeout: Duration = .seconds(10), upstreamTrust: [Data]) async throws -> (NIOProxyServer, Int) {
        let proxy = NIOProxyServer(
            clientHelloTimeout: helloTimeout,
            sslProxying: SSLProxyingConfiguration(
                hostPatterns: patterns,
                certificates: try CertificateAuthority.makeInMemory(),
                upstreamTrustRootsDER: upstreamTrust
            )
        )
        return (proxy, try await proxy.start(host: "127.0.0.1", port: 0))
    }

    private func waitForClose(_ channel: Channel) async throws {
        let closed = channel.eventLoop.makePromise(of: Void.self)
        channel.closeFuture.cascade(to: closed)
        try await value(of: closed.futureResult, within: .seconds(3))
    }

    @Test(arguments: [(["127.0.0.1"], "127.0.0.1"), (["localhost"], "localhost")])
    func clientClosingBeforeClientHelloIsRecordedAndReleased(patterns: [String], host: String) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let received = group.next().makePromise(of: Void.self)
        let upstreamClosed = group.next().makePromise(of: Void.self)
        let upstream = try await startHalfCloseUpstreamTracking(group: group, accepted: received, closed: upstreamClosed)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let (proxy, proxyPort) = try await makeProxy(patterns: patterns, upstreamTrust: [])

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "\(host):\(upstreamPort)", group: group)
        #expect(tunnel.reply.hasPrefix("HTTP/1.1 200 "))
        try await tunnel.channel.close().checkedGet()

        let flow = try #require(await nextFlow(of: proxy.events, within: .seconds(3)).completed)
        #expect(flow.reason == .clientCancelled)
        #expect(flow.failure == "client đóng kết nối trước ClientHello (client_closed)")
        #expect(flow.stages.dropLast().last?.kind == .readSNI)
        #expect(flow.stages.dropLast().last?.outcome == .failed)
        try await value(of: upstreamClosed.futureResult, within: .seconds(3))

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func clientHalfClosingBeforeClientHelloGetsDisconnected() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let received = group.next().makePromise(of: Void.self)
        let upstreamClosed = group.next().makePromise(of: Void.self)
        let upstream = try await startHalfCloseUpstreamTracking(group: group, accepted: received, closed: upstreamClosed)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let (proxy, proxyPort) = try await makeProxy(patterns: ["*"], upstreamTrust: [])

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "localhost:\(upstreamPort)", group: group)
        try await tunnel.channel.close(mode: .output).checkedGet()
        try await waitForClose(tunnel.channel)

        let flow = try #require(await nextFlow(of: proxy.events, within: .seconds(3)).completed)
        #expect(flow.reason == .clientCancelled)
        try await value(of: upstreamClosed.futureResult, within: .seconds(3))

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func silentClientTimesOutWaitingForClientHello() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let received = group.next().makePromise(of: Void.self)
        let upstreamClosed = group.next().makePromise(of: Void.self)
        let upstream = try await startHalfCloseUpstreamTracking(group: group, accepted: received, closed: upstreamClosed)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let (proxy, proxyPort) = try await makeProxy(patterns: ["*"], helloTimeout: .milliseconds(300), upstreamTrust: [])

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "localhost:\(upstreamPort)", group: group)
        try await waitForClose(tunnel.channel)

        let flow = try #require(await nextFlow(of: proxy.events, within: .seconds(3)).completed)
        #expect(flow.failure == "quá hạn chờ ClientHello (client_hello_timeout)")
        try await value(of: upstreamClosed.futureResult, within: .seconds(3))

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func deadUpstreamWithSSLListReturns502BeforeTunnel() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let dead = try await startUpstream(group: group)
        let deadPort = try #require(dead.localAddress?.port)
        try await dead.close().checkedGet()
        let (proxy, proxyPort) = try await makeProxy(patterns: ["*"], upstreamTrust: [])

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "127.0.0.1:\(deadPort)", group: group)
        #expect(tunnel.reply.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))
        #expect(tunnel.reply.contains("proxy_woman: không kết nối được upstream (connection_refused)"))

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .upstreamUnreachable)
        #expect(flow.response?.statusCode == 502)

        try await proxy.stop()
        try await group.shutdownGracefully()
    }

    @Test func plainHTTPInsideInterceptedConnectIsTunneled() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let upstream = try await startTLSUpstream(group: group, context: try pki.serverContext(host: "localhost"))
        let upstreamPort = try #require(upstream.localAddress?.port)
        let (proxy, proxyPort) = try await makeProxy(patterns: ["*"], upstreamTrust: [try pki.caDER])

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "localhost:\(upstreamPort)", group: group)
        try await tunnel.channel.writeAndFlush(ByteBuffer(string: "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")).checkedGet()

        let flow = try #require(await nextFlow(of: proxy.events, within: .seconds(3)).completed)
        #expect(flow.reason == .tunneledNotInSSLList)
        #expect(flow.stages.contains { $0.detail == "client gửi HTTP thường qua CONNECT, không phải TLS, chuyển sang tunnel" })

        try? await tunnel.channel.close().checkedGet()
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func stoppingProxyMarksOpenTunnelAsStopped() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startHalfCloseUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "127.0.0.1:\(upstreamPort)", group: group)
        #expect(tunnel.reply.hasPrefix("HTTP/1.1 200 Connection Established\r\n"))
        try await tunnel.channel.writeAndFlush(ByteBuffer(string: "data")).checkedGet()
        try await Task.sleep(for: .milliseconds(100))
        try await proxy.stop()

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .tunneledNotInSSLList)
        #expect(flow.failure == "proxy đã dừng (proxy_stopped)")

        try? await tunnel.channel.close().checkedGet()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ConnectRoutingTests {
    @Test(arguments: ["localhost", "127.0.0.1"])
    func serverSpeaksFirstThroughUnmatchedHostWithSSLList(host: String) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startBannerUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(sslProxying: SSLProxyingConfiguration(
            hostPatterns: ["example.com"],
            certificates: try CertificateAuthority.makeInMemory()
        ))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "CONNECT \(host):\(upstreamPort) HTTP/1.1\r\nHost: \(host):\(upstreamPort)\r\n\r\n",
            toPort: proxyPort,
            group: group
        )
        #expect(raw.hasPrefix("HTTP/1.1 200 Connection Established\r\n"))
        #expect(raw.hasSuffix("\r\n\r\n220 banner-from-server\r\n"))

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .tunneledNotInSSLList)
        #expect(flow.stages.map(\.kind) == [.accept, .detectProtocol, .connect, .sslDecision, .tunnel, .record])

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func ipConnectWithoutMatchingPatternTunnelsImmediately() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let upstream = try await startTLSUpstream(group: group, context: try pki.serverContext(host: "localhost"))
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(sslProxying: SSLProxyingConfiguration(
            hostPatterns: ["example.com"],
            certificates: try CertificateAuthority.makeInMemory()
        ))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "127.0.0.1:\(upstreamPort)", group: group)
        let response = try await sendHTTPSRequest(
            over: tunnel.channel,
            serverName: "localhost",
            path: "/via-ip",
            tls: try clientContext(trusting: [try pki.caNIOCertificate])
        )
        #expect(response.head.status.code == 201)
        try await tunnel.channel.close().checkedGet()

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .tunneledNotInSSLList)
        #expect(flow.stages.map(\.kind) == [.accept, .detectProtocol, .connect, .sslDecision, .tunnel, .record])

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ConnectUserInfoTests {
    @Test(arguments: [false, true])
    func connectWithUserInfoIsRejectedWithoutLeakingIt(sslList: Bool) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let proxy = sslList
            ? NIOProxyServer(sslProxying: SSLProxyingConfiguration(hostPatterns: ["*"], certificates: try CertificateAuthority.makeInMemory()))
            : NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "CONNECT user:s3cr3t@127.0.0.1:443 HTTP/1.1\r\nHost: user:s3cr3t@127.0.0.1:443\r\n\r\n",
            toPort: proxyPort,
            group: group
        )
        #expect(raw.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        #expect(!raw.contains("s3cr3t"))

        let pair = await nextFlow(of: proxy.events)
        let flow = try #require(pair.completed)
        #expect(flow.reason == .badRequest)
        #expect(flow.failure == "đích CONNECT không hợp lệ (userinfo)")
        for recorded in [pair.started, flow].compactMap({ $0 }) {
            let text = [
                recorded.request.rawURL ?? "",
                recorded.request.url.absoluteString,
                recorded.failure ?? "",
            ] + recorded.request.headers.map(\.value) + recorded.stages.compactMap(\.detail)
            #expect(!text.joined(separator: " ").contains("s3cr3t"))
            #expect(!text.joined(separator: " ").contains("user:"))
        }
        #expect(flow.request.rawURL == "127.0.0.1:443")

        try await proxy.stop()
        try await group.shutdownGracefully()
    }
}

final class BannerHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    func channelActive(context: ChannelHandlerContext) {
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "220 banner-from-server\r\n"))).assumeIsolated().whenComplete { _ in
            context.close(promise: nil)
        }
        context.fireChannelActive()
    }
}

func startBannerUpstream(group: EventLoopGroup) async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(BannerHandler())
            }
        }
        .bind(host: "127.0.0.1", port: 0)
        .checkedGet()
}

final class AcceptTrackingHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let accepted: EventLoopPromise<Void>
    private let closed: EventLoopPromise<Void>

    init(accepted: EventLoopPromise<Void>, closed: EventLoopPromise<Void>) {
        self.accepted = accepted
        self.closed = closed
    }

    func channelActive(context: ChannelHandlerContext) {
        accepted.succeed()
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, case .inputClosed = channelEvent {
            context.close(promise: nil)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        closed.succeed()
        context.fireChannelInactive()
    }
}

func startHalfCloseUpstreamTracking(
    group: EventLoopGroup,
    accepted: EventLoopPromise<Void>,
    closed: EventLoopPromise<Void>
) async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelOption(.allowRemoteHalfClosure, value: true)
        .childChannelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(AcceptTrackingHandler(accepted: accepted, closed: closed))
            }
        }
        .bind(host: "127.0.0.1", port: 0)
        .checkedGet()
}
