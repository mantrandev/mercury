import Domain
import Foundation
import NIOCore
import NIOPosix
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct TunnelTests {
    @Test func tunnelsTLSToLocalServerWithoutDecrypting() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let upstream = try await startTLSUpstream(group: group, context: try pki.serverContext(host: "localhost"))
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "localhost:\(upstreamPort)", group: group)
        #expect(tunnel.reply.hasPrefix("HTTP/1.1 200 Connection Established\r\n"))
        let response = try await sendHTTPSRequest(
            over: tunnel.channel,
            serverName: "localhost",
            path: "/secret",
            tls: try clientContext(trusting: [try pki.caNIOCertificate])
        )
        #expect(response.head.status.code == 201)
        #expect(response.body.map { String(buffer: $0) }?.contains("uri=/secret") == true)
        try await tunnel.channel.close().checkedGet()

        let pair = await nextFlow(of: proxy.events)
        let started = try #require(pair.started)
        let flow = try #require(pair.completed)
        #expect(started.id == flow.id)
        #expect(started.reason == .tunneledNotInSSLList)
        #expect(flow.reason == .tunneledNotInSSLList)
        #expect(flow.request.method == "CONNECT")
        #expect(flow.request.url.host == "localhost")
        #expect(flow.request.url.port == upstreamPort)
        #expect(flow.response?.statusCode == 200)
        #expect(flow.stages.map(\.kind) == [.accept, .detectProtocol, .connect, .tunnel, .record])
        #expect(flow.stages.allSatisfy { $0.outcome == .passed })
        #expect(flow.requestBodyBytes > 0)
        #expect(flow.responseBodyBytes > 0)
        #expect(flow.requestBody.isEmpty && flow.responseBody.isEmpty)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func tunnelPropagatesClientHalfClose() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startHalfCloseUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let collected = group.next().makePromise(of: String.self)
        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "127.0.0.1:\(upstreamPort)", group: group)
        #expect(tunnel.reply.hasPrefix("HTTP/1.1 200 Connection Established\r\n"))
        let channel = tunnel.channel
        try await channel.eventLoop.submit {
            try channel.pipeline.syncOperations.addHandler(CollectUntilCloseHandler(promise: collected))
        }.checkedGet()
        try await tunnel.channel.writeAndFlush(ByteBuffer(string: "hello")).checkedGet()
        try await tunnel.channel.close(mode: .output).checkedGet()

        #expect(try await value(of: collected.futureResult, within: .seconds(5)) == "got 5 bytes")
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.requestBodyBytes == 5)
        #expect(flow.responseBodyBytes == "got 5 bytes".utf8.count)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func tunnelToUnreachableHostReturns502() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let dead = try await startUpstream(group: group)
        let deadPort = try #require(dead.localAddress?.port)
        try await dead.close().checkedGet()
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "127.0.0.1:\(deadPort)", group: group)
        #expect(tunnel.reply.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))
        #expect(tunnel.reply.contains("proxy_woman: không kết nối được upstream (connection_refused)"))

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.reason == .upstreamUnreachable)
        #expect(flow.stages.map(\.kind) == [.accept, .detectProtocol, .connect, .tunnel, .record])
        #expect(flow.stages.first { $0.kind == .tunnel }?.outcome == .failed)

        try await proxy.stop()
        try await group.shutdownGracefully()
    }
}
