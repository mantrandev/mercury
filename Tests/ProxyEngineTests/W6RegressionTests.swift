import Certificates
import Domain
import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP1
import NIOPosix
import NIOSSL
@testable import ProxyEngine
import Testing

final class PathBulkHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    let size: Int

    init(size: Int) {
        self.size = size
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .end = unwrapInboundIn(data) else { return }
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: HTTPHeaders([("content-length", String(size))])))), promise: nil)
        context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(repeating: 0x44, count: size)))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }
}

final class ConnectRefusingProxy: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private var buffer = ByteBuffer()

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        let text = String(buffer: buffer)
        guard let end = text.range(of: "\r\n\r\n") else { return }
        let lines = text[..<end.lowerBound].components(separatedBy: "\r\n")
        let requestLine = lines.first ?? ""
        if requestLine.hasPrefix("CONNECT ") {
            context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")), promise: nil)
            return
        }
        let authorization = lines.first { $0.lowercased().hasPrefix("proxy-authorization:") } ?? "none"
        let host = lines.first { $0.lowercased().hasPrefix("host:") } ?? "none"
        let body = "\(requestLine)|\(authorization)|\(host)"
        let response = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: response))).assumeIsolated().whenComplete { _ in
            context.close(promise: nil)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct W6RegressionTests {
    private func elapsed(_ work: () async throws -> Void) async rethrows -> Duration {
        let clock = ContinuousClock()
        let start = clock.now
        try await work()
        return clock.now - start
    }

    private func throttled(_ profile: NetworkProfile, pattern: String? = nil) -> NetworkSettings {
        NetworkSettings(networkConditions: [NetworkConditionRule(name: "t", matcher: pattern.map { RuleMatcher(pattern: $0) }, profile: profile)])
    }

    @Test func socksConnectionsThatNeverFinishTheHandshakeAreClosed() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let proxy = NIOProxyServer(clientHelloTimeout: .milliseconds(300), network: NetworkSettings(socks: SOCKSSettings(isEnabled: true, port: 0)))
        _ = try await proxy.start(host: "127.0.0.1", port: 0)
        let socksPort = try #require(await proxy.socksPort)
        for _ in 0..<10 {
            let channel = try await ClientBootstrap(group: group).connect(host: "127.0.0.1", port: socksPort).checkedGet()
            try await channel.close().checkedGet()
        }
        let partial = try await ClientBootstrap(group: group).connect(host: "127.0.0.1", port: socksPort).checkedGet()
        try await partial.writeAndFlush(ByteBuffer(bytes: [0x05])).checkedGet()
        try await partial.close().checkedGet()
        let idle = try await ClientBootstrap(group: group).connect(host: "127.0.0.1", port: socksPort).checkedGet()
        let halfClosed = try await ClientBootstrap(group: group)
            .channelOption(.allowRemoteHalfClosure, value: true)
            .connect(host: "127.0.0.1", port: socksPort).checkedGet()
        try await halfClosed.close(mode: .output).checkedGet()
        var remaining = try await liveTCPSockets(onPorts: [socksPort])
        for _ in 0..<20 where !remaining.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            remaining = try await liveTCPSockets(onPorts: [socksPort])
        }
        #expect(remaining.isEmpty, "\(remaining.joined(separator: "\n"))")
        #expect(!idle.isActive)
        try? await halfClosed.close().checkedGet()
        try await proxy.stop()
        try await group.shutdownGracefully()
    }

    @Test func smallUploadSentWithTheHeadIsThrottled() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startServer(group: group) { BulkHandler(responseSize: 0) }
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(network: throttled(NetworkProfile(name: "up", uploadKbps: 400)))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let body = String(repeating: "u", count: 100_000)
        let duration = try await elapsed {
            let raw = try await sendRaw(
                "POST http://127.0.0.1:\(port)/up HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body,
                toPort: proxyPort,
                group: group
            )
            #expect(raw.hasSuffix("received=100000"))
        }
        #expect(duration > .milliseconds(1600) && duration < .milliseconds(2400), "\(duration)")
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func parallelConnectionsShareOneBucket() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let upstream = try await startServer(group: group) { PathBulkHandler(size: 200_000) }
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(network: throttled(NetworkProfile(name: "down", downloadKbps: 1600)))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let request = "GET http://127.0.0.1:\(port)/p HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
        let duration = try await elapsed {
            async let first = sendRaw(request, toPort: proxyPort, group: group)
            async let second = sendRaw(request, toPort: proxyPort, group: group)
            let results = try await [first, second]
            #expect(results.allSatisfy { $0.utf8.count > 200_000 })
        }
        #expect(duration > .milliseconds(1600) && duration < .milliseconds(2600), "\(duration)")
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func urlPatternThrottleAppliesToDecryptedHTTPS() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let tls = try pki.serverContext(host: "localhost")
        let upstream = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls))
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(PathBulkHandler(size: 200_000))
                }
            }
            .bind(host: "127.0.0.1", port: 0).checkedGet()
        let port = try #require(upstream.localAddress?.port)
        let authority = try CertificateAuthority.makeInMemory()
        let proxy = NIOProxyServer(
            sslProxying: SSLProxyingConfiguration(hostPatterns: ["localhost"], certificates: authority, upstreamTrustRootsDER: [try pki.caDER]),
            network: throttled(NetworkProfile(name: "path", downloadKbps: 1600), pattern: "https://localhost:\(port)/slow*")
        )
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let caFile = FileManager.default.temporaryDirectory.appending(path: "pw-w6-ca-\(UUID().uuidString).pem")
        defer { try? FileManager.default.removeItem(at: caFile) }
        try authority.certificatePEM.write(to: caFile, atomically: true, encoding: .utf8)
        for (path, http2) in [("/slow", false), ("/slow2", true)] {
            let result = try await runCurl([
                "-s", "-o", "/dev/null", http2 ? "--http2" : "--http1.1", "--cacert", caFile.path, "-x", "http://127.0.0.1:\(proxyPort)",
                "-w", "%{http_code} %{time_total}", "https://localhost:\(port)\(path)",
            ])
            let parts = try #require(result.lines.first?.split(separator: " "))
            #expect(parts.first == "200")
            let seconds = Double(parts.last ?? "0") ?? 0
            #expect(seconds > 0.8 && seconds < 2.0, "\(path) \(seconds)")
        }
        let fast = try await runCurl([
            "-s", "-o", "/dev/null", "--cacert", caFile.path, "-x", "http://127.0.0.1:\(proxyPort)",
            "-w", "%{time_total}", "https://localhost:\(port)/fast",
        ])
        #expect((Double(fast.lines.first ?? "9") ?? 9) < 0.6)
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func plainHTTPThroughSocksWorksWhenHostIsInSSLList() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(
            sslProxying: SSLProxyingConfiguration(hostPatterns: ["*"], certificates: try CertificateAuthority.makeInMemory()),
            network: NetworkSettings(socks: SOCKSSettings(isEnabled: true, port: 0))
        )
        _ = try await proxy.start(host: "127.0.0.1", port: 0)
        let socksPort = try #require(await proxy.socksPort)
        let result = try await runCurl(["-s", "-w", "\n%{http_code}", "--socks5-hostname", "127.0.0.1:\(socksPort)", "http://localhost:\(port)/plain"])
        #expect(result.lines.last == "201")
        #expect(result.lines.first?.contains("uri=/plain") == true)
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .tunneledNotInSSLList)
        #expect(flow.failure == nil)
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func plainHTTPUsesAbsoluteFormThroughHTTPExternalProxy() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let fake = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(ConnectRefusingProxy()) }
            }
            .bind(host: "127.0.0.1", port: 0).checkedGet()
        let fakePort = try #require(fake.localAddress?.port)
        let external = ExternalProxy(kind: .http, host: "127.0.0.1", port: fakePort, username: "alice", password: "secret")
        let proxy = NIOProxyServer(network: NetworkSettings(externalProxy: external))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw("GET http://corp.test/a?b=1 HTTP/1.1\r\nHost: corp.test\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(raw.hasPrefix("HTTP/1.1 200 OK\r\n"))
        let token = Data("alice:secret".utf8).base64EncodedString()
        #expect(raw.hasSuffix("GET http://corp.test:80/a?b=1 HTTP/1.1|proxy-authorization: Basic \(token)|host: corp.test"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.failure == nil)
        #expect(!flow.request.headers.contains { $0.name.lowercased() == "proxy-authorization" })

        let tunnel = try await sendRaw("CONNECT corp.test:443 HTTP/1.1\r\nHost: corp.test:443\r\n\r\n", toPort: proxyPort, group: group)
        #expect(tunnel.hasPrefix("HTTP/1.1 502 "))
        let tunnelFlow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(tunnelFlow.failureCode == "external_proxy_refused")

        try await proxy.stop()
        try await fake.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func socksUpstreamSendsIPv6LiteralsAsAddressType4() throws {
        let channel = EmbeddedChannel()
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1080)).wait()
        let ready = channel.eventLoop.makePromise(of: Void.self)
        let proxy = ExternalProxy(kind: .socks5, host: "127.0.0.1", port: 1080)
        try channel.pipeline.syncOperations.addHandler(ExternalProxyHandshake(proxy: proxy, targetHost: "::1", targetPort: 443, promise: ready))
        let greeting = try #require(try channel.readOutbound(as: ByteBuffer.self))
        #expect(Array(greeting.readableBytesView) == [0x05, 0x01, 0x00])
        try channel.writeInbound(ByteBuffer(bytes: [0x05, 0x00]))
        let request = try #require(try channel.readOutbound(as: ByteBuffer.self))
        let bytes = Array(request.readableBytesView)
        #expect(bytes.count == 4 + 16 + 2)
        #expect(bytes[3] == 0x04)
        #expect(bytes[19] == 0x01)
        ready.fail(ChannelError.ioOnClosedChannel)
        _ = try? channel.finish()
    }

    @Test func plainHTTPThroughConnectTunnelWorksWhenHostIsInSSLList() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(sslProxying: SSLProxyingConfiguration(hostPatterns: ["*"], certificates: try CertificateAuthority.makeInMemory()))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let result = try await runCurl(["-s", "-p", "-x", "http://127.0.0.1:\(proxyPort)", "-w", "\n%{http_code}", "http://localhost:\(port)/tunneled"])
        #expect(result.lines.last == "201")
        #expect(result.lines.first?.contains("uri=/tunneled") == true)
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .tunneledNotInSSLList)
        #expect(flow.failure == nil)
        #expect(flow.stages.contains { $0.detail == "client gửi HTTP thường qua CONNECT, không phải TLS, chuyển sang tunnel" })
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func reverseProxyPointingAtItselfStops() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let probe = try await ServerBootstrap(group: group).bind(host: "127.0.0.1", port: 0).checkedGet()
        let port = try #require(probe.localAddress?.port)
        try await probe.close().checkedGet()
        let rule = ReverseProxyRule(listenPort: port, target: "http://127.0.0.1:\(port)")
        let proxy = NIOProxyServer(network: NetworkSettings(reverseProxies: [rule]))
        _ = try await proxy.start(host: "127.0.0.1", port: 0)
        #expect(await proxy.reverseProxyPort(for: rule.id) == port)
        let raw = try await sendRaw("GET /loop HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: port, group: group)
        #expect(raw.hasPrefix("HTTP/1.1 508 Loop Detected\r\n"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.failureCode == "reverse_proxy_loop")
        try await proxy.stop()
        try await group.shutdownGracefully()
    }
}
