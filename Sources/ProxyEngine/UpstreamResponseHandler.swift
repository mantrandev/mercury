import NIOCore
import NIOHTTP1
import NIOSSL
import os
import X509

final class UpstreamResponseHandler: ChannelInboundHandler {
    typealias InboundIn = NIOHTTPClientResponseFull

    struct ClosedBeforeResponse: Error {}
    struct ReadTimeout: Error {}

    private static let logger = Logger(subsystem: "proxy_woman", category: "UpstreamResponseHandler")

    private var promise: EventLoopPromise<NIOHTTPClientResponseFull>?
    private var terminalError: Error?
    private let keepAlive: Bool
    private let tlsServerName: String?
    private let customRoots: [Certificate]?

    init(keepAlive: Bool, tlsServerName: String?, customRoots: [Certificate]?) {
        self.keepAlive = keepAlive
        self.tlsServerName = tlsServerName
        self.customRoots = customRoots
    }

    var isReusable: Bool {
        terminalError == nil
    }

    func expect(_ promise: EventLoopPromise<NIOHTTPClientResponseFull>) {
        if let terminalError {
            promise.fail(terminalError)
            return
        }
        self.promise = promise
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response = unwrapInboundIn(data)
        Self.logger.notice("upstream replied \(response.head.status.code)")
        let pending = promise
        promise = nil
        pending?.succeed(response)
        if !keepAlive || !response.head.isKeepAlive {
            context.close(promise: nil)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, case .inputClosed = channelEvent {
            Self.logger.debug("upstream closed its side")
            terminalError = terminalError ?? ClosedBeforeResponse()
            let pending = promise
            promise = nil
            pending?.fail(ClosedBeforeResponse())
            context.close(promise: nil)
            return
        }
        guard let idle = event as? IdleStateHandler.IdleStateEvent, idle == .read else {
            context.fireUserInboundEventTriggered(event)
            return
        }
        if let pending = promise {
            Self.logger.error("upstream read timed out")
            promise = nil
            pending.fail(ReadTimeout())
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
        let pending = promise
        promise = nil
        pending?.fail(failure)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        let error = terminalError ?? ClosedBeforeResponse()
        terminalError = error
        let pending = promise
        promise = nil
        pending?.fail(error)
        context.fireChannelInactive()
    }
}

struct UpstreamTLSFailure: Error, CustomStringConvertible {
    let summary: String
    let underlying: Error

    var description: String {
        summary
    }
}
