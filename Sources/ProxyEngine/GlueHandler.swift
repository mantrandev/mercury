import NIOCore
import os

final class TunnelRecorder {
    private(set) var bytesFromClient = 0
    private(set) var bytesFromUpstream = 0
    private var openSides = 2
    private let onFinish: (TunnelRecorder) -> Void
    private let onData: ((ByteBuffer, Bool) -> Void)?

    init(onData: ((ByteBuffer, Bool) -> Void)? = nil, onFinish: @escaping (TunnelRecorder) -> Void) {
        self.onData = onData
        self.onFinish = onFinish
    }

    func observe(_ buffer: ByteBuffer, fromClient: Bool) {
        if fromClient {
            bytesFromClient += buffer.readableBytes
        } else {
            bytesFromUpstream += buffer.readableBytes
        }
        onData?(buffer, fromClient)
    }

    func sideClosed() {
        openSides -= 1
        if openSides == 0 {
            onFinish(self)
        }
    }
}

final class GlueHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private static let logger = Logger(subsystem: "proxy_woman", category: "GlueHandler")

    private var partner: GlueHandler?
    private var context: ChannelHandlerContext?
    private var pendingRead = false
    private let recorder: TunnelRecorder
    private let isClientSide: Bool

    private init(recorder: TunnelRecorder, isClientSide: Bool) {
        self.recorder = recorder
        self.isClientSide = isClientSide
    }

    static func matchedPair(recorder: TunnelRecorder) -> (client: GlueHandler, upstream: GlueHandler) {
        let client = GlueHandler(recorder: recorder, isClientSide: true)
        let upstream = GlueHandler(recorder: recorder, isClientSide: false)
        client.partner = upstream
        upstream.partner = client
        return (client, upstream)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        partner = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        recorder.observe(buffer, fromClient: isClientSide)
        partner?.partnerWrite(buffer)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        partner?.partnerFlush()
    }

    func channelInactive(context: ChannelHandlerContext) {
        partner?.partnerCloseFull()
        recorder.sideClosed()
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, case .inputClosed = channelEvent {
            partner?.partnerWriteEOF()
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        Self.logger.debug("\(self.isClientSide ? "client" : "upstream", privacy: .public) side error: \(String(describing: error), privacy: .public)")
        partner?.partnerCloseFull()
        context.close(promise: nil)
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable {
            partner?.partnerBecameWritable()
        }
        context.fireChannelWritabilityChanged()
    }

    func read(context: ChannelHandlerContext) {
        if let partner, partner.partnerWritable {
            context.read()
        } else {
            pendingRead = true
        }
    }

    private func partnerWrite(_ buffer: ByteBuffer) {
        guard let context else { return }
        context.writeAndFlush(wrapOutboundOut(buffer), promise: nil)
    }

    private func partnerFlush() {
        context?.flush()
    }

    private func partnerWriteEOF() {
        context?.close(mode: .output, promise: nil)
    }

    private func partnerCloseFull() {
        context?.close(promise: nil)
    }

    private func partnerBecameWritable() {
        if pendingRead {
            pendingRead = false
            context?.read()
        }
    }

    private var partnerWritable: Bool {
        context?.channel.isWritable ?? false
    }
}
