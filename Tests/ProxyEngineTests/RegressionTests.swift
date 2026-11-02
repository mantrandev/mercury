import Domain
import Foundation
import NIOCore
import NIOPosix
import OSLog
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RegressionTests {
    @Test(arguments: [
        ("/a%20b", "/a%20b"),
        ("/caf%C3%A9", "/caf%C3%A9"),
        ("/x%2Fy", "/x%2Fy"),
        ("/dir/sub/", "/dir/sub/"),
        ("/a%20b/c%2Fd?q=%20x", "/a%20b/c%2Fd?q=%20x"),
        ("/a|b{c}", "/a%7Cb%7Bc%7D"),
    ])
    func keepsOriginFormPercentEncoded(path: String, expectedOriginForm: String) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "GET http://127.0.0.1:\(upstreamPort)\(path) HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\nConnection: close\r\n\r\n",
            toPort: proxyPort,
            group: group
        )

        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(raw.contains("method=GET uri=\(expectedOriginForm) host="))

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test(arguments: ["127.0.0.1", "::1"])
    func replacesHostHeaderWithTargetAuthority(bindHost: String) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group, host: bindHost)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let authority = bindHost.contains(":") ? "[\(bindHost)]:\(upstreamPort)" : "\(bindHost):\(upstreamPort)"
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "GET http://\(authority)/hostcheck HTTP/1.1\r\nHost: evil.test\r\nConnection: close\r\n\r\n",
            toPort: proxyPort,
            group: group
        )

        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(raw.hasSuffix("uri=/hostcheck host=\(authority) body="))

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func stripsHopByHopHeadersBothWays() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "GET http://127.0.0.1:\(upstreamPort)/hop HTTP/1.1\r\n"
                + "Host: 127.0.0.1:\(upstreamPort)\r\n"
                + "Proxy-Connection: keep-alive\r\n"
                + "Connection: close, X-Secret\r\n"
                + "X-Secret: s3cr3t\r\n"
                + "Keep-Alive: timeout=5\r\n"
                + "TE: trailers\r\n"
                + "Trailer: X-Checksum\r\n"
                + "Upgrade: websocket\r\n"
                + "Proxy-Authorization: Basic Zm9vOmJhcg==\r\n"
                + "Proxy-Authenticate: Basic\r\n"
                + "X-Keep: 1\r\n\r\n",
            toPort: proxyPort,
            group: group
        )

        let head = headerBlock(of: raw)
        let seenLine = try #require(head.components(separatedBy: "\r\n").first { $0.hasPrefix("x-seen-headers:") })
        let seen = Set(seenLine.dropFirst("x-seen-headers:".count).trimmingCharacters(in: .whitespaces).components(separatedBy: ","))
        #expect(seen.contains("x-keep"))
        #expect(seen.isDisjoint(with: ["proxy-connection", "x-secret", "keep-alive", "te", "trailer", "upgrade", "proxy-authorization", "proxy-authenticate", "transfer-encoding"]))
        #expect(seen.contains("connection"))
        #expect(head.contains("x-upstream: echo"))
        for leaked in ["x-private:", "proxy-authenticate:", "upgrade:", "keep-alive:", "connection: x-private"] {
            #expect(!head.contains(leaked), "client saw \(leaked)")
        }

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func closesUpstreamWhenClientDisconnects() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let received = group.next().makePromise(of: Void.self)
        let closed = group.next().makePromise(of: Void.self)
        let upstream = try await startHangingUpstream(group: group, received: received, closed: closed)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let (client, _) = try await openRaw(
            "GET http://127.0.0.1:\(upstreamPort)/hang HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\n\r\n",
            toPort: proxyPort,
            group: group
        )
        try await value(of: received.futureResult, within: .seconds(5))
        try await client.close().checkedGet()

        await #expect(throws: Never.self) {
            try await value(of: closed.futureResult, within: .seconds(3))
        }

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func clientClosingRightAfterRequestStillEmitsFlow() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let received = group.next().makePromise(of: Void.self)
        let closed = group.next().makePromise(of: Void.self)
        let upstream = try await startHangingUpstream(group: group, received: received, closed: closed)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let (client, _) = try await openRaw(
            "GET http://127.0.0.1:\(upstreamPort)/gone HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\n\r\n",
            toPort: proxyPort,
            group: group
        )
        try await client.close().checkedGet()

        let pair = await nextFlow(of: proxy.events)
        received.succeed()
        closed.succeed()
        let flow = try #require(pair.completed)
        #expect(flow.response == nil)
        #expect(flow.failure?.isEmpty == false)
        #expect(flow.reason == .clientCancelled)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func stoppingProxyMarksInFlightFlowAsProxyStopped() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let received = group.next().makePromise(of: Void.self)
        let closed = group.next().makePromise(of: Void.self)
        let upstream = try await startHangingUpstream(group: group, received: received, closed: closed)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        _ = try await openRaw(
            "GET http://127.0.0.1:\(upstreamPort)/hang HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\n\r\n",
            toPort: proxyPort,
            group: group
        )
        try await value(of: received.futureResult, within: .seconds(5))
        try await proxy.stop()

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.failure == "proxy đã dừng (proxy_stopped)", "got \(String(describing: flow.failure)) reason \(flow.reason)")
        try await value(of: closed.futureResult, within: .seconds(5))

        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func displayURLDropsUserInfoAndKeepsRawPercents() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        _ = try await sendRaw(
            "GET http://user:pw@127.0.0.1:\(upstreamPort)/100%/x%zz HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\nConnection: close\r\n\r\n",
            toPort: proxyPort,
            group: group
        )

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.request.rawURL == "http://127.0.0.1:\(upstreamPort)/100%/x%zz")
        #expect(flow.request.url.user == nil)
        #expect(!flow.request.url.absoluteString.contains("pw@"))

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func malformedRequestLineEmitsBadRequestFlow() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "GET http://127.0.0.1/caf\u{E9} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            toPort: proxyPort,
            group: group
        )

        #expect(raw.hasPrefix("HTTP/1.1 400 "))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .badRequest)
        #expect(flow.response?.statusCode == 400)
        #expect(flow.failure?.hasPrefix("request sai cú pháp: ") == true)

        try await proxy.stop()
        try await group.shutdownGracefully()
    }

    @Test func successfulFlowIsLoggedAtNoticeLevel() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let marker = "notice-\(UUID().uuidString)"
        let since = Date()

        _ = try await sendRaw(
            "GET http://127.0.0.1:\(upstreamPort)/\(marker) HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\nConnection: close\r\n\r\n",
            toPort: proxyPort,
            group: group
        )
        try await Task.sleep(for: .milliseconds(200))

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(at: store.position(date: since.addingTimeInterval(-1)))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == "proxy_woman" && $0.category == "HTTPProxyHandler" && $0.composedMessage.contains(marker) }
        #expect(entries.contains { $0.level == .notice && $0.composedMessage.contains("201") })

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }
    @Test func upstreamReadTimeoutReturns504AndEmitsFailure() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let received = group.next().makePromise(of: Void.self)
        let closed = group.next().makePromise(of: Void.self)
        let upstream = try await startHangingUpstream(group: group, received: received, closed: closed)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(upstreamReadTimeout: .milliseconds(300))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "GET http://127.0.0.1:\(upstreamPort)/slow HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\n\r\n",
            toPort: proxyPort,
            group: group
        )

        #expect(raw.hasPrefix("HTTP/1.1 504 Gateway Timeout\r\n"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.response?.statusCode == 504)
        #expect(flow.failure?.isEmpty == false)
        #expect(flow.reason == .upstreamTimeout)
        #expect(flow.stages.map(\.kind) == [.accept, .detectProtocol, .interceptors, .upstream, .record])
        #expect(flow.stages.first { $0.kind == .upstream }?.outcome == .failed)
        await #expect(throws: Never.self) {
            try await value(of: closed.futureResult, within: .seconds(3))
        }

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    enum FailingRequest: String, CaseIterable, Sendable {
        case badConnectTarget
        case originForm
        case unreachable
    }

    @Test(arguments: FailingRequest.allCases)
    func failedRequestEmitsFlowWithStatusAndReason(kind: FailingRequest) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let request: String
        let expectedStatus: Int
        let expectedReason: FlowReason
        switch kind {
        case .badConnectTarget:
            request = "CONNECT :443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n"
            expectedStatus = 400
            expectedReason = .badRequest
        case .originForm:
            request = "GET / HTTP/1.1\r\nHost: example.com\r\n\r\n"
            expectedStatus = 400
            expectedReason = .badRequest
        case .unreachable:
            let dead = try await startUpstream(group: group)
            let deadPort = try #require(dead.localAddress?.port)
            try await dead.close().checkedGet()
            request = "GET http://127.0.0.1:\(deadPort)/ HTTP/1.1\r\nHost: 127.0.0.1:\(deadPort)\r\n\r\n"
            expectedStatus = 502
            expectedReason = .upstreamUnreachable
        }

        let raw = try await sendRaw(request, toPort: proxyPort, group: group)

        #expect(raw.hasPrefix("HTTP/1.1 \(expectedStatus) "))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.response?.statusCode == expectedStatus)
        #expect(flow.failure?.isEmpty == false)
        #expect(flow.reason == expectedReason)
        #expect(flow.stages.first?.kind == .accept)
        #expect(flow.stages.last?.kind == .record)
        #expect(flow.stages.contains { $0.outcome == .failed })

        try await proxy.stop()
        try await group.shutdownGracefully()
    }
}
