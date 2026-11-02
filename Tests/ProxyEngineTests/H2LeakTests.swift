import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP2
@testable import ProxyEngine
import Testing

func liveTCPSockets(onPorts ports: [Int]) async throws -> [String] {
    try await withCheckedThrowingContinuation { continuation in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-p", String(getpid())] + ports.flatMap { ["-iTCP:\($0)"] }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let lines = output.components(separatedBy: .newlines).dropFirst().filter { !$0.isEmpty && !$0.contains("(LISTEN)") }
            continuation.resume(returning: Array(lines))
        }
        do {
            try process.run()
        } catch {
            continuation.resume(throwing: error)
        }
    }
}

struct H2LeakTests {
    private func reaperChannel(idle: TimeAmount) throws -> (EmbeddedChannel, HTTP2ConnectionReaper) {
        let reaper = HTTP2ConnectionReaper(idleTimeout: idle)
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(reaper)
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1)).wait()
        return (channel, reaper)
    }

    private func created(_ id: Int) -> NIOHTTP2StreamCreatedEvent {
        NIOHTTP2StreamCreatedEvent(streamID: HTTP2StreamID(id), localInitialWindowSize: nil, remoteInitialWindowSize: nil)
    }

    @Test func idleConnectionWithoutStreamsIsClosed() throws {
        let (channel, _) = try reaperChannel(idle: .seconds(60))
        channel.embeddedEventLoop.advanceTime(by: .seconds(59))
        #expect(channel.isActive)
        channel.embeddedEventLoop.advanceTime(by: .seconds(2))
        #expect(!channel.isActive)
    }

    @Test func openStreamKeepsConnectionUntilItCloses() throws {
        let (channel, _) = try reaperChannel(idle: .seconds(60))
        channel.pipeline.fireUserInboundEventTriggered(created(1))
        channel.embeddedEventLoop.advanceTime(by: .seconds(120))
        #expect(channel.isActive)
        channel.pipeline.fireUserInboundEventTriggered(StreamClosedEvent(streamID: HTTP2StreamID(1), reason: nil))
        channel.embeddedEventLoop.advanceTime(by: .seconds(61))
        #expect(!channel.isActive)
    }

    @Test func inputClosedClosesConnection() throws {
        let (channel, _) = try reaperChannel(idle: .seconds(60))
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)
        channel.embeddedEventLoop.run()
        #expect(!channel.isActive)
    }

    @Test func retiredConnectionClosesAfterLastStream() throws {
        let (channel, reaper) = try reaperChannel(idle: .seconds(60))
        channel.pipeline.fireUserInboundEventTriggered(created(1))
        reaper.retire()
        #expect(channel.isActive)
        channel.pipeline.fireUserInboundEventTriggered(StreamClosedEvent(streamID: HTTP2StreamID(1), reason: nil))
        channel.embeddedEventLoop.run()
        #expect(!channel.isActive)
    }
}
