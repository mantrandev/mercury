import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import ProxyEngine
import Testing

final class EventStreamHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    let count: Int
    let interval: TimeAmount

    init(count: Int, interval: TimeAmount) {
        self.count = count
        self.interval = interval
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .end = unwrapInboundIn(data) else { return }
        let head = HTTPResponseHead(version: .http1_1, status: .ok, headers: HTTPHeaders([("content-type", "text/event-stream")]))
        context.writeAndFlush(wrapOutboundOut(.head(head)), promise: nil)
        let loop = context.eventLoop.assumeIsolated()
        for index in 0..<count {
            loop.scheduleTask(in: interval * Int64(index)) {
                context.writeAndFlush(self.wrapOutboundOut(.body(.byteBuffer(ByteBuffer(string: "data: \(index)\n\n")))), promise: nil)
                if index == self.count - 1 {
                    context.writeAndFlush(self.wrapOutboundOut(.end(nil)), promise: nil)
                }
            }
        }
    }
}

final class BulkHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    let responseSize: Int
    private var received = 0

    init(responseSize: Int) {
        self.responseSize = responseSize
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head:
            received = 0
        case .body(let body):
            received += body.readableBytes
        case .end:
            if responseSize == 0 {
                let text = ByteBuffer(string: "received=\(received)")
                context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: HTTPHeaders([("content-length", String(text.readableBytes))])))), promise: nil)
                context.write(wrapOutboundOut(.body(.byteBuffer(text))), promise: nil)
                context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
                return
            }
            context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: HTTPHeaders([("content-length", String(responseSize))])))), promise: nil)
            let chunk = ByteBuffer(repeating: 0x42, count: 64 * 1024)
            var remaining = responseSize
            while remaining > 0 {
                let size = min(remaining, chunk.readableBytes)
                context.write(wrapOutboundOut(.body(.byteBuffer(chunk.getSlice(at: 0, length: size)!))), promise: nil)
                remaining -= size
            }
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        }
    }
}

func startServer(group: EventLoopGroup, makeHandler: @escaping @Sendable () -> any ChannelHandler) async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                try channel.pipeline.syncOperations.addHandler(makeHandler())
            }
        }
        .bind(host: "127.0.0.1", port: 0)
        .checkedGet()
}

final class MarkerWatcher: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private var text = ""
    private var bytes = 0
    private let marker: String
    let firstMarker: EventLoopPromise<Void>
    let closed: EventLoopPromise<(text: String, bytes: Int)>

    init(marker: String, firstMarker: EventLoopPromise<Void>, closed: EventLoopPromise<(text: String, bytes: Int)>) {
        self.marker = marker
        self.firstMarker = firstMarker
        self.closed = closed
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        bytes += buffer.readableBytes
        if text.count < 4096 {
            text += String(buffer: buffer)
        }
        if text.contains(marker) {
            firstMarker.succeed()
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        firstMarker.succeed()
        closed.succeed((text, bytes))
        context.fireChannelInactive()
    }
}

@Suite(.timeLimit(.minutes(1)))
struct StreamingTests {
    @Test func serverSentEventsReachClientBeforeStreamEnds() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startServer(group: group) { EventStreamHandler(count: 5, interval: .seconds(1)) }
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(upstreamReadTimeout: .seconds(3))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let first = group.next().makePromise(of: Void.self)
        let closed = group.next().makePromise(of: (text: String, bytes: Int).self)
        let watcher = MarkerWatcher(marker: "data: 0", firstMarker: first, closed: closed)
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { channel in channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(watcher) } }
            .connect(host: "127.0.0.1", port: proxyPort).checkedGet()
        let clock = ContinuousClock()
        let start = clock.now
        try await channel.writeAndFlush(ByteBuffer(string: "GET http://127.0.0.1:\(port)/events HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")).checkedGet()
        try await value(of: first.futureResult, within: .seconds(5))
        #expect(clock.now - start < .milliseconds(1500))

        let result = try await value(of: closed.futureResult, within: .seconds(10))
        #expect(result.text.contains("data: 4"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.failure == nil)
        #expect(String(decoding: flow.responseBody, as: UTF8.self) == (0..<5).map { "data: \($0)\n\n" }.joined())

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func largeDownloadIsStreamedAndStoredBodyIsCapped() async throws {
        let size = Flow.maxStoredBodyBytes * 3
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startServer(group: group) { BulkHandler(responseSize: size) }
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let first = group.next().makePromise(of: Void.self)
        let closed = group.next().makePromise(of: (text: String, bytes: Int).self)
        let watcher = MarkerWatcher(marker: "\r\n\r\n", firstMarker: first, closed: closed)
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { channel in channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(watcher) } }
            .connect(host: "127.0.0.1", port: proxyPort).checkedGet()
        try await channel.writeAndFlush(ByteBuffer(string: "GET http://127.0.0.1:\(port)/big HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")).checkedGet()
        let result = try await value(of: closed.futureResult, within: .seconds(30))
        let headerLength = try #require(result.text.range(of: "\r\n\r\n")).upperBound.utf16Offset(in: result.text)
        #expect(result.bytes - headerLength == size)

        let flow = try #require(await nextFlow(of: proxy.events, within: .seconds(10)).completed)
        #expect(flow.responseBodyBytes == size)
        #expect(flow.responseBody.count == Flow.maxStoredBodyBytes)
        #expect(flow.bodyTruncated)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func largeUploadIsStreamedToUpstream() async throws {
        let size = Flow.maxStoredBodyBytes * 2 + 123
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startServer(group: group) { BulkHandler(responseSize: 0) }
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let (channel, response) = try await openRaw(
            "POST http://127.0.0.1:\(port)/upload HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(size)\r\nConnection: close\r\n\r\n",
            toPort: proxyPort,
            group: group
        )
        var remaining = size
        let chunk = ByteBuffer(repeating: 0x43, count: 256 * 1024)
        while remaining > 0 {
            let part = chunk.getSlice(at: 0, length: min(remaining, chunk.readableBytes))!
            try await channel.writeAndFlush(part).checkedGet()
            remaining -= part.readableBytes
        }
        let raw = try await value(of: response, within: .seconds(30))
        #expect(raw.hasSuffix("received=\(size)"))

        let flow = try #require(await nextFlow(of: proxy.events, within: .seconds(10)).completed)
        #expect(flow.requestBodyBytes == size)
        #expect(flow.requestBody.count == Flow.maxStoredBodyBytes)
        #expect(flow.bodyTruncated)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func keepAliveCarriesSeveralStreamedResponses() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startServer(group: group) { EventStreamHandler(count: 2, interval: .milliseconds(20)) }
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw(
            "GET http://127.0.0.1:\(port)/a HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
                + "GET http://127.0.0.1:\(port)/b HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n",
            toPort: proxyPort,
            group: group
        )
        #expect(raw.components(separatedBy: "HTTP/1.1 200 OK").count == 3)
        #expect(raw.components(separatedBy: "data: 1").count == 3)
        #expect(raw.lowercased().contains("transfer-encoding: chunked"))

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }
}
