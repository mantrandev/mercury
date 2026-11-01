import NIOCore
import os

final class ClientEOFReader: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    static let maxBytesReadWhileWaiting = 64 * 1024

    private static let logger = Logger(subsystem: "proxy_woman", category: "ClientEOFReader")

    private var waiting = false
    private var bytesReadWhileWaiting = 0

    func requestStarted() {
        waiting = true
        bytesReadWhileWaiting = 0
    }

    func requestFinished() {
        waiting = false
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if waiting {
            bytesReadWhileWaiting += unwrapInboundIn(data).readableBytes
        }
        context.fireChannelRead(data)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        context.fireChannelReadComplete()
        if waiting && bytesReadWhileWaiting <= Self.maxBytesReadWhileWaiting {
            context.read()
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, case .inputClosed = channelEvent {
            Self.logger.debug("client half-closed, treating as close")
            context.close(promise: nil)
            return
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        Self.logger.debug("client connection closed")
        context.fireChannelInactive()
    }
}
