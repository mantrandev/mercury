import Certificates
import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
@testable import ProxyEngine
import Testing

final class CloseAfterFirstHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    enum Mode { case closeAfterResponse, dropSecondRequest, idleCloseAfter1s }

    private let mode: Mode
    private var served = 0

    init(mode: Mode) { self.mode = mode }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .head(let head) = unwrapInboundIn(data) else { return }
        served += 1
        if mode == .dropSecondRequest && served == 2 {
            context.close(promise: nil)
            return
        }
        let payload = ByteBuffer(string: "served=\(served) uri=\(head.uri)")
        let headers = HTTPHeaders([("content-length", String(payload.readableBytes))])
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))), promise: nil)
        context.write(wrapOutboundOut(.body(.byteBuffer(payload))), promise: nil)
        let closeNow = mode == .closeAfterResponse
        let idleClose = mode == .idleCloseAfter1s
        context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { _ in
            if closeNow { context.close(promise: nil) }
            if idleClose {
                context.eventLoop.assumeIsolated().scheduleTask(in: .seconds(1)) { context.close(promise: nil) }
            }
        }
    }
}

final class ProbeCapture: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = NIOHTTPClientResponseFull
    var next: EventLoopPromise<UInt>?
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response = unwrapInboundIn(data)
        next?.succeed(response.head.status.code)
        next = nil
    }
    func channelInactive(context: ChannelHandlerContext) {
        next?.succeed(0)
        next = nil
    }
}

@Suite(.timeLimit(.minutes(1)))
struct UpstreamReuseTests {
    func run(mode: CloseAfterFirstHandler.Mode, gap: Duration) async throws -> (codes: [UInt], accepted: Int, flows: [Flow]) {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let authority = try CertificateAuthority.makeInMemory()
        let accepted = Counter()
        let serverContext = try pki.serverContext(host: "localhost")
        let upstream = try await ServerBootstrap(group: group)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                accepted.increment()
                return channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: serverContext))
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(CloseAfterFirstHandler(mode: mode))
                }
            }
            .bind(host: "127.0.0.1", port: 0).checkedGet()
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(sslProxying: SSLProxyingConfiguration(
            hostPatterns: ["localhost"], certificates: authority, upstreamTrustRootsDER: [try pki.caDER]
        ))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "localhost:\(port)", group: group)
        let tls = try clientContext(trusting: [try NIOSSLCertificate(bytes: Array(try authority.certificateDER), format: .der)])
        let capture = ProbeCapture()
        try await tunnel.channel.eventLoop.submit {
            let pipeline = tunnel.channel.pipeline.syncOperations
            try pipeline.addHandler(NIOSSLClientHandler(context: tls, serverHostname: "localhost"))
            try pipeline.addHTTPClientHandlers()
            try pipeline.addHandler(NIOHTTPClientResponseAggregator(maxContentLength: 1 << 20))
            try pipeline.addHandler(capture)
        }.checkedGet()
        var codes: [UInt] = []
        for (index, path) in ["/one", "/two"].enumerated() {
            if index == 1 { try await Task.sleep(for: gap) }
            let promise = tunnel.channel.eventLoop.makePromise(of: UInt.self)
            try await tunnel.channel.eventLoop.submit { capture.next = promise }.checkedGet()
            let head = HTTPRequestHead(version: .http1_1, method: .GET, uri: path, headers: HTTPHeaders([("host", "localhost")]))
            tunnel.channel.write(HTTPClientRequestPart.head(head), promise: nil)
            try await tunnel.channel.writeAndFlush(HTTPClientRequestPart.end(nil)).checkedGet()
            codes.append((try? await value(of: promise.futureResult, within: .seconds(5))) ?? 0)
        }
        var flows: [Flow] = []
        var it = proxy.events.makeAsyncIterator()
        while flows.count < 2, let event = await it.next() {
            if case .completed(let flow) = event {
                checkFailureCode(flow)
                flows.append(flow)
            }
        }
        try? await tunnel.channel.close().checkedGet()
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
        return (codes, accepted.value, flows)
    }

    @Test func upstreamClosedBetweenRequests() async throws {
        let result = try await run(mode: .closeAfterResponse, gap: .milliseconds(300))
        #expect(result.codes == [200, 200])
        #expect(result.accepted == 2)
        #expect(result.flows.allSatisfy { $0.failure == nil })
    }

    @Test func upstreamIdleClosesAfter1s() async throws {
        let result = try await run(mode: .idleCloseAfter1s, gap: .seconds(2))
        #expect(result.codes == [200, 200])
        #expect(result.accepted == 2)
    }

    @Test func upstreamClosedRaceNoGap() async throws {
        let result = try await run(mode: .closeAfterResponse, gap: .zero)
        #expect(result.codes == [200, 200])
    }

    @Test func idempotentRequestIsRetriedOnceWhenReusedConnectionDrops() async throws {
        let result = try await run(mode: .dropSecondRequest, gap: .milliseconds(300))
        #expect(result.codes == [200, 200])
        #expect(result.accepted == 2)
        #expect(result.flows.last?.failure == nil)
        let upstreamStage = result.flows.last?.stages.first { $0.kind == .upstream }
        #expect(upstreamStage?.detail?.contains("thử lại 1 lần sau khi kết nối cũ bị đóng") == true)
    }
}
