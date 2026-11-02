import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import ProxyEngine
import Testing

final class WebSocketEchoHandler: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .text, .binary:
            context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: frame.opcode, data: frame.unmaskedData)), promise: nil)
        case .ping:
            context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)), promise: nil)
        case .connectionClose:
            context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .connectionClose, data: frame.unmaskedData))).assumeIsolated().whenComplete { _ in
                context.close(promise: nil)
            }
        default:
            break
        }
    }
}

func startWebSocketEcho(group: EventLoopGroup, tls: NIOSSLContext? = nil, maxFrameSize: Int = 1 << 22) async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                let pipeline = channel.pipeline.syncOperations
                if let tls {
                    try pipeline.addHandler(NIOSSLServerHandler(context: tls))
                }
                let upgrader = NIOWebSocketServerUpgrader(
                    maxFrameSize: maxFrameSize,
                    shouldUpgrade: { channel, _ in channel.eventLoop.makeSucceededFuture(HTTPHeaders()) },
                    upgradePipelineHandler: { channel, _ in
                        channel.eventLoop.makeCompletedFuture {
                            try channel.pipeline.syncOperations.addHandler(NIOWebSocketFrameAggregator(
                                minNonFinalFragmentSize: 0,
                                maxAccumulatedFrameCount: 64,
                                maxAccumulatedFrameSize: maxFrameSize
                            ))
                            try channel.pipeline.syncOperations.addHandler(WebSocketEchoHandler())
                        }
                    }
                )
                try pipeline.configureHTTPServerPipeline(withServerUpgrade: (upgraders: [upgrader], completionHandler: { _ in }))
            }
        }
        .bind(host: "127.0.0.1", port: 0)
        .checkedGet()
}

final class WebSocketTestClient: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private var buffer = ByteBuffer()
    private var upgraded = false
    private var frames: [WebSocketFrame] = []
    private var waiter: (count: Int, promise: EventLoopPromise<[WebSocketFrame]>)?
    private let head: EventLoopPromise<String>
    let closed: EventLoopPromise<Void>
    private var pending = ByteBuffer()

    init(head: EventLoopPromise<String>, closed: EventLoopPromise<Void>) {
        self.head = head
        self.closed = closed
    }

    func expect(_ count: Int, on eventLoop: EventLoop) -> EventLoopFuture<[WebSocketFrame]> {
        let promise = eventLoop.makePromise(of: [WebSocketFrame].self)
        if frames.count >= count {
            promise.succeed(frames)
        } else {
            waiter = (count, promise)
        }
        return promise.futureResult
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        if upgraded {
            feed(chunk)
            return
        }
        buffer.writeBuffer(&chunk)
        let text = String(buffer: buffer)
        guard let range = text.range(of: "\r\n\r\n") else { return }
        upgraded = true
        let headLength = text.utf8.distance(from: text.startIndex, to: range.upperBound)
        head.succeed(String(text[..<range.upperBound]))
        buffer.moveReaderIndex(forwardBy: headLength)
        let rest = buffer
        buffer.clear()
        if rest.readableBytes > 0 {
            feed(rest)
        }
    }

    private func feed(_ bytes: ByteBuffer) {
        var bytes = bytes
        pending.writeBuffer(&bytes)
        while let frame = nextFrame() {
            frames.append(frame)
        }
        if let waiter, frames.count >= waiter.count {
            self.waiter = nil
            waiter.promise.succeed(frames)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        head.succeed("")
        closed.succeed()
        waiter?.promise.succeed(frames)
        context.fireChannelInactive()
    }
}

extension WebSocketTestClient {
    fileprivate func nextFrame() -> WebSocketFrame? {
        let start = pending.readerIndex
        guard let first = pending.getInteger(at: start, as: UInt8.self),
              let second = pending.getInteger(at: start + 1, as: UInt8.self),
              let opcode = WebSocketOpcode(encodedWebSocketOpcode: first & 0x0F)
        else { return nil }
        var length = Int(second & 0x7F)
        var offset = 2
        if length == 126 {
            guard let extended = pending.getInteger(at: start + 2, as: UInt16.self) else { return nil }
            length = Int(extended)
            offset = 4
        } else if length == 127 {
            guard let extended = pending.getInteger(at: start + 2, as: UInt64.self) else { return nil }
            length = Int(extended)
            offset = 10
        }
        let masked = second & 0x80 != 0
        let maskBytes = masked ? pending.getBytes(at: start + offset, length: 4) : nil
        if masked {
            offset += 4
        }
        guard pending.readableBytes >= offset + length else { return nil }
        pending.moveReaderIndex(forwardBy: offset)
        guard var payload = pending.readSlice(length: length) else { return nil }
        if let maskBytes {
            payload.webSocketUnmask(WebSocketMaskingKey(maskBytes)!)
        }
        pending.discardReadBytes()
        return WebSocketFrame(fin: first & 0x80 != 0, opcode: opcode, data: payload)
    }
}

func clientFrame(_ opcode: UInt8, _ payload: [UInt8], fin: Bool = true) -> ByteBuffer {
    var frame = ByteBuffer()
    frame.writeInteger(UInt8((fin ? 0x80 : 0) | opcode))
    if payload.count < 126 {
        frame.writeInteger(UInt8(0x80 | payload.count))
    } else if payload.count <= 0xFFFF {
        frame.writeInteger(UInt8(0x80 | 126))
        frame.writeInteger(UInt16(payload.count))
    } else {
        frame.writeInteger(UInt8(0x80 | 127))
        frame.writeInteger(UInt64(payload.count))
    }
    let mask: [UInt8] = [0x12, 0x34, 0x56, 0x78]
    frame.writeBytes(mask)
    frame.writeBytes(payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
    return frame
}

let upgradeHeaders = "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"

@Suite(.timeLimit(.minutes(1)))
struct WebSocketTests {
    private func exchangeMessages(over channel: Channel, client: WebSocketTestClient) async throws -> [WebSocketFrame] {
        let big = [UInt8](repeating: 0x61, count: 70_000)
        var writes: [ByteBuffer] = [
            clientFrame(0x1, Array("hello".utf8)),
            clientFrame(0x2, [1, 2, 3]),
            clientFrame(0x9, Array("p".utf8)),
            clientFrame(0x1, Array(big[0..<30_000]), fin: false),
            clientFrame(0x0, Array(big[30_000..<60_000]), fin: false),
            clientFrame(0x0, Array(big[60_000...]), fin: true),
        ]
        writes.append(clientFrame(0x8, [0x03, 0xE8]))
        for write in writes {
            try await channel.writeAndFlush(write).checkedGet()
        }
        return try await value(of: channel.eventLoop.flatSubmit { client.expect(5, on: channel.eventLoop) }, within: .seconds(5))
    }

    @Test func plainWebSocketIsRelayedAndRecorded() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let echo = try await startWebSocketEcho(group: group)
        let echoPort = try #require(echo.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let live = Task { () -> Int in
            var count = 0
            for await _ in proxy.webSocketMessages { count += 1 }
            return count
        }

        let headPromise = group.next().makePromise(of: String.self)
        let closedPromise = group.next().makePromise(of: Void.self)
        let client = WebSocketTestClient(head: headPromise, closed: closedPromise)
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(client) }
            }
            .connect(host: "127.0.0.1", port: proxyPort)
            .checkedGet()
        try await channel.writeAndFlush(ByteBuffer(string: "GET http://127.0.0.1:\(echoPort)/chat HTTP/1.1\r\nHost: 127.0.0.1:\(echoPort)\r\n" + upgradeHeaders)).checkedGet()
        let head = try await value(of: headPromise.futureResult, within: .seconds(5))
        #expect(head.hasPrefix("HTTP/1.1 101 Switching Protocols\r\n"))
        #expect(head.lowercased().contains("upgrade: websocket"))
        #expect(head.lowercased().contains("sec-websocket-accept: s3pplmbitxaq9kygzzhzrbk+xoo="))

        let frames = try await exchangeMessages(over: channel, client: client)
        #expect(frames.map(\.opcode) == [.text, .binary, .pong, .text, .connectionClose])
        #expect(String(buffer: frames[0].unmaskedData) == "hello")
        #expect(frames[3].unmaskedData.readableBytes == 70_000)
        try await value(of: closedPromise.futureResult, within: .seconds(5))

        let pair = await nextFlow(of: proxy.events)
        let started = try #require(pair.started)
        let flow = try #require(pair.completed)
        #expect(started.response?.statusCode == 101)
        #expect(flow.response?.statusCode == 101)
        #expect(flow.reason == .plainHTTP)
        func summary(_ direction: WebSocketDirection) -> [String] {
            flow.webSocketMessages.filter { $0.direction == direction }.map { "\($0.opcode.rawValue):\($0.size)" }
        }
        #expect(summary(.clientToServer) == ["text:5", "binary:3", "ping:1", "text:70000", "close:2"])
        #expect(summary(.serverToClient) == ["text:5", "binary:3", "pong:1", "text:70000", "close:2"])
        #expect(zip(flow.webSocketMessages, flow.webSocketMessages.dropFirst()).allSatisfy { $0.timestamp <= $1.timestamp })
        #expect(flow.stages.last { $0.kind == .tunnel }?.detail?.hasPrefix("WebSocket: 10 message") == true)

        try await proxy.stop()
        #expect(await live.value == 10)
        try await echo.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func decryptedWssIsRelayedAndRecorded() async throws {
        let fixture = try await InterceptionTests.Fixture.make(patterns: ["localhost"])
        let echo = try await startWebSocketEcho(group: fixture.group, tls: try fixture.pki.serverContext(host: "localhost"))
        let echoPort = try #require(echo.localAddress?.port)

        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(echoPort)", group: fixture.group)
        let headPromise = fixture.group.next().makePromise(of: String.self)
        let closedPromise = fixture.group.next().makePromise(of: Void.self)
        let client = WebSocketTestClient(head: headPromise, closed: closedPromise)
        let tls = try clientContext(trusting: [try fixture.proxyCA])
        try await tunnel.channel.eventLoop.submit {
            try tunnel.channel.pipeline.syncOperations.addHandler(NIOSSLClientHandler(context: tls, serverHostname: "localhost"))
            try tunnel.channel.pipeline.syncOperations.addHandler(client)
        }.checkedGet()
        try await tunnel.channel.writeAndFlush(ByteBuffer(string: "GET /secure HTTP/1.1\r\nHost: localhost\r\n" + upgradeHeaders)).checkedGet()
        #expect(try await value(of: headPromise.futureResult, within: .seconds(5)).hasPrefix("HTTP/1.1 101 "))

        try await tunnel.channel.writeAndFlush(clientFrame(0x1, Array("over tls".utf8))).checkedGet()
        try await tunnel.channel.writeAndFlush(clientFrame(0x8, [0x03, 0xE8])).checkedGet()
        let frames = try await value(of: tunnel.channel.eventLoop.flatSubmit { client.expect(2, on: tunnel.channel.eventLoop) }, within: .seconds(5))
        #expect(String(buffer: frames[0].unmaskedData) == "over tls")

        let flow = try #require(await nextFlow(of: fixture.proxy.events, within: .seconds(10)).completed)
        #expect(flow.reason == .decrypted)
        #expect(flow.response?.statusCode == 101)
        #expect(flow.request.rawURL == "https://localhost/secure")
        #expect(flow.webSocketMessages.filter { $0.opcode == .text }.map(\.direction) == [.clientToServer, .serverToClient])
        #expect(flow.webSocketMessages.filter { $0.opcode == .text }.allSatisfy { $0.payload == Data("over tls".utf8) })

        try? await tunnel.channel.close().checkedGet()
        try await echo.close().checkedGet()
        try await fixture.shutdown()
    }

    @Test func storedMessagesAreCappedAt1000() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let echo = try await startWebSocketEcho(group: group)
        let echoPort = try #require(echo.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let headPromise = group.next().makePromise(of: String.self)
        let closedPromise = group.next().makePromise(of: Void.self)
        let client = WebSocketTestClient(head: headPromise, closed: closedPromise)
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(client) }
            }
            .connect(host: "127.0.0.1", port: proxyPort)
            .checkedGet()
        try await channel.writeAndFlush(ByteBuffer(string: "GET http://127.0.0.1:\(echoPort)/many HTTP/1.1\r\nHost: 127.0.0.1\r\n" + upgradeHeaders)).checkedGet()
        _ = try await value(of: headPromise.futureResult, within: .seconds(5))
        var batch = ByteBuffer()
        for index in 0..<600 {
            var frame = clientFrame(0x1, Array("m\(index)".utf8))
            batch.writeBuffer(&frame)
        }
        try await channel.writeAndFlush(batch).checkedGet()
        _ = try await value(of: channel.eventLoop.flatSubmit { client.expect(600, on: channel.eventLoop) }, within: .seconds(10))
        try await channel.writeAndFlush(clientFrame(0x8, [])).checkedGet()
        try await value(of: closedPromise.futureResult, within: .seconds(5))

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.webSocketMessages.count == 1000)

        try await proxy.stop()
        try await echo.close().checkedGet()
        try await group.shutdownGracefully()
    }
}
