import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
@testable import ProxyEngine
import Testing

struct TestTimeout: Error {}

final class EchoUpstreamHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private var head: NIOHTTP1.HTTPRequestHead?
    private var body = ByteBuffer()

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            self.head = head
            body.clear()
        case .body(var chunk):
            body.writeBuffer(&chunk)
        case .end:
            guard let head else { return }
            let text = "method=\(head.method.rawValue) uri=\(head.uri) host=\(head.headers.first(name: "host") ?? "") body=\(String(buffer: body))"
            let payload = ByteBuffer(string: text)
            let seen = head.headers.map { $0.name.lowercased() }.joined(separator: ",")
            let headers = HTTPHeaders([
                ("content-length", String(payload.readableBytes)),
                ("x-upstream", "echo"),
                ("x-seen-headers", seen),
                ("connection", "x-private"),
                ("x-private", "1"),
                ("proxy-authenticate", "Basic realm=up"),
                ("upgrade", "h2c"),
                ("keep-alive", "timeout=5"),
            ])
            context.write(wrapOutboundOut(.head(NIOHTTP1.HTTPResponseHead(version: .http1_1, status: .created, headers: headers))), promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(payload))), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        }
    }
}

final class HangingUpstreamHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private var buffer = ByteBuffer()
    private let received: EventLoopPromise<Void>
    private let closed: EventLoopPromise<Void>

    init(received: EventLoopPromise<Void>, closed: EventLoopPromise<Void>) {
        self.received = received
        self.closed = closed
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        if String(buffer: buffer).contains("\r\n\r\n") {
            received.succeed()
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        closed.succeed()
        context.fireChannelInactive()
    }
}

final class CollectUntilCloseHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private var buffer = ByteBuffer()
    private let promise: EventLoopPromise<String>

    init(promise: EventLoopPromise<String>) {
        self.promise = promise
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
    }

    func channelInactive(context: ChannelHandlerContext) {
        promise.succeed(String(buffer: buffer))
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        promise.fail(error)
        context.close(promise: nil)
    }
}

func startUpstream(group: EventLoopGroup, host: String = "127.0.0.1") async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                try channel.pipeline.syncOperations.addHandler(EchoUpstreamHandler())
            }
        }
        .bind(host: host, port: 0)
        .checkedGet()
}

func startHangingUpstream(group: EventLoopGroup, received: EventLoopPromise<Void>, closed: EventLoopPromise<Void>) async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(HangingUpstreamHandler(received: received, closed: closed))
            }
        }
        .bind(host: "127.0.0.1", port: 0)
        .checkedGet()
}

func openRaw(_ request: String, toPort port: Int, group: EventLoopGroup) async throws -> (Channel, EventLoopFuture<String>) {
    let promise = group.next().makePromise(of: String.self)
    let channel = try await ClientBootstrap(group: group)
        .channelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(CollectUntilCloseHandler(promise: promise))
            }
        }
        .connect(host: "127.0.0.1", port: port)
        .checkedGet()
    try await channel.writeAndFlush(ByteBuffer(string: request)).checkedGet()
    return (channel, promise.futureResult)
}

func sendRaw(_ request: String, toPort port: Int, group: EventLoopGroup) async throws -> String {
    let (_, response) = try await openRaw(request, toPort: port, group: group)
    return try await value(of: response, within: .seconds(5))
}

func value<T: Sendable>(of future: EventLoopFuture<T>, within timeout: TimeAmount) async throws -> T {
    let promise = future.eventLoop.makePromise(of: T.self)
    future.cascade(to: promise)
    let timer = future.eventLoop.scheduleTask(in: timeout) { promise.fail(TestTimeout()) }
    defer { timer.cancel() }
    return try await promise.futureResult.checkedGet()
}

struct FlowPair: Sendable {
    var started: Flow?
    var completed: Flow?
}

func nextFlow(of stream: AsyncStream<FlowEvent>, within timeout: Duration = .seconds(5)) async -> FlowPair {
    await withTaskGroup(of: FlowPair?.self) { group in
        group.addTask {
            var started: [UUID: Flow] = [:]
            for await event in stream {
                switch event {
                case .started(let flow):
                    started[flow.id] = flow
                case .completed(let flow):
                    checkFailureCode(flow)
                    return FlowPair(started: started[flow.id], completed: flow)
                }
            }
            return FlowPair()
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first ?? FlowPair()
    }
}

func headerBlock(of raw: String) -> String {
    (raw.components(separatedBy: "\r\n\r\n").first ?? "").lowercased()
}

func checkFailureCode(_ flow: Flow) {
    guard let failure = flow.failure else {
        #expect(flow.failureCode == nil)
        return
    }
    #expect(flow.failureCode != nil, "missing failureCode for \(failure)")
    #expect(flow.failureCode == FailureMessage.code(from: failure), "\(failure)")
    #expect(flow.failureCode.map { FailureMessage.allCodes.contains($0) } == true, "unknown code in \(failure)")
}

extension EventLoopFuture where Value: Sendable {
    func checkedGet() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            whenComplete { continuation.resume(with: $0) }
        }
    }
}
