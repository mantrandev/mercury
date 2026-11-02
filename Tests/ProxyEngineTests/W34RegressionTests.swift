import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import ProxyEngine
import Testing

final class AlwaysSwitchingHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .end = unwrapInboundIn(data) else { return }
        let head = HTTPResponseHead(version: .http1_1, status: .switchingProtocols, headers: HTTPHeaders([("upgrade", "evil"), ("connection", "upgrade")]))
        context.writeAndFlush(wrapOutboundOut(.head(head)), promise: nil)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct W34RegressionTests {
    private func openWebSocket(proxyPort: Int, echoPort: Int, group: EventLoopGroup) async throws -> (Channel, WebSocketTestClient) {
        let head = group.next().makePromise(of: String.self)
        let closed = group.next().makePromise(of: Void.self)
        let client = WebSocketTestClient(head: head, closed: closed)
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { channel in channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(client) } }
            .connect(host: "127.0.0.1", port: proxyPort).checkedGet()
        try await channel.writeAndFlush(ByteBuffer(string: "GET http://127.0.0.1:\(echoPort)/ws HTTP/1.1\r\nHost: 127.0.0.1\r\n" + upgradeHeaders)).checkedGet()
        #expect(try await value(of: head.futureResult, within: .seconds(5)).hasPrefix("HTTP/1.1 101 "))
        return (channel, client)
    }

    @Test func liveWebSocketStreamIsBoundedAndPayloadsAreCapped() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let echo = try await startWebSocketEcho(group: group)
        let echoPort = try #require(echo.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let (channel, client) = try await openWebSocket(proxyPort: proxyPort, echoPort: echoPort, group: group)

        let payload = [UInt8](repeating: 0x61, count: 100 * 1024)
        for _ in 0..<150 {
            try await channel.writeAndFlush(clientFrame(0x2, payload)).checkedGet()
        }
        _ = try await value(of: channel.eventLoop.flatSubmit { client.expect(150, on: channel.eventLoop) }, within: .seconds(20))
        try await channel.writeAndFlush(clientFrame(0x8, [])).checkedGet()
        try await value(of: client.closed.futureResult, within: .seconds(5))
        _ = try #require(await nextFlow(of: proxy.events).completed)
        try await proxy.stop()

        var live: [WebSocketMessage] = []
        for await item in proxy.webSocketMessages {
            live.append(item.message)
        }
        #expect(live.count == 128)
        #expect(live.allSatisfy { $0.payload.count <= 16 * 1024 })
        #expect(live.filter { $0.opcode == .binary }.allSatisfy { $0.size == payload.count })

        try await echo.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func oversizedFrameIsCappedAndLaterMessagesAreStillRecorded() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let echo = try await startWebSocketEcho(group: group, maxFrameSize: 1 << 25)
        let echoPort = try #require(echo.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let live = Task { () -> [WebSocketMessage] in
            var messages: [WebSocketMessage] = []
            for await item in proxy.webSocketMessages { messages.append(item.message) }
            return messages
        }
        let (channel, client) = try await openWebSocket(proxyPort: proxyPort, echoPort: echoPort, group: group)

        let huge = [UInt8](repeating: 0x62, count: 17 * 1024 * 1024)
        try await channel.writeAndFlush(clientFrame(0x2, huge)).checkedGet()
        try await channel.writeAndFlush(clientFrame(0x1, Array("after-huge".utf8))).checkedGet()
        try await channel.writeAndFlush(clientFrame(0x8, [])).checkedGet()
        try await value(of: client.closed.futureResult, within: .seconds(10))
        _ = try #require(await nextFlow(of: proxy.events, within: .seconds(10)).completed)
        try await proxy.stop()

        let messages = await live.value.filter { $0.direction == .clientToServer }
        #expect(messages.map(\.opcode) == [.binary, .text, .close])
        #expect(messages.first?.size == huge.count)
        #expect(messages.first.map { $0.payload.count < $0.size } == true)
        #expect(messages.dropFirst().first?.payload == Data("after-huge".utf8))

        try await echo.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func unsolicitedSwitchingProtocolsBecomes502() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startServer(group: group) { AlwaysSwitchingHandler() }
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let raw = try await sendRaw("GET http://127.0.0.1:\(port)/plain HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(raw.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.failureCode == "unexpected_upgrade")

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func abortedMapLocalDownloadRecordsOnlyBytesSent() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pw-abort-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let size = 64 * 1024 * 1024
        let file = root.appending(path: "big.bin")
        try Data(repeating: 0x5A, count: size).write(to: file)
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.deadPort)/big.bin"
        await plain.proxy.updateRules(RuleSet(rules: [
            Rule(name: "big", matcher: RuleMatcher(pattern: url), action: .mapLocal(MapLocalResponse(filePath: file.path))),
        ]))

        let first = plain.group.next().makePromise(of: Void.self)
        let closed = plain.group.next().makePromise(of: (text: String, bytes: Int).self)
        let watcher = MarkerWatcher(marker: "\r\n\r\n", firstMarker: first, closed: closed)
        let channel = try await ClientBootstrap(group: plain.group)
            .channelOption(.autoRead, value: false)
            .channelInitializer { channel in channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(watcher) } }
            .connect(host: "127.0.0.1", port: plain.proxyPort).checkedGet()
        try await channel.writeAndFlush(ByteBuffer(string: "GET \(url) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")).checkedGet()
        channel.read()
        try await value(of: first.futureResult, within: .seconds(5))
        try await Task.sleep(for: .milliseconds(200))
        try await channel.close().checkedGet()

        let flow = try #require(await nextFlow(of: plain.proxy.events, within: .seconds(10)).completed)
        #expect(flow.failureCode == "client_write_failed")
        #expect(flow.responseBodyBytes < size)
        try await plain.shutdown()
    }

    @Test func absoluteFormWebSocketSchemeIsAccepted() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let raw = try await plain.send("GET", "ws://127.0.0.1:\(plain.upstreamPort)/plain")
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(raw.hasSuffix("uri=/plain host=127.0.0.1:\(plain.upstreamPort) body="))
        try await plain.shutdown()
    }
}
