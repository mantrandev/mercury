import Domain
import Foundation
import NIOCore
import NIOHTTP1
import os

extension HTTPProxyHandler {
    private static let webSocketLogger = Logger(subsystem: "proxy_woman", category: "WebSocketRelay")

    func upgradeWebSocket(_ response: NIOHTTPClientResponseFull, exchange: Exchange, upstream: Channel, context: ChannelHandlerContext) {
        var headers = response.head.headers
        let upgradeValue = headers.first(name: "upgrade") ?? "websocket"
        for name in ["connection", "keep-alive", "proxy-connection", "transfer-encoding", "content-length", "upgrade"] {
            headers.remove(name: name)
        }
        headers.add(name: "connection", value: "Upgrade")
        headers.add(name: "upgrade", value: upgradeValue)
        let head = NIOHTTP1.HTTPResponseHead(version: .http1_1, status: .switchingProtocols, headers: headers)
        let reason = successReason
        let events = events
        let connectionID = connectionID
        let lifecycle = lifecycle
        let relayStart = ContinuousClock.now

        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { result in
            guard case .success = result else {
                upstream.close(promise: nil)
                self.complete(exchange.flow(
                    connectionID: connectionID,
                    response: head,
                    reason: .clientCancelled,
                    failure: self.cancellationMessage(FailureMessage.clientWriteFailed(ChannelError.ioOnClosedChannel))
                ))
                return
            }
            events.yield(.started(exchange.flow(connectionID: connectionID, response: head, reason: reason, completed: false)))
            Self.webSocketLogger.notice("WebSocket open \(exchange.rawURL, privacy: .public)")

            let tap = WebSocketTap { message in
                events.yieldWebSocket(flowID: exchange.id, message: message)
            }
            let recorder = TunnelRecorder(onData: { buffer, fromClient in
                tap.feed(buffer, fromClient: fromClient)
            }, onFinish: { recorder in
                let stopped = lifecycle.isStopping
                exchange.webSocketMessages = tap.stored
                exchange.stages.append(PipelineStage(
                    kind: .tunnel,
                    outcome: stopped ? .failed : .passed,
                    detail: "WebSocket: \(tap.stored.count) message, \(recorder.bytesFromClient)B up, \(recorder.bytesFromUpstream)B down",
                    duration: ContinuousClock.now - relayStart
                ))
                Self.webSocketLogger.notice("WebSocket closed \(exchange.rawURL, privacy: .public)")
                events.yield(.completed(exchange.flow(
                    connectionID: connectionID,
                    response: head,
                    reason: reason,
                    failure: stopped ? FailureMessage.proxyStopped : nil
                )))
            })
            let glue = GlueHandler.matchedPair(recorder: recorder)
            do {
                try Self.switchUpstreamToRawBytes(upstream, adding: glue.upstream)
                try self.switchToRawBytes(context: context, handlers: [glue.client])
                upstream.read()
            } catch {
                Self.webSocketLogger.error("could not start WebSocket relay: \(String(describing: error), privacy: .public)")
                upstream.close(promise: nil)
                context.close(promise: nil)
            }
        }
    }

    private static func switchUpstreamToRawBytes(_ channel: Channel, adding handler: ChannelHandler) throws {
        let pipeline = channel.pipeline.syncOperations
        func remove<Handler: RemovableChannelHandler>(_ type: Handler.Type) {
            if let handlerContext = try? pipeline.context(handlerType: type) {
                pipeline.removeHandler(context: handlerContext, promise: nil)
            }
        }
        let filter = UpgradeLeftoverFilter()
        try pipeline.addHandler(filter)
        try pipeline.addHandler(handler)
        remove(UpstreamResponseHandler.self)
        remove(IdleStateHandler.self)
        remove(NIOHTTPRequestHeadersValidator.self)
        remove(HTTPRequestEncoder.self)
        remove(ByteToMessageHandler<HTTPResponseDecoder>.self)
    }
}

final class UpgradeLeftoverFilter: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = Any

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let value = unwrapInboundIn(data)
        if value is ByteBuffer || value is IOData {
            context.fireChannelRead(data)
        }
    }
}
