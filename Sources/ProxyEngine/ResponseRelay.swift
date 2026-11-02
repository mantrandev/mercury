import Domain
import Foundation
import NIOCore
import NIOHTTP1

final class ResponseRelay {
    enum State {
        case awaitingHead
        case streaming(original: NIOHTTP1.HTTPResponseHead, keepAlive: Bool, sendsBody: Bool)
        case buffering(head: NIOHTTP1.HTTPResponseHead, body: ByteBuffer)
        case upgraded
        case finished
    }

    let exchange: HTTPProxyHandler.Exchange
    let target: ProxyTarget
    let route: HTTPProxyHandler.UpstreamRoute
    let head: NIOHTTP1.HTTPRequestHead
    let attempt: Int
    let started: ContinuousClock.Instant
    var upstream: HTTPProxyHandler.UpstreamConnection?
    var reused = false
    var endPaced = false
    var state = State.awaitingHead
    let capture = BodyCapture()
    private weak var handler: HTTPProxyHandler?
    private let context: ChannelHandlerContext

    init(
        handler: HTTPProxyHandler,
        context: ChannelHandlerContext,
        exchange: HTTPProxyHandler.Exchange,
        head: NIOHTTP1.HTTPRequestHead,
        target: ProxyTarget,
        route: HTTPProxyHandler.UpstreamRoute,
        attempt: Int,
        started: ContinuousClock.Instant
    ) {
        self.handler = handler
        self.context = context
        self.exchange = exchange
        self.head = head
        self.target = target
        self.route = route
        self.attempt = attempt
        self.started = started
    }

    func receive(head response: NIOHTTP1.HTTPResponseHead) {
        handler?.relay(self, didReceive: response, context: context)
    }

    func receive(body: ByteBuffer) {
        handler?.relay(self, didReceive: body, context: context)
    }

    func receive(end trailers: HTTPHeaders?) {
        handler?.relay(self, didEndWith: trailers, context: context)
    }

    func fail(_ error: Error, beforeHead: Bool) {
        handler?.relay(self, didFail: error, beforeHead: beforeHead, context: context)
    }

    func upstreamBecameWritable() {
        handler?.resumeClientReads()
    }
}
