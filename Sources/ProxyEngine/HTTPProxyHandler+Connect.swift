import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
import NIOSSL
import NIOTLS
import os

extension HTTPProxyHandler {
    private static let connectLogger = Logger(subsystem: "mercury", category: "ConnectHandler")
    static let connectEstablished = NIOHTTP1.HTTPResponseHead(
        version: .http1_1,
        status: .custom(code: 200, reasonPhrase: "Connection Established"),
        headers: HTTPHeaders([("content-length", "0")])
    )

    func handleConnect(_ exchange: Exchange, context: ChannelHandlerContext) {
        let uri = exchange.request.head.uri
        exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .passed, detail: socksMode ? "SOCKS5 CONNECT" : "CONNECT"))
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
        let condition = interception == nil ? network.snapshot.condition(hostURLs: hostURLs) : nil
        applyUploadThrottle(condition?.profile, exchange: exchange, host: target.host, connectionLevel: true, context: context)
        exchange.networkProfile = condition?.profile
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
        UpstreamConnector.connect(
            host: host,
            port: port,
            policy: network.snapshot,
            options: UpstreamConnector.Options(
                connectTimeout: timeouts.connect,
                halfClosure: interception == nil,
                autoRead: false,
                profile: exchange.networkProfile
            ),
            on: context.eventLoop
        )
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
        writeConnectEstablished(context: context).assumeIsolated().whenComplete { result in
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
                detail: "\(recorder.bytesFromClient)B up, \(recorder.bytesFromUpstream)B down" + exchange.networkNote,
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
        writeConnectEstablished(context: context).assumeIsolated().whenComplete { result in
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
            let sniffer = TLSRecordSniffer { snifferContext, bytes in
                self.tunnelPlainTraffic(
                    bytes,
                    snifferContext: snifferContext,
                    exchange: exchange,
                    peer: peer,
                    connectGuard: connectGuard,
                    timer: timer,
                    sniHandler: sniHandler,
                    since: sniStart
                )
            }
            do {
                try self.switchToRawBytes(context: context, handlers: [timer, connectGuard, sniffer, sniHandler])
            } catch {
                Self.connectLogger.error("could not install SNI reader: \(String(describing: error), privacy: .public)")
                peer.close(promise: nil)
                context.close(promise: nil)
            }
        }
    }

    private func tunnelPlainTraffic(
        _ bytes: ByteBuffer,
        snifferContext: ChannelHandlerContext,
        exchange: Exchange,
        peer: Channel,
        connectGuard: ClientHelloGuard,
        timer: IdleStateHandler,
        sniHandler: ChannelHandler & RemovableChannelHandler,
        since start: ContinuousClock.Instant
    ) {
        let via = socksMode ? "SOCKS" : "CONNECT"
        let looksHTTP = Self.looksLikeHTTPRequest(bytes)
        let detail = looksHTTP
            ? "client gửi HTTP thường qua \(via), không phải TLS, chuyển sang tunnel"
            : "client không gửi TLS qua \(via), chuyển sang tunnel"
        exchange.stages.append(PipelineStage(kind: .sslDecision, outcome: .skipped, detail: detail))
        events.yield(.started(exchange.flow(connectionID: connectionID, response: Self.connectEstablished, reason: .tunneledNotInSSLList, completed: false)))
        let glue = makeGlue(exchange, since: start)
        let pipeline = snifferContext.pipeline.syncOperations
        do {
            try peer.syncOptions?.setOption(.allowRemoteHalfClosure, value: true)
            try peer.pipeline.syncOperations.addHandler(glue.upstream)
            try peer.syncOptions?.setOption(.autoRead, value: true)
            peer.read()
            connectGuard.succeed()
            pipeline.removeHandler(sniHandler, promise: nil)
            pipeline.removeHandler(connectGuard, promise: nil)
            pipeline.removeHandler(timer, promise: nil)
            try pipeline.addHandler(glue.client)
            snifferContext.fireChannelRead(NIOAny(bytes))
            pipeline.removeHandler(context: snifferContext, promise: nil)
        } catch {
            connectGuard.fail(.upstreamUnreachable, FailureMessage.glueFailed(error))
            snifferContext.close(promise: nil)
        }
    }

    static func looksLikeHTTPRequest(_ bytes: ByteBuffer) -> Bool {
        guard let prefix = bytes.getString(at: bytes.readerIndex, length: min(8, bytes.readableBytes)) else { return false }
        return ["GET ", "POST ", "PUT ", "HEAD ", "DELETE ", "OPTIONS ", "PATCH ", "CONNECT "].contains { prefix.hasPrefix($0) }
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
                let network = self.network
                let connectTimeout = self.timeouts.connect
                let profile = exchange.networkProfile
                let eventLoop = channel.eventLoop
                let shared = SharedUpstream(
                    host: host,
                    port: port,
                    serverName: serverName,
                    tls: network.snapshot.clientTLS(for: serverName, alpn: true) ?? interceptor.upstreamContextALPN,
                    customRoots: interceptor.customRoots,
                    readTimeout: self.timeouts.read,
                    eventLoop: channel.eventLoop
                ) {
                    UpstreamConnector.connect(
                        host: host,
                        port: port,
                        policy: network.snapshot,
                        options: UpstreamConnector.Options(connectTimeout: connectTimeout, profile: profile),
                        on: eventLoop
                    )
                }
                shared.seed(peer)
                channel.closeFuture.assumeIsolated().whenComplete { _ in
                    shared.closeAll()
                }
                let tlsStart = ContinuousClock.now
                let stagesBeforeTLS = exchange.stages
                let pipeline = channel.pipeline.syncOperations
                let handshakeErrors = ClientHandshakeErrorHandler(connectGuard: connectGuard)
                try pipeline.addHandler(NIOSSLServerHandler(context: serverContext))
                try pipeline.addHandler(ApplicationProtocolNegotiationHandler { alpn, channel in
                    handshakeErrors.handshakeDone = true
                    connectGuard.succeed()
                    let negotiated: String? = if case .negotiated(let token) = alpn { token } else { nil }
                    let tlsStage = PipelineStage(
                        kind: .tlsIntercept,
                        outcome: .passed,
                        detail: "leaf for \(serverName), ALPN \(negotiated ?? "none")",
                        duration: ContinuousClock.now - tlsStart
                    )
                    let origin = InterceptedOrigin(
                        connectHost: host,
                        port: port,
                        serverName: serverName,
                        stages: stagesBeforeTLS,
                        upstreamTLS: network.snapshot.clientTLS(for: serverName, alpn: false) ?? interceptor.upstreamContext,
                        customRoots: interceptor.customRoots,
                        connectGuard: connectGuard,
                        helloTimer: timer,
                        shared: shared
                    )
                    return channel.eventLoop.makeCompletedFuture {
                        let pipeline = channel.pipeline.syncOperations
                        pipeline.removeHandler(connectGuard, promise: nil)
                        pipeline.removeHandler(timer, promise: nil)
                        pipeline.removeHandler(handshakeErrors, promise: nil)
                        if negotiated == "h2" {
                            let template = NIOLoopBound((handler: self, origin: origin, tlsStage: tlsStage), eventLoop: channel.eventLoop)
                            _ = try pipeline.configureHTTP2Pipeline(
                                mode: .server,
                                connectionConfiguration: .init(),
                                streamConfiguration: .init()
                            ) { stream in
                                stream.eventLoop.makeCompletedFuture {
                                    let value = template.value
                                    try stream.pipeline.syncOperations.addHandler(HTTP2FramePayloadToHTTP1ServerCodec())
                                    try stream.pipeline.syncOperations.addHandler(value.handler.makeInterceptedHandler(
                                        origin: value.origin,
                                        tlsStage: value.tlsStage,
                                        eofReader: nil
                                    ))
                                }
                            }
                            try pipeline.addHandler(HTTP2ConnectionReaper())
                        } else {
                            try Self.addHTTPServerHandlers(
                                to: pipeline,
                                makeHandler: { eofReader in
                                    self.makeInterceptedHandler(origin: origin, tlsStage: tlsStage, eofReader: eofReader)
                                },
                                maxBodyBytes: self.maxBodyBytes
                            )
                        }
                    }
                })
                try pipeline.addHandler(handshakeErrors)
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

    func makeInterceptedHandler(origin: InterceptedOrigin, tlsStage: PipelineStage, eofReader: ClientEOFReader?) -> HTTPProxyHandler {
        HTTPProxyHandler(
            events: events,
            rules: rules,
            scripts: scripts,
            network: network,
            mapRemoteTLS: mapRemoteTLS,
            breakpoints: breakpoints,
            maxBodyBytes: maxBodyBytes,
            timeouts: timeouts,
            lifecycle: lifecycle,
            eofReader: eofReader,
            mode: .intercepted(origin),
            connectionID: connectionID,
            tlsStage: tlsStage,
            client: client
        )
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
