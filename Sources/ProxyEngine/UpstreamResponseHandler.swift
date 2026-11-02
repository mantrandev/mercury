import NIOCore
import NIOHTTP1
import NIOSSL
import os
import X509

final class UpstreamResponseHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundIn = HTTPClientRequestPart
    typealias OutboundOut = HTTPClientRequestPart

    struct ClosedBeforeResponse: Error {}
    struct ReadTimeout: Error {}

    private static let logger = Logger(subsystem: "proxy_woman", category: "UpstreamResponseHandler")

    private var relay: ResponseRelay?
    private var terminalError: Error?
    private var headReceived = false
    private var lastHeadKeepAlive = true
    private var lastStatus: HTTPResponseStatus?
    private var paused = false
    private var pendingRead = false
    private var context: ChannelHandlerContext?
    private let keepAlive: Bool
    private let tlsServerName: String?
    private let customRoots: [Certificate]?

    init(keepAlive: Bool, tlsServerName: String?, customRoots: [Certificate]?) {
        self.keepAlive = keepAlive
        self.tlsServerName = tlsServerName
        self.customRoots = customRoots
    }

    var isReusable: Bool {
        terminalError == nil && relay == nil
    }

    func expect(_ relay: ResponseRelay) {
        if let terminalError {
            relay.fail(terminalError, beforeHead: true)
            return
        }
        self.relay = relay
        headReceived = false
    }

    func detach() {
        relay = nil
    }

    func pause() {
        paused = true
    }

    func resume() {
        paused = false
        if pendingRead {
            pendingRead = false
            context?.read()
        }
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            headReceived = true
            lastHeadKeepAlive = head.isKeepAlive
            lastStatus = head.status
            Self.logger.notice("upstream replied \(head.status.code)")
            relay?.receive(head: head)
        case .body(let body):
            relay?.receive(body: body)
        case .end(let trailers):
            let finished = relay
            relay = nil
            finished?.receive(end: trailers)
            if lastStatus == .switchingProtocols {
                return
            }
            if !keepAlive || !lastHeadKeepAlive {
                context.close(promise: nil)
            }
        }
    }

    func read(context: ChannelHandlerContext) {
        if paused {
            pendingRead = true
        } else {
            context.read()
        }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable {
            relay?.upstreamBecameWritable()
        }
        context.fireChannelWritabilityChanged()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, case .inputClosed = channelEvent {
            Self.logger.debug("upstream closed its side")
            terminalError = terminalError ?? ClosedBeforeResponse()
            failRelay(ClosedBeforeResponse())
            context.close(promise: nil)
            return
        }
        guard let idle = event as? IdleStateHandler.IdleStateEvent, idle == .all || idle == .read else {
            context.fireUserInboundEventTriggered(event)
            return
        }
        if paused {
            return
        }
        if relay != nil {
            Self.logger.error("upstream went quiet")
            failRelay(ReadTimeout())
        }
        terminalError = terminalError ?? ReadTimeout()
        context.close(promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        var failure = error
        if TLSInterceptor.isTLSError(error) {
            let peer = try? context.pipeline.syncOperations.handler(type: NIOSSLClientHandler.self).peerCertificate
            failure = UpstreamTLSFailure(
                summary: TLSFailureDescription.upstream(error, peer: peer, serverName: tlsServerName, customRoots: customRoots),
                underlying: error
            )
        }
        Self.logger.error("upstream channel error: \(String(describing: failure), privacy: .public)")
        terminalError = terminalError ?? failure
        failRelay(failure)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        let error = terminalError ?? ClosedBeforeResponse()
        terminalError = error
        failRelay(error)
        context.fireChannelInactive()
    }

    private func failRelay(_ error: Error) {
        let pending = relay
        relay = nil
        pending?.fail(error, beforeHead: !headReceived)
    }
}

struct UpstreamTLSFailure: Error, CustomStringConvertible {
    let summary: String
    let underlying: Error

    var description: String {
        summary
    }
}
