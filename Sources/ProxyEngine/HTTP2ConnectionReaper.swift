import NIOCore
import NIOHTTP2

final class HTTP2ConnectionReaper: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = Any

    private let idleTimeout: TimeAmount
    private var openStreams = 0
    private var retired = false
    private var idleTask: Scheduled<Void>?
    private var context: ChannelHandlerContext?

    init(idleTimeout: TimeAmount = HTTPProxyHandler.keepAliveIdleTimeout) {
        self.idleTimeout = idleTimeout
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        scheduleIdleClose()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        idleTask?.cancel()
        idleTask = nil
        self.context = nil
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is NIOHTTP2StreamCreatedEvent:
            openStreams += 1
            idleTask?.cancel()
            idleTask = nil
        case is StreamClosedEvent:
            openStreams = max(0, openStreams - 1)
            if openStreams == 0 {
                if retired {
                    context.close(promise: nil)
                } else {
                    scheduleIdleClose()
                }
            }
        case let channelEvent as ChannelEvent where channelEvent == .inputClosed:
            context.close(promise: nil)
            return
        default:
            break
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        idleTask?.cancel()
        idleTask = nil
        context.fireChannelInactive()
    }

    func retire() {
        retired = true
        if openStreams == 0 {
            context?.close(promise: nil)
        }
    }

    private func scheduleIdleClose() {
        guard let context, openStreams == 0 else { return }
        idleTask?.cancel()
        idleTask = context.eventLoop.assumeIsolated().scheduleTask(in: idleTimeout) {
            if self.openStreams == 0 {
                context.close(promise: nil)
            }
        }
    }
}
