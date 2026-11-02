import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOTLS
import os

extension HTTPProxyHandler {
    private static let connectLogger = Logger(subsystem: "proxy_woman", category: "ConnectHandler")
    static let connectEstablished = NIOHTTP1.HTTPResponseHead(
        version: .http1_1,
        status: .custom(code: 200, reasonPhrase: "Connection Established"),
        headers: HTTPHeaders([("content-length", "0")])
    )

    func handleConnect(_ exchange: Exchange, context: ChannelHandlerContext) {
        let uri = exchange.request.head.uri
        exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"))
        if let userInfoEnd = uri.lastIndex(of: "@") {
            exchange.rawURL = String(uri[uri.index(after: userInfoEnd)...])
            exchange.url = ProxyTarget.displayURL(for: "https://\(exchange.rawURL)")
            exchange.redactHostUserInfo = true
            exchange.stages.append(PipelineStage(kind: .connect, outcome: .failed, detail: "userinfo"))
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, completed: false)))
            fail(exchange, status: .badRequest, reason: .badRequest, message: FailureMessage.connectUserInfo, context: context)
            return
        }
        guard let target = ProxyTarget.parseAuthority(Substring(uri), defaultPort: 443) else {
            exchange.stages.append(PipelineStage(kind: .connect, outcome: .failed, detail: "invalid CONNECT target"))
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, completed: false)))
            fail(exchange, status: .badRequest, reason: .badRequest, message: FailureMessage.invalidConnectTarget(uri), context: context)
            return
        }
        let endpoint = "\(target.host):\(target.port)"
        let bracketedHost = target.authority.hasPrefix("[") ? "[\(target.host)]" : target.host
        if let tunnelURL = URL(string: "https://\(bracketedHost):\(target.port)") {
            exchange.url = tunnelURL
        }
        exchange.stages.append(PipelineStage(kind: .connect, outcome: .passed, detail: endpoint))
        Self.connectLogger.notice("CONNECT \(endpoint, privacy: .public)")
        let snapshot = rules.snapshot
        let hostURLs = RuleEngine.hostURLs(host: target.host, port: target.port)
        if !snapshot.allowsHost(hostURLs: hostURLs) {
            events.suppress(exchange.id)
        }
        if let blockRule = snapshot.firstHostBlockRule(hostURLs: hostURLs), case .block(let behavior) = blockRule.action {
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, completed: false)))
            applyBlock(blockRule, behavior: behavior, to: exchange, context: context)
            return
        }
        exchange.tunnelRuleNote = snapshot.firstHostRule(hostURLs: hostURLs).map {
            PipelineStage(kind: .interceptors, outcome: .skipped, detail: "rule \($0.name) không áp được cho tunnel (chưa giải mã)")
        }
        var interception: (interceptor: TLSInterceptor, patterns: HostPatternList)?
        if case .forwardProxy(let configured?) = mode, case let patterns = configured.patterns, !patterns.isEmpty {
            if patterns.match(target.host) != nil {
                interception = (configured, patterns)
            } else {
                exchange.stages.append(PipelineStage(kind: .sslDecision, outcome: .skipped, detail: "\(target.host) not in SSL Proxying list"))
            }
        }
        if interception == nil {
            if let note = exchange.tunnelRuleNote {
                exchange.stages.append(note)
            }
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .tunneledNotInSSLList, completed: false)))
        }
        openUpstream(exchange, host: target.host, port: target.port, interception: interception, context: context)
    }

    private func openUpstream(
        _ exchange: Exchange,
        host: String,
        port: Int,
        interception: (interceptor: TLSInterceptor, patterns: HostPatternList)?,
        context: ChannelHandlerContext
    ) {
        let tunnelStart = ContinuousClock.now
        ClientBootstrap(group: context.eventLoop)
            .channelOption(.allowRemoteHalfClosure, value: interception == nil)
            .channelOption(.autoRead, value: false)
            .connectTimeout(timeouts.connect)
            .connect(host: host, port: port)
            .assumeIsolated()
            .whenComplete { result in
                switch result {
                case .success(let peer):
                    guard self.clientActive else {
                        peer.close(promise: nil)
                        self.emitCancelledTunnel(exchange, since: tunnelStart)
                        return
                    }
                    if let interception {
                        self.awaitClientHello(
                            exchange,
                            peer: peer,
                            host: host,
                            port: port,
                            interceptor: interception.interceptor,
                            patterns: interception.patterns,
                            context: context
                        )
                    } else {
                        self.establishTunnel(exchange, peer: peer, since: tunnelStart, context: context)
                    }
                case .failure(let error):
                    let timedOut = Self.isTimeout(error)
                    exchange.stages.append(PipelineStage(
                        kind: .tunnel,
                        outcome: .failed,
                        detail: FailureMessage.upstream(error),
                        duration: ContinuousClock.now - tunnelStart
                    ))
                    guard self.clientActive, !self.lifecycle.isStopping else {
                        self.emitCancelledTunnel(exchange, since: nil)
                        context.close(promise: nil)
                        return
                    }
                    self.fail(
                        exchange,
                        status: timedOut ? .gatewayTimeout : .badGateway,
                        reason: timedOut ? .upstreamTimeout : .upstreamUnreachable,
                        message: FailureMessage.upstream(error),
                        context: context
                    )
                }
            }
    }

    private func establishTunnel(_ exchange: Exchange, peer: Channel, since tunnelStart: ContinuousClock.Instant, context: ChannelHandlerContext) {
        context.write(wrapOutboundOut(.head(Self.connectEstablished)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { result in
            guard case .success = result else {
                peer.close(promise: nil)
                self.emitCancelledTunnel(exchange, since: tunnelStart)
                return
            }
            let glue = self.makeGlue(exchange, since: tunnelStart)
            do {
                try peer.pipeline.syncOperations.addHandler(glue.upstream)
                try self.switchToRawBytes(context: context, handlers: [glue.client])
                try peer.syncOptions?.setOption(.autoRead, value: true)
                peer.read()
            } catch {
                Self.connectLogger.error("could not glue tunnel: \(String(describing: error), privacy: .public)")
                peer.close(promise: nil)
                context.close(promise: nil)
            }
        }
    }

    private func makeGlue(_ exchange: Exchange, since tunnelStart: ContinuousClock.Instant) -> (client: GlueHandler, upstream: GlueHandler) {
        let events = events
        let connectionID = connectionID
        let lifecycle = lifecycle
        let recorder = TunnelRecorder { recorder in
            let stopped = lifecycle.isStopping
            exchange.stages.append(PipelineStage(
                kind: .tunnel,
                outcome: stopped ? .failed : .passed,
                detail: "\(recorder.bytesFromClient)B up, \(recorder.bytesFromUpstream)B down",
                duration: ContinuousClock.now - tunnelStart
            ))
            Self.connectLogger.notice("tunnel \(exchange.rawURL, privacy: .public) closed")
            events.yield(.completed(exchange.flow(
                connectionID: connectionID,
                response: Self.connectEstablished,
                reason: .tunneledNotInSSLList,
                failure: stopped ? FailureMessage.proxyStopped : nil,
                transferred: (recorder.bytesFromClient, recorder.bytesFromUpstream)
            )))
        }
        return GlueHandler.matchedPair(recorder: recorder)
    }

    private func awaitClientHello(
        _ exchange: Exchange,
        peer: Channel,
        host: String,
        port: Int,
        interceptor: TLSInterceptor,
        patterns: HostPatternList,
        context: ChannelHandlerContext
    ) {
        context.write(wrapOutboundOut(.head(Self.connectEstablished)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { result in
            guard case .success = result else {
                peer.close(promise: nil)
                self.emitCancelledTunnel(exchange, since: nil)
                return
            }
            let channel = context.channel
            let sniStart = ContinuousClock.now
            let timer = IdleStateHandler(readTimeout: self.timeouts.clientHello)
            let connectGuard = ClientHelloGuard(peer: peer) { reason, message, phase in
                let failure = reason == .clientCancelled ? self.cancellationMessage(message) : message
                exchange.stages.append(PipelineStage(kind: phase == .awaitingHello ? .readSNI : .tlsIntercept, outcome: .failed, detail: failure))
                self.complete(exchange.flow(connectionID: self.connectionID, response: Self.connectEstablished, reason: reason, failure: failure))
            }
            let sniHandler = ByteToMessageHandler(SNIHandler { sni in
                self.decideInterception(
                    sni,
                    exchange: exchange,
                    peer: peer,
                    host: host,
                    port: port,
                    interceptor: interceptor,
                    patterns: patterns,
                    channel: channel,
                    connectGuard: connectGuard,
                    timer: timer,
                    since: sniStart
                )
            })
            do {
                try self.switchToRawBytes(context: context, handlers: [timer, connectGuard, sniHandler])
            } catch {
                Self.connectLogger.error("could not install SNI reader: \(String(describing: error), privacy: .public)")
                peer.close(promise: nil)
                context.close(promise: nil)
            }
        }
    }

    private func decideInterception(
        _ sni: SNIResult,
        exchange: Exchange,
        peer: Channel,
        host: String,
        port: Int,
        interceptor: TLSInterceptor,
        patterns: HostPatternList,
        channel: Channel,
        connectGuard: ClientHelloGuard,
        timer: IdleStateHandler,
        since sniStart: ContinuousClock.Instant
    ) -> EventLoopFuture<Void> {
        guard !connectGuard.settled else {
            return channel.eventLoop.makeFailedFuture(UpstreamResponseHandler.ClosedBeforeResponse())
        }
        let serverName: String
        switch sni {
        case .hostname(let name):
            serverName = name
            exchange.stages.append(PipelineStage(kind: .readSNI, outcome: .passed, detail: name, duration: ContinuousClock.now - sniStart))
        case .fallback:
            serverName = host
            exchange.stages.append(PipelineStage(
                kind: .readSNI,
                outcome: .skipped,
                detail: "no SNI, using CONNECT host",
                duration: ContinuousClock.now - sniStart
            ))
        }

        guard let pattern = patterns.match(serverName) else {
            exchange.stages.append(PipelineStage(kind: .sslDecision, outcome: .skipped, detail: "\(serverName) not in SSL Proxying list"))
            if let note = exchange.tunnelRuleNote {
                exchange.stages.append(note)
            }
            events.yield(.started(exchange.flow(connectionID: connectionID, response: Self.connectEstablished, reason: .tunneledNotInSSLList, completed: false)))
            let glue = makeGlue(exchange, since: sniStart)
            do {
                try peer.syncOptions?.setOption(.allowRemoteHalfClosure, value: true)
                try peer.pipeline.syncOperations.addHandler(glue.upstream)
                try peer.syncOptions?.setOption(.autoRead, value: true)
                peer.read()
                let pipeline = channel.pipeline.syncOperations
                try pipeline.addHandler(glue.client)
                connectGuard.succeed()
                pipeline.removeHandler(connectGuard, promise: nil)
                pipeline.removeHandler(timer, promise: nil)
                return channel.eventLoop.makeSucceededVoidFuture()
            } catch {
                connectGuard.fail(.upstreamUnreachable, FailureMessage.glueFailed(error))
                channel.close(promise: nil)
                return channel.eventLoop.makeFailedFuture(error)
            }
        }

        exchange.stages.append(PipelineStage(kind: .sslDecision, outcome: .passed, detail: "matched \(pattern)"))
        connectGuard.phase = .handshaking
        let ready = channel.eventLoop.makePromise(of: Void.self)
        interceptor.serverContext(for: serverName, on: channel.eventLoop).assumeIsolated().whenComplete { result in
            guard !connectGuard.settled else {
                ready.fail(UpstreamResponseHandler.ClosedBeforeResponse())
                return
            }
            do {
                let serverContext = try result.get()
                try Self.addUpstreamHandlers(
                    to: peer.pipeline.syncOperations,
                    readTimeout: self.timeouts.read,
                    maxBodyBytes: self.maxBodyBytes,
                    tls: UpstreamTLSParameters(
                        context: interceptor.upstreamContext,
                        serverName: serverName,
                        customRoots: interceptor.customRoots
                    ),
                    keepAlive: true
                )
                try peer.syncOptions?.setOption(.autoRead, value: true)
                peer.read()
                let upstream = UpstreamConnection(
                    channel: peer,
                    handler: try peer.pipeline.syncOperations.handler(type: UpstreamResponseHandler.self)
                )
                let origin = InterceptedOrigin(
                    connectHost: host,
                    port: port,
                    serverName: serverName,
                    stages: exchange.stages,
                    upstreamTLS: interceptor.upstreamContext,
                    customRoots: interceptor.customRoots,
                    connectGuard: connectGuard,
                    helloTimer: timer
                )
                let pipeline = channel.pipeline.syncOperations
                try pipeline.addHandler(NIOSSLServerHandler(context: serverContext))
                try Self.addHTTPServerHandlers(
                    to: pipeline,
                    makeHandler: { eofReader in
                        HTTPProxyHandler(
                            events: self.events,
                            rules: self.rules,
                            mapRemoteTLS: self.mapRemoteTLS,
                            breakpoints: self.breakpoints,
                            maxBodyBytes: self.maxBodyBytes,
                            timeouts: self.timeouts,
                            lifecycle: self.lifecycle,
                            eofReader: eofReader,
                            mode: .intercepted(origin),
                            connectionID: self.connectionID,
                            persistentUpstream: upstream,
                            client: self.client
                        )
                    },
                    maxBodyBytes: self.maxBodyBytes
                )
                Self.connectLogger.notice("intercepting TLS for \(serverName, privacy: .public)")
                ready.succeed()
            } catch {
                connectGuard.fail(.badRequest, FailureMessage.interceptionSetupFailed(error))
                channel.close(promise: nil)
                ready.fail(error)
            }
        }
        return ready.futureResult
    }

    private func emitCancelledTunnel(_ exchange: Exchange, since tunnelStart: ContinuousClock.Instant?) {
        if let tunnelStart {
            exchange.stages.append(PipelineStage(
                kind: .tunnel,
                outcome: .failed,
                detail: "cancelled by client",
                duration: ContinuousClock.now - tunnelStart
            ))
        }
        complete(exchange.flow(
            connectionID: connectionID,
            response: nil,
            reason: .clientCancelled,
            failure: cancellationMessage(FailureMessage.clientClosedBeforeTunnel)
        ))
    }

    func switchToRawBytes(context: ChannelHandlerContext, handlers: [ChannelHandler]) throws {
        let channel = context.channel
        let pipeline = context.pipeline.syncOperations
        func remove<Handler: RemovableChannelHandler>(_ type: Handler.Type) {
            if let handlerContext = try? pipeline.context(handlerType: type) {
                pipeline.removeHandler(context: handlerContext, promise: nil)
            }
        }
        for handler in handlers {
            try pipeline.addHandler(handler)
        }
        remove(ClientEOFReader.self)
        remove(HTTPResponseEncoder.self)
        remove(HTTPServerPipelineHandler.self)
        remove(NIOHTTPResponseHeadersValidator.self)
        remove(HTTPServerProtocolErrorHandler.self)
        remove(NIOHTTPServerRequestAggregator.self)
        pipeline.removeHandler(context: context, promise: nil)
        remove(ByteToMessageHandler<HTTPRequestDecoder>.self)
        channel.read()
    }
}
