import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct SSLListUpdateTests {
    private func get(_ path: String, over channel: Channel, capture: ProbeCapture) async throws -> UInt {
        let promise = channel.eventLoop.makePromise(of: UInt.self)
        try await channel.eventLoop.submit { capture.next = promise }.checkedGet()
        let head = NIOHTTP1.HTTPRequestHead(version: .http1_1, method: .GET, uri: path, headers: HTTPHeaders([("host", "localhost")]))
        channel.write(HTTPClientRequestPart.head(head), promise: nil)
        try await channel.writeAndFlush(HTTPClientRequestPart.end(nil)).checkedGet()
        return try await value(of: promise.futureResult, within: .seconds(5))
    }

    @Test func updatingListKeepsOpenTunnelsAndAppliesToNewConnects() async throws {
        let fixture = try await InterceptionTests.Fixture.make(patterns: [])
        let upstreamTrust = try clientContext(trusting: [try fixture.pki.caNIOCertificate])
        let target = "localhost:\(fixture.upstreamPort)"

        let open = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: target, group: fixture.group)
        let capture = ProbeCapture()
        try await open.channel.eventLoop.submit {
            let pipeline = open.channel.pipeline.syncOperations
            try pipeline.addHandler(NIOSSLClientHandler(context: upstreamTrust, serverHostname: "localhost"))
            try pipeline.addHTTPClientHandlers()
            try pipeline.addHandler(NIOHTTPClientResponseAggregator(maxContentLength: 1 << 20))
            try pipeline.addHandler(capture)
        }.checkedGet()
        #expect(try await get("/before", over: open.channel, capture: capture) == 201)

        await fixture.proxy.updateSSLHostPatterns(["localhost"])
        #expect(try await get("/after", over: open.channel, capture: capture) == 201)

        let decrypted = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: target, group: fixture.group)
        let mitmResponse = try await sendHTTPSRequest(
            over: decrypted.channel,
            serverName: "localhost",
            path: "/decrypted",
            tls: try clientContext(trusting: [try fixture.proxyCA])
        )
        #expect(mitmResponse.head.status.code == 201)
        let mitmFlow = try #require(await nextFlow(of: fixture.proxy.events).completed)
        #expect(mitmFlow.reason == .decrypted)
        #expect(mitmFlow.request.rawURL == "https://localhost/decrypted")

        await fixture.proxy.updateSSLHostPatterns([])
        let tunneledAgain = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: target, group: fixture.group)
        let plainResponse = try await sendHTTPSRequest(over: tunneledAgain.channel, serverName: "localhost", path: "/again", tls: upstreamTrust)
        #expect(plainResponse.head.status.code == 201)
        try await tunneledAgain.channel.close().checkedGet()
        let againFlow = try #require(await nextFlow(of: fixture.proxy.events).completed)
        #expect(againFlow.reason == .tunneledNotInSSLList)

        try await open.channel.close().checkedGet()
        let openFlow = try #require(await nextFlow(of: fixture.proxy.events).completed)
        #expect(openFlow.reason == .tunneledNotInSSLList)
        #expect(openFlow.failure == nil)
        #expect(openFlow.failureCode != "proxy_stopped")
        #expect(openFlow.requestBodyBytes > 0 && openFlow.responseBodyBytes > 0)

        try? await decrypted.channel.close().checkedGet()
        try await fixture.shutdown()
    }

    @Test func updateWithoutCertificateAuthorityIsIgnored() async throws {
        let proxy = NIOProxyServer()
        let port = try await proxy.start(host: "127.0.0.1", port: 0)
        await proxy.updateSSLHostPatterns(["example.com"])
        #expect(port > 0)
        try await proxy.stop()
    }

    @Test func protocolDefaultIsNoOp() async {
        struct FakeServer: ProxyServer {
            var events: AsyncStream<FlowEvent> { AsyncStream { $0.finish() } }
            func start(host: String, port: Int) async throws -> Int { 0 }
            func stop() async throws {}
        }
        await FakeServer().updateSSLHostPatterns(["x"])
    }
}
