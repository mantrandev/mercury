import Domain
import Foundation
import NIOCore
import NIOHTTP1
import os

extension HTTPProxyHandler {
    func relay(_ relay: ResponseRelay, didReceive response: NIOHTTP1.HTTPResponseHead, context: ChannelHandlerContext) {
        let exchange = relay.exchange
        let retryNote = relay.attempt > 0 ? ", thử lại 1 lần sau khi kết nối cũ bị đóng" : ""
        guard clientActive else {
            relay.state = .finished
            relay.upstream?.channel.close(promise: nil)
            return
        }
        if response.status == .proxyAuthenticationRequired, relay.upstream?.viaHTTPProxy != nil {
            relay.state = .finished
            if currentRelay === relay {
                currentRelay = nil
                clearUpstream()
            }
            relay.upstream?.channel.close(promise: nil)
            let message = FailureMessage.upstream(ExternalProxyError(kind: .authFailed, detail: "HTTP/1.1 407 \(response.status.reasonPhrase)"))
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .failed, detail: message, duration: ContinuousClock.now - relay.started))
            fail(exchange, status: .badGateway, reason: .upstreamUnreachable, message: message, context: context)
            return
        }
        if response.status == .switchingProtocols, !exchange.isWebSocket {
            relay.state = .finished
            if currentRelay === relay {
                currentRelay = nil
                clearUpstream()
            }
            relay.upstream?.channel.close(promise: nil)
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .failed, detail: FailureMessage.unexpectedUpgrade, duration: ContinuousClock.now - relay.started))
            fail(exchange, status: .badGateway, reason: .upstreamUnreachable, message: FailureMessage.unexpectedUpgrade, context: context)
            return
        }
        if response.status == .switchingProtocols, exchange.isWebSocket, let upstream = relay.upstream {
            relay.state = .upgraded
            upstream.handler.detach()
            relay.upstream = nil
            clearUpstream()
            currentRelay = nil
            exchange.stages.append(PipelineStage(
                kind: .upstream,
                outcome: .passed,
                detail: "\(relay.target.authority) 101 Switching Protocols",
                duration: ContinuousClock.now - relay.started
            ))
            upgradeWebSocket(NIOHTTPClientResponseFull(head: response, body: nil), exchange: exchange, upstream: upstream.channel, context: context)
            return
        }
        exchange.stages.append(PipelineStage(
            kind: .upstream,
            outcome: .passed,
            detail: relay.target.authority + retryNote + exchange.networkNote,
            duration: ContinuousClock.now - relay.started
        ))
        if exchange.script != nil
            || rules.snapshot.firstBreakpoint(url: exchange.rawURL, method: exchange.request.head.method.rawValue, phase: .response) != nil {
            relay.state = .buffering(head: response, body: ByteBuffer())
            return
        }
        let request = exchange.request
        var keepAlive = exchange.clientKeepAlive
        var headers = response.headers
        Self.removeHopByHop(from: &headers)
        let code = response.status.code
        let sendsBody = Self.allowsBody(status: response.status, method: request.head.method)
        if (100..<200).contains(code) || code == 204 {
            headers.remove(name: "content-length")
        } else if sendsBody, !headers.contains(name: "content-length"), request.head.version == .http1_0 {
            keepAlive = false
        }
        if !keepAlive {
            headers.add(name: "connection", value: "close")
        }
        let head = NIOHTTP1.HTTPResponseHead(version: request.head.version, status: response.status, headers: headers)
        relay.state = .streaming(original: response, keepAlive: keepAlive, sendsBody: sendsBody)
        if let pacer = exchange.downloadPacer {
            exchange.responsePaced = true
            pacer.onDrain = { [weak self, weak relay] in
                guard let self, let relay, self.storedContextIsWritable else { return }
                relay.upstream?.handler.resume()
            }
            pacer.schedule(bytes: 0) {
                context.writeAndFlush(self.wrapOutboundOut(.head(head)), promise: nil)
            }
        } else {
            context.writeAndFlush(wrapOutboundOut(.head(head)), promise: nil)
        }
    }

    func relay(_ relay: ResponseRelay, didReceive body: ByteBuffer, context: ChannelHandlerContext) {
        switch relay.state {
        case .streaming(_, _, let sendsBody):
            relay.capture.append(body)
            guard sendsBody, clientActive else { return }
            if let pacer = relay.exchange.downloadPacer {
                var remaining = body
                while let slice = remaining.readSlice(length: min(BodyPacer.sliceBytes, remaining.readableBytes)), slice.readableBytes > 0 {
                    pacer.schedule(bytes: slice.readableBytes) {
                        guard self.clientActive else { return }
                        context.writeAndFlush(self.wrapOutboundOut(.body(.byteBuffer(slice))), promise: nil)
                        if !context.channel.isWritable {
                            relay.upstream?.handler.pause()
                        }
                    }
                }
                if pacer.isBacklogged {
                    relay.upstream?.handler.pause()
                }
                return
            }
            context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
            if !context.channel.isWritable {
                relay.upstream?.handler.pause()
            }
        case .buffering(let head, var collected):
            relay.capture.append(body)
            if collected.readableBytes + body.readableBytes > maxBodyBytes {
                relay.state = .finished
                relay.upstream?.channel.close(promise: nil)
                fail(relay.exchange, status: .badGateway, reason: successReason, message: FailureMessage.bodyTooLarge, context: context)
                return
            }
            var chunk = body
            collected.writeBuffer(&chunk)
            relay.state = .buffering(head: head, body: collected)
        default:
            break
        }
    }

    func relay(_ relay: ResponseRelay, didEndWith trailers: HTTPHeaders?, context: ChannelHandlerContext) {
        let exchange = relay.exchange
        let state = relay.state
        relay.state = .finished
        if currentRelay === relay {
            currentRelay = nil
            clearUpstream()
        }
        switch state {
        case .streaming(let original, let keepAlive, _):
            if let upstream = relay.upstream {
                relay.route.shared?.release(upstream)
            }
            if let pacer = exchange.downloadPacer, !relay.endPaced {
                relay.endPaced = true
                pacer.schedule(bytes: 0) {
                    self.finishStreaming(relay, original: original, keepAlive: keepAlive, trailers: trailers, context: context)
                }
                return
            }
            finishStreaming(relay, original: original, keepAlive: keepAlive, trailers: trailers, context: context)
        case .buffering(let head, let body):
            respond(with: NIOHTTPClientResponseFull(head: head, body: body), to: exchange, context: context)
        default:
            break
        }
    }

    private func finishStreaming(_ relay: ResponseRelay, original: NIOHTTP1.HTTPResponseHead, keepAlive: Bool, trailers: HTTPHeaders?, context: ChannelHandlerContext) {
        let exchange = relay.exchange
        context.writeAndFlush(wrapOutboundOut(.end(trailers))).assumeIsolated().whenComplete { result in
            switch result {
            case .success:
                let flow = exchange.flow(
                    connectionID: self.connectionID,
                    response: original,
                    reason: self.successReason,
                    responseData: (relay.capture.data, relay.capture.total)
                )
                Self.logger.notice("\(exchange.request.head.method.rawValue, privacy: .public) \(exchange.rawURL, privacy: .public) \(original.status.code) \(flow.durationMilliseconds)ms \(relay.capture.total)B")
                self.complete(flow)
            case .failure(let error):
                self.complete(exchange.flow(
                    connectionID: self.connectionID,
                    response: original,
                    reason: .clientCancelled,
                    failure: self.cancellationMessage(FailureMessage.clientWriteFailed(error)),
                    responseData: (relay.capture.data, relay.capture.total)
                ))
            }
            if !keepAlive {
                context.close(promise: nil)
            }
        }
    }

    func relay(_ relay: ResponseRelay, didFail error: Error, beforeHead: Bool, context: ChannelHandlerContext) {
        let exchange = relay.exchange
        let state = relay.state
        relay.state = .finished
        if currentRelay === relay {
            currentRelay = nil
            clearUpstream()
        }
        switch state {
        case .awaitingHead, .buffering:
            retryOrFinish(relay, error: error, context: context)
        case .streaming(let original, _, _):
            let reason: FlowReason = clientActive ? (Self.isTimeout(error) ? .upstreamTimeout : .upstreamUnreachable) : .clientCancelled
            let message = clientActive ? FailureMessage.upstream(error) : cancellationMessage(FailureMessage.clientClosedBeforeResponse)
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .failed, detail: message))
            complete(exchange.flow(
                connectionID: connectionID,
                response: original,
                reason: reason,
                failure: message,
                responseData: (relay.capture.data, relay.capture.total)
            ))
            context.close(promise: nil)
        case .upgraded, .finished:
            break
        }
    }
}
