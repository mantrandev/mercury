import Domain
import Foundation
import NIOCore
import NIOPosix
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct NIOProxyServerTests {
    @Test func forwardsPlainHTTPRequestAndEmitsFlow() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let url = "http://127.0.0.1:\(upstreamPort)/hello?x=1"
        let raw = try await sendRaw(
            "POST \(url) HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\nProxy-Connection: keep-alive\r\nContent-Length: 4\r\nConnection: close\r\n\r\nping",
            toPort: proxyPort,
            group: group
        )

        let expectedBody = "method=POST uri=/hello?x=1 host=127.0.0.1:\(upstreamPort) body=ping"
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(raw.lowercased().contains("x-upstream: echo"))
        #expect(raw.hasSuffix("\r\n\r\n" + expectedBody))

        let pair = await nextFlow(of: proxy.events)
        let started = try #require(pair.started)
        let flow = try #require(pair.completed)
        #expect(started.id == flow.id)
        #expect(started.connectionID == flow.connectionID)
        #expect(started.response == nil)
        #expect(flow.reason == .plainHTTP)
        #expect(flow.stages.map(\.kind) == [.accept, .detectProtocol, .interceptors, .upstream, .record])
        #expect(flow.stages.map(\.outcome) == [.passed, .passed, .skipped, .passed, .passed])
        #expect(flow.stages.first { $0.kind == .upstream }?.duration != nil)
        #expect(flow.requestBody == Data("ping".utf8))
        #expect(flow.responseBody == Data(expectedBody.utf8))
        #expect(!flow.bodyTruncated)
        #expect(flow.request.method == "POST")
        #expect(flow.request.url.absoluteString == url)
        #expect(flow.response?.statusCode == 201)
        #expect(flow.failure == nil)
        #expect(flow.requestBodyBytes == 4)
        #expect(flow.responseBodyBytes == expectedBody.utf8.count)
        #expect(flow.durationMilliseconds >= 0)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func unreachableUpstreamReturns502() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let closed = try await startUpstream(group: group)
        let deadPort = try #require(closed.localAddress?.port)
        try await closed.close().checkedGet()
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "GET http://127.0.0.1:\(deadPort)/ HTTP/1.1\r\nHost: 127.0.0.1:\(deadPort)\r\n\r\n",
            toPort: proxyPort,
            group: group
        )

        #expect(raw.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))

        try await proxy.stop()
        try await group.shutdownGracefully()
    }
}
