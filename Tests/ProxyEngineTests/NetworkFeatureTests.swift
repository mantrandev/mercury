import Certificates
import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import ProxyEngine
import Testing

final class ProxyAuthRequiredHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n")), promise: nil)
    }
}

final class RawBlastHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    let size: Int

    init(size: Int) {
        self.size = size
    }

    func channelActive(context: ChannelHandlerContext) {
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(repeating: 0x41, count: size))).assumeIsolated().whenComplete { _ in
            context.close(promise: nil)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {}
}

final class FakeSOCKSAuthProxy: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private enum Stage {
        case greeting
        case auth
        case request
        case relaying
    }

    private var stage = Stage.greeting
    private var buffer = ByteBuffer()

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        while true {
            switch stage {
            case .greeting:
                guard let header = buffer.getBytes(at: buffer.readerIndex, length: 2),
                      let methods = buffer.getBytes(at: buffer.readerIndex + 2, length: Int(header[1])) else { return }
                buffer.moveReaderIndex(forwardBy: 2 + methods.count)
                context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: [0x05, methods.contains(0x02) ? 0x02 : 0xFF])), promise: nil)
                stage = .auth
            case .auth:
                guard let header = buffer.getBytes(at: buffer.readerIndex, length: 2),
                      let user = buffer.getString(at: buffer.readerIndex + 2, length: Int(header[1])),
                      let passLength = buffer.getInteger(at: buffer.readerIndex + 2 + Int(header[1]), as: UInt8.self),
                      let pass = buffer.getString(at: buffer.readerIndex + 3 + Int(header[1]), length: Int(passLength)) else { return }
                buffer.moveReaderIndex(forwardBy: 3 + user.utf8.count + pass.utf8.count)
                let ok = user == "alice" && pass == "secret"
                context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: [0x01, ok ? 0x00 : 0x01])), promise: nil)
                guard ok else {
                    context.close(promise: nil)
                    return
                }
                stage = .request
            case .request:
                guard let header = buffer.getBytes(at: buffer.readerIndex, length: 5) else { return }
                let length = header[3] == 0x03 ? 1 + Int(header[4]) : 4
                guard let request = buffer.readBytes(length: 4 + length + 2) else { return }
                let host = header[3] == 0x03 ? String(decoding: request[5..<(4 + length)], as: UTF8.self) : ""
                guard host != "refuse.test" else {
                    context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: [0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0])), promise: nil)
                    context.close(promise: nil)
                    return
                }
                context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: [0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 80])), promise: nil)
                stage = .relaying
            case .relaying:
                guard String(buffer: buffer).contains("\r\n\r\n") else { return }
                buffer.clear()
                let body = "via-fake-socks"
                context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"))).assumeIsolated().whenComplete { _ in
                    context.close(promise: nil)
                }
                return
            }
        }
    }
}

final class RawHTTP10Handler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    let size: Int
    private var answered = false

    init(size: Int) {
        self.size = size
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !answered else { return }
        answered = true
        var response = ByteBuffer(string: "HTTP/1.0 200 OK\r\nContent-Length: \(size)\r\n\r\n")
        response.writeRepeatingByte(0x43, count: size)
        context.writeAndFlush(wrapOutboundOut(response)).assumeIsolated().whenComplete { _ in
            context.close(promise: nil)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct NetworkFeatureTests {
    private func elapsed(_ work: () async throws -> Void) async rethrows -> Duration {
        let clock = ContinuousClock()
        let start = clock.now
        try await work()
        return clock.now - start
    }

    private func startedProxy(network: NetworkSettings, sslProxying: SSLProxyingConfiguration? = nil, group: EventLoopGroup) async throws -> (NIOProxyServer, Int) {
        let proxy = NIOProxyServer(sslProxying: sslProxying, network: network)
        return (proxy, try await proxy.start(host: "127.0.0.1", port: 0))
    }

    @Test func downloadAndUploadThroughputMatchProfile() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let download = try await startServer(group: group) { BulkHandler(responseSize: 400_000) }
        let upload = try await startServer(group: group) { BulkHandler(responseSize: 0) }
        let downloadPort = try #require(download.localAddress?.port)
        let uploadPort = try #require(upload.localAddress?.port)
        let profile = NetworkProfile(name: "test", downloadKbps: 1600, uploadKbps: 800)
        let (proxy, proxyPort) = try await startedProxy(network: NetworkSettings(networkConditions: [NetworkConditionRule(name: "all", profile: profile)]), group: group)

        let downTime = try await elapsed {
            let raw = try await sendRaw("GET http://127.0.0.1:\(downloadPort)/big HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
            #expect(raw.utf8.count > 400_000)
        }
        #expect(downTime > .milliseconds(1600) && downTime < .milliseconds(2400), "download \(downTime)")

        let body = String(repeating: "u", count: 200_000)
        let upTime = try await elapsed {
            let raw = try await sendRaw(
                "POST http://127.0.0.1:\(uploadPort)/up HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body,
                toPort: proxyPort,
                group: group
            )
            #expect(raw.hasSuffix("received=200000"))
        }
        #expect(upTime > .milliseconds(1600) && upTime < .milliseconds(2400), "upload \(upTime)")
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.stages.first { $0.kind == .upstream }?.detail?.contains("mạng test") == true)

        try await proxy.stop()
        try await download.close().checkedGet()
        try await upload.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func latencyLossAndMatcherAreApplied() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let port = try #require(upstream.localAddress?.port)
        let base = "http://127.0.0.1:\(port)"
        let (proxy, proxyPort) = try await startedProxy(network: NetworkSettings(networkConditions: [
            NetworkConditionRule(name: "slow", matcher: RuleMatcher(pattern: "\(base)/slow"), profile: NetworkProfile(name: "slow", latencyMs: 400)),
            NetworkConditionRule(name: "dead", matcher: RuleMatcher(pattern: "\(base)/dead"), profile: .fullLoss),
        ]), group: group)

        let fast = try await elapsed {
            _ = try await sendRaw("GET \(base)/fast HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        }
        let slow = try await elapsed {
            _ = try await sendRaw("GET \(base)/slow HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        }
        #expect(slow > .milliseconds(380) && slow - fast > .milliseconds(300), "fast \(fast) slow \(slow)")

        let (deadChannel, deadResponse) = try await openRaw("GET \(base)/dead HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        await #expect(throws: TestTimeout.self) {
            _ = try await value(of: deadResponse, within: .seconds(1))
        }
        try? await deadChannel.close().checkedGet()

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func throttledDownloadFromClosingServer() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(RawHTTP10Handler(size: 400_000)) }
            }
            .bind(host: "127.0.0.1", port: 0).checkedGet()
        let port = try #require(upstream.localAddress?.port)
        let (proxy, proxyPort) = try await startedProxy(
            network: NetworkSettings(networkConditions: [NetworkConditionRule(name: "all", profile: NetworkProfile(name: "t", downloadKbps: 1600))]),
            group: group
        )
        let duration = try await elapsed {
            let raw = try await sendRaw("GET http://127.0.0.1:\(port)/big HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
            #expect(raw.utf8.count > 400_000)
        }
        #expect(duration > .milliseconds(1600) && duration < .milliseconds(2400), "closing \(duration)")
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func tunnelIsShapedToo() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(RawBlastHandler(size: 300_000)) }
            }
            .bind(host: "127.0.0.1", port: 0).checkedGet()
        let port = try #require(upstream.localAddress?.port)
        let (proxy, proxyPort) = try await startedProxy(
            network: NetworkSettings(networkConditions: [NetworkConditionRule(name: "all", profile: NetworkProfile(name: "t", downloadKbps: 1600))]),
            group: group
        )
        let duration = try await elapsed {
            let raw = try await sendRaw("CONNECT 127.0.0.1:\(port) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", toPort: proxyPort, group: group)
            #expect(raw.utf8.count > 300_000)
        }
        #expect(duration > .milliseconds(1200) && duration < .milliseconds(1800), "tunnel \(duration)")
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func dnsOverrideAppliesToPlainAndDecryptedTraffic() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let plain = try await startUpstream(group: group)
        let plainPort = try #require(plain.localAddress?.port)
        let pki = try TestPKI()
        let secure = try await startTLSUpstream(group: group, context: try pki.serverContext(host: "spoof.test"))
        let securePort = try #require(secure.localAddress?.port)
        let authority = try CertificateAuthority.makeInMemory()
        let (proxy, proxyPort) = try await startedProxy(
            network: NetworkSettings(dnsOverrides: [DNSOverride(hostPattern: "*.test", address: "127.0.0.1")]),
            sslProxying: SSLProxyingConfiguration(hostPatterns: ["spoof.test"], certificates: authority, upstreamTrustRootsDER: [try pki.caDER]),
            group: group
        )

        let raw = try await sendRaw("GET http://api.test:\(plainPort)/x HTTP/1.1\r\nHost: api.test\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(raw.hasSuffix("uri=/x host=api.test:\(plainPort) body="))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.stages.first { $0.kind == .upstream }?.detail?.contains("DNS api.test → 127.0.0.1") == true)

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "spoof.test:\(securePort)", group: group)
        let response = try await sendHTTPSRequest(
            over: tunnel.channel,
            serverName: "spoof.test",
            path: "/tls",
            tls: try clientContext(trusting: [try NIOSSLCertificate(bytes: Array(try authority.certificateDER), format: .der)])
        )
        #expect(response.head.status.code == 201)
        #expect(response.body.map { String(buffer: $0) }?.hasSuffix("uri=/tls host=spoof.test body=") == true)

        try? await tunnel.channel.close().checkedGet()
        try await proxy.stop()
        try await plain.close().checkedGet()
        try await secure.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test(arguments: [ExternalProxyKind.http, .socks5])
    func externalProxyChainsTraffic(kind: ExternalProxyKind) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let port = try #require(upstream.localAddress?.port)
        let (outer, outerPort) = try await startedProxy(network: NetworkSettings(socks: SOCKSSettings(isEnabled: true, port: 0)), group: group)
        let outerProbe = await outer.socksPort
        let outerSocks = try #require(outerProbe)
        let external = ExternalProxy(kind: kind, host: "127.0.0.1", port: kind == .http ? outerPort : outerSocks, bypassHosts: ["localhost"])
        let (proxy, proxyPort) = try await startedProxy(network: NetworkSettings(externalProxy: external), group: group)

        let raw = try await sendRaw("GET http://127.0.0.1:\(port)/chained HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.stages.first { $0.kind == .upstream }?.detail?.contains("qua proxy ngoài \(kind.rawValue)://127.0.0.1") == true)
        let outerFlow = try #require(await nextFlow(of: outer.events).completed)
        #expect(outerFlow.request.method == (kind == .http ? "GET" : "CONNECT"))
        #expect(outerFlow.request.rawURL == (kind == .http ? "http://127.0.0.1:\(port)/chained" : "127.0.0.1:\(port)"))

        let bypassed = try await sendRaw("GET http://localhost:\(port)/direct HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(bypassed.hasPrefix("HTTP/1.1 201 Created\r\n"))
        let direct = try #require(await nextFlow(of: proxy.events).completed)
        #expect(direct.stages.first { $0.kind == .upstream }?.detail?.contains("proxy ngoài") == false)

        try await proxy.stop()
        try await outer.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func externalProxyFailuresHaveClearCodes() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let authServer = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(ProxyAuthRequiredHandler()) }
            }
            .bind(host: "127.0.0.1", port: 0).checkedGet()
        let authPort = try #require(authServer.localAddress?.port)
        let dead = try await startUpstream(group: group)
        let deadPort = try #require(dead.localAddress?.port)
        try await dead.close().checkedGet()

        for (port, code) in [(authPort, "external_proxy_auth_failed"), (deadPort, "external_proxy_unreachable")] {
            let (proxy, proxyPort) = try await startedProxy(
                network: NetworkSettings(externalProxy: ExternalProxy(kind: .http, host: "127.0.0.1", port: port, username: "u", password: "p")),
                group: group
            )
            let raw = try await sendRaw("GET http://example.invalid/ HTTP/1.1\r\nHost: example.invalid\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
            #expect(raw.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))
            let flow = try #require(await nextFlow(of: proxy.events).completed)
            #expect(flow.failureCode == code)
            try await proxy.stop()
        }
        try await authServer.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func socksExternalProxyAuthenticatesAndReportsFailures() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let fake = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(FakeSOCKSAuthProxy()) }
            }
            .bind(host: "127.0.0.1", port: 0).checkedGet()
        let fakePort = try #require(fake.localAddress?.port)
        let cases: [(String, String, Int, String?)] = [
            ("secret", "ok.test", 200, nil),
            ("wrong", "ok.test", 502, "external_proxy_auth_failed"),
            ("secret", "refuse.test", 502, "external_proxy_refused"),
        ]
        for (password, host, status, code) in cases {
            let external = ExternalProxy(kind: .socks5, host: "127.0.0.1", port: fakePort, username: "alice", password: password)
            let (proxy, proxyPort) = try await startedProxy(network: NetworkSettings(externalProxy: external), group: group)
            let raw = try await sendRaw("GET http://\(host)/x HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
            #expect(raw.hasPrefix("HTTP/1.1 \(status) "))
            if code == nil {
                #expect(raw.hasSuffix("via-fake-socks"))
            }
            let flow = try #require(await nextFlow(of: proxy.events).completed)
            #expect(flow.failureCode == code)
            try await proxy.stop()
        }
        try await fake.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func socksServerWorksWithCurlForTunnelAndDecryptedHTTPS() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let upstream = try await startTLSUpstream(group: group, context: try pki.serverContext(host: "localhost"))
        let port = try #require(upstream.localAddress?.port)
        let authority = try CertificateAuthority.makeInMemory()
        let (proxy, _) = try await startedProxy(
            network: NetworkSettings(socks: SOCKSSettings(isEnabled: true, port: 0)),
            sslProxying: SSLProxyingConfiguration(hostPatterns: ["localhost"], certificates: authority, upstreamTrustRootsDER: [try pki.caDER]),
            group: group
        )
        let probe = await proxy.socksPort
        let socksPort = try #require(probe)
        let caFile = FileManager.default.temporaryDirectory.appending(path: "pw-socks-ca-\(UUID().uuidString).pem")
        defer { try? FileManager.default.removeItem(at: caFile) }
        try authority.certificatePEM.write(to: caFile, atomically: true, encoding: .utf8)

        let result = try await runCurl([
            "-s", "--http1.1", "--socks5-hostname", "127.0.0.1:\(socksPort)", "--cacert", caFile.path,
            "-w", "\n%{http_code}", "https://localhost:\(port)/via-socks",
        ])
        #expect(result.lines.last == "201")
        #expect(result.lines.first?.contains("uri=/via-socks host=localhost") == true)
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .decrypted)
        #expect(flow.stages.first { $0.kind == .detectProtocol }?.detail == "SOCKS5 CONNECT")

        await proxy.updateSSLHostPatterns([])
        let tunneled = try await runCurl([
            "-s", "-o", "/dev/null", "--socks5-hostname", "127.0.0.1:\(socksPort)", "-k", "-w", "%{http_code}", "https://localhost:\(port)/plain",
        ])
        #expect(tunneled.lines == ["201"])
        let tunnelFlow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(tunnelFlow.reason == .tunneledNotInSSLList)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func reverseProxyForwardsToHTTPSTargetAndRulesApply() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let upstream = try await startTLSUpstream(group: group, context: try pki.serverContext(host: "localhost"))
        let port = try #require(upstream.localAddress?.port)
        let rule = ReverseProxyRule(listenPort: 0, target: "https://localhost:\(port)")
        let (proxy, _) = try await startedProxy(
            network: NetworkSettings(reverseProxies: [rule]),
            sslProxying: SSLProxyingConfiguration(hostPatterns: [], certificates: try CertificateAuthority.makeInMemory(), upstreamTrustRootsDER: [try pki.caDER]),
            group: group
        )
        let reversePort = try #require(await proxy.reverseProxyPort(for: rule.id))

        let raw = try await sendRaw("GET /api?x=1 HTTP/1.1\r\nHost: 127.0.0.1:\(reversePort)\r\nConnection: close\r\n\r\n", toPort: reversePort, group: group)
        #expect(raw.hasSuffix("uri=/api?x=1 host=localhost:\(port) body="))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.request.rawURL == "https://localhost:\(port)/api?x=1")

        await proxy.updateRules(RuleSet(rules: [Rule(name: "deny", matcher: RuleMatcher(pattern: "https://localhost:\(port)/secret"), action: .block(.default))]))
        let blocked = try await sendRaw("GET /secret HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: reversePort, group: group)
        #expect(blocked.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }
}
