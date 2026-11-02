import Domain
import NIOCore
import os

final class ClientHelloGuard: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    enum Phase {
        case awaitingHello
        case handshaking
    }

    private static let logger = Logger(subsystem: "proxy_woman", category: "ClientHelloGuard")

    var phase = Phase.awaitingHello
    private(set) var settled = false
    private let peer: Channel
    private let onFailure: (FlowReason, String, Phase) -> Void

    init(peer: Channel, onFailure: @escaping (FlowReason, String, Phase) -> Void) {
        self.peer = peer
        self.onFailure = onFailure
    }

    func handlerAdded(context: ChannelHandlerContext) {
        peer.closeFuture.assumeIsolated().whenComplete { _ in
            guard !self.settled, self.phase == .awaitingHello else { return }
            self.fail(.upstreamUnreachable, FailureMessage.upstreamClosedBeforeHello)
            context.close(promise: nil)
        }
    }

    func succeed() {
        settled = true
    }

    func fail(_ reason: FlowReason, _ message: String) {
        guard !settled else { return }
        settled = true
        Self.logger.notice("\(message, privacy: .public)")
        peer.close(promise: nil)
        onFailure(reason, message, phase)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, case .inputClosed = channelEvent {
            fail(.clientCancelled, phase == .awaitingHello ? FailureMessage.clientClosedBeforeHello : FailureMessage.clientClosedDuringHandshake)
            context.close(promise: nil)
            return
        }
        if let idle = event as? IdleStateHandler.IdleStateEvent, idle == .read {
            fail(.clientCancelled, phase == .awaitingHello ? FailureMessage.helloTimedOut : FailureMessage.handshakeTimedOut)
            context.close(promise: nil)
            return
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        fail(.clientCancelled, phase == .awaitingHello ? FailureMessage.clientClosedBeforeHello : FailureMessage.clientClosedDuringHandshake)
        context.fireChannelInactive()
    }
}

final class ClientHandshakeErrorHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = Any

    var handshakeDone = false
    private let connectGuard: ClientHelloGuard

    init(connectGuard: ClientHelloGuard) {
        self.connectGuard = connectGuard
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        guard TLSInterceptor.isTLSError(error) else {
            context.fireErrorCaught(error)
            return
        }
        if !handshakeDone {
            let described = TLSFailureDescription.client(error)
            connectGuard.fail(described.reason, described.message)
        }
        context.close(promise: nil)
    }
}

final class TLSRecordSniffer: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    private let onPlain: (ChannelHandlerContext, ByteBuffer) -> Void
    private var decided = false

    init(onPlain: @escaping (ChannelHandlerContext, ByteBuffer) -> Void) {
        self.onPlain = onPlain
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        guard !decided, let first = buffer.getInteger(at: buffer.readerIndex, as: UInt8.self) else {
            context.fireChannelRead(data)
            return
        }
        decided = true
        if first == 0x16 {
            context.fireChannelRead(data)
            context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
        } else {
            onPlain(context, buffer)
        }
    }
}
