import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOTLS
import os
import Scripting
import X509

final class HTTPProxyHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart
    typealias OutboundOut = HTTPServerResponsePart

    struct Timeouts {
        let connect: TimeAmount
        let read: TimeAmount
        let clientHello: TimeAmount
        let breakpoint: TimeAmount
    }

    struct InterceptedOrigin {
        let connectHost: String
        let port: Int
        let serverName: String
        let stages: [PipelineStage]
        let upstreamTLS: NIOSSLContext
        let customRoots: [Certificate]?
        let connectGuard: ClientHelloGuard
        let helloTimer: IdleStateHandler
        let shared: SharedUpstream
    }

    struct UpstreamConnection {
        let channel: Channel
        let handler: UpstreamResponseHandler
        var isHTTP2 = false
        var viaHTTPProxy: UpstreamConnector.PlainHTTPProxyRoute?
    }

    struct ReverseProxyTarget: Sendable {
        let scheme: String
        let host: String
        let port: Int
        let basePath: String
        let preserveHostHeader: Bool

        var authority: String {
            let hostForURL = host.contains(":") ? "[\(host)]" : host
            let defaultPort = scheme == "https" ? 443 : 80
            return port == defaultPort ? hostForURL : "\(hostForURL):\(port)"
        }

        init?(_ rule: ReverseProxyRule) {
            guard let url = URL(string: rule.target), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty
            else { return nil }
            self.scheme = scheme
            self.host = host
            port = url.port ?? (scheme == "https" ? 443 : 80)
            let path = url.path(percentEncoded: true)
            basePath = path.hasSuffix("/") ? String(path.dropLast()) : path
            preserveHostHeader = rule.preserveHostHeader
        }
    }

    enum Mode {
        case forwardProxy(TLSInterceptor?)
        case intercepted(InterceptedOrigin)
        case reverse(ReverseProxyTarget)
    }

    final class Exchange {
        let id = UUID()
        var request: NIOHTTPServerRequestFull
        var url: URL
        var rawURL: String
        var redactHostUserInfo = false
        let startedAt = Date()
        let clockStart = ContinuousClock.now
        var stages: [PipelineStage]
        var appliedRules: [AppliedRule] = []
        var webSocketMessages: [WebSocketMessage] = []
        var scriptLogs: [String] = []
        var script: ScriptRule?
        var requestScriptDone = false
        var responseScriptDone = false
        var scriptFailure: String?
        var tunnelRuleNote: PipelineStage?
        var networkNote = ""
        var networkProfile: NetworkProfile?
        var downloadPacer: BodyPacer?
        var responsePaced = false
        var isHTTP2: Bool {
            request.head.version.major == 2
        }
        var clientKeepAlive: Bool {
            isHTTP2 || request.head.isKeepAlive
        }
        var isWebSocket: Bool {
            request.head.method == .GET
                && request.head.headers[canonicalForm: "upgrade"].contains { $0.lowercased() == "websocket" }
                && request.head.headers[canonicalForm: "connection"].contains { $0.lowercased() == "upgrade" }
        }
        let client: ClientApp?
        let bodyPipe: RequestBodyPipe
        var bodyBuffered = false

        init(request: NIOHTTPServerRequestFull, stages: [PipelineStage], client: ClientApp?, bodyPipe: RequestBodyPipe = RequestBodyPipe()) {
            self.request = request
            self.client = client
            self.bodyPipe = bodyPipe
            self.rawURL = ProxyTarget.redactingUserInfo(request.head.uri)
            self.url = ProxyTarget.displayURL(for: rawURL)
            self.stages = stages
        }

        func flow(
            connectionID: UUID,
            response: NIOHTTP1.HTTPResponseHead?,
            responseBody: ByteBuffer? = nil,
            reason: FlowReason,
            failure: String? = nil,
            transferred: (fromClient: Int, fromUpstream: Int)? = nil,
            responseData: (data: Data, size: Int)? = nil,
            completed: Bool = true
        ) -> Flow {
            let limit = Flow.maxStoredBodyBytes
            let requestSize = bodyBuffered ? (request.body?.readableBytes ?? 0) : bodyPipe.capture.total
            let responseSize = responseData?.size ?? responseBody?.readableBytes ?? 0
            return Flow(
                id: id,
                connectionID: connectionID,
                request: Domain.HTTPRequestHead(
                    method: request.head.method.rawValue,
                    url: url,
                    headers: redactHostUserInfo ? HTTPProxyHandler.redactingUserInfo(request.head.headers) : HTTPProxyHandler.domainHeaders(request.head.headers),
                    rawURL: rawURL,
                    httpVersion: isHTTP2 ? "HTTP/2" : "HTTP/\(request.head.version.major).\(request.head.version.minor)"
                ),
                response: response.map {
                    Domain.HTTPResponseHead(statusCode: Int($0.status.code), headers: HTTPProxyHandler.domainHeaders($0.headers))
                },
                startedAt: startedAt,
                duration: completed ? ContinuousClock.now - clockStart : .zero,
                requestBodyBytes: transferred?.fromClient ?? requestSize,
                responseBodyBytes: transferred?.fromUpstream ?? responseSize,
                requestBody: bodyBuffered ? (request.body.map { Data($0.readableBytesView.prefix(limit)) } ?? Data()) : bodyPipe.capture.data,
                responseBody: responseData?.data ?? responseBody.map { Data($0.readableBytesView.prefix(limit)) } ?? Data(),
                bodyTruncated: requestSize > limit || responseSize > limit,
                stages: completed ? stages + [PipelineStage(kind: .record, outcome: .passed)] : stages,
                reason: reason,
                failure: failure ?? scriptFailure,
                failureCode: (failure ?? scriptFailure).flatMap(FailureMessage.code(from:)),
                client: client,
                appliedRules: appliedRules,
                webSocketMessages: webSocketMessages,
                scriptLogs: scriptLogs
            )
        }
    }

    static let logger = Logger(subsystem: "mercury", category: "HTTPProxyHandler")
    private static let hopByHopHeaders = [
        "connection", "proxy-connection", "keep-alive", "proxy-authorization", "proxy-authenticate",
        "te", "trailer", "transfer-encoding", "upgrade",
    ]

    let events: FlowSink
    let rules: RuleEngine
    let scripts: ScriptHost
    let network: NetworkPolicy
    let socksMode: Bool
    let mapRemoteTLS: NIOSSLContext?
    private var uploadThrottled = false
    let breakpoints: BreakpointCenter
    var pendingBreakpoint: UUID?
    let maxBodyBytes: Int
    let timeouts: Timeouts
    let connectionID: UUID
    let mode: Mode
    private let tlsStart = ContinuousClock.now
    private var tlsStage: PipelineStage?
    private var upstream: Channel?
    private var inbound: RequestBodyPipe?
    private var pendingClientRead = false
    private var storedContext: ChannelHandlerContext?
    var storedContextIsWritable: Bool {
        storedContext?.channel.isWritable ?? false
    }
    var currentRelay: ResponseRelay?
    var clientActive = true

    let lifecycle: ProxyLifecycle
    private let eofReader: ClientEOFReader?
    let remote: RemoteAccessGate.Verdict?
    let certificatePage: CertificatePage?
    private let clientResolver: ClientAppResolver?
    private(set) var client: ClientApp?
    private var clientLookup: EventLoopFuture<ClientApp?>?
    private var clientResolved: Bool

    init(
        events: FlowSink,
        rules: RuleEngine,
        scripts: ScriptHost,
        network: NetworkPolicy,
        mapRemoteTLS: NIOSSLContext?,
        breakpoints: BreakpointCenter,
        maxBodyBytes: Int,
        timeouts: Timeouts,
        lifecycle: ProxyLifecycle,
        eofReader: ClientEOFReader?,
        mode: Mode,
        connectionID: UUID = UUID(),
        tlsStage: PipelineStage? = nil,
        clientResolver: ClientAppResolver? = nil,
        client: ClientApp? = nil,
        socksMode: Bool = false,
        remote: RemoteAccessGate.Verdict? = nil,
        certificatePage: CertificatePage? = nil
    ) {
        self.socksMode = socksMode
        self.remote = remote
        self.certificatePage = certificatePage
        self.clientResolver = clientResolver
        self.client = remote.map { ClientApp(pid: 0, name: "Thiết bị \($0.ip)") } ?? client
        self.clientResolved = clientResolver == nil || remote != nil
        self.mode = mode
        self.tlsStage = tlsStage
        self.connectionID = connectionID
        self.events = events
        self.rules = rules
        self.scripts = scripts
        self.network = network
        self.mapRemoteTLS = mapRemoteTLS
        self.breakpoints = breakpoints
        self.maxBodyBytes = maxBodyBytes
        self.timeouts = timeouts
        self.lifecycle = lifecycle
        self.eofReader = eofReader
    }

    func complete(_ flow: Flow) {
        eofReader?.requestFinished()
        events.yield(.completed(flow))
    }

    func cancellationMessage(_ clientMessage: String) -> String {
        lifecycle.isStopping ? FailureMessage.proxyStopped : clientMessage
    }

    func channelActive(context: ChannelHandlerContext) {
        startClientLookup(context: context)
        context.fireChannelActive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        storedContext = nil
    }

    func read(context: ChannelHandlerContext) {
        if inbound?.shouldPauseReads == true {
            pendingClientRead = true
        } else {
            context.read()
        }
    }

    func resumeClientReads() {
        guard pendingClientRead, inbound?.shouldPauseReads != true, let storedContext else { return }
        pendingClientRead = false
        storedContext.read()
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable, currentRelay?.exchange.downloadPacer?.isBacklogged != true {
            currentRelay?.upstream?.handler.resume()
        }
        context.fireChannelWritabilityChanged()
    }

    func handlerAdded(context: ChannelHandlerContext) {
        storedContext = context
        if context.channel.isActive {
            startClientLookup(context: context)
        }
    }

    private func startClientLookup(context: ChannelHandlerContext) {
        guard !clientResolved, clientLookup == nil else { return }
        guard let clientResolver, let remote = context.channel.remoteAddress, let local = context.channel.localAddress,
              Self.isLoopback(remote), let clientPort = remote.port, let proxyPort = local.port
        else {
            clientResolved = true
            return
        }
        let promise = context.eventLoop.makePromise(of: ClientApp?.self)
        clientResolver.resolve(clientPort: clientPort, proxyPort: proxyPort, on: context.eventLoop).whenComplete { result in
            promise.succeed((try? result.get()) ?? nil)
        }
        context.eventLoop.scheduleTask(in: Self.clientLookupTimeout) {
            promise.succeed(nil)
        }
        clientLookup = promise.futureResult
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            eofReader?.requestStarted()
            let pipe = RequestBodyPipe()
            inbound = pipe
            start(head, pipe: pipe, context: context)
        case .body(let body):
            inbound?.receive(body: body)
        case .end(let trailers):
            inbound?.receiveEnd(trailers: trailers)
            inbound = nil
            resumeClientReads()
        }
    }

    private func start(_ head: NIOHTTP1.HTTPRequestHead, pipe: RequestBodyPipe, context: ChannelHandlerContext) {
        let request = NIOHTTPServerRequestFull(head: head, body: nil)
        guard clientResolved || clientLookup == nil else {
            clientLookup?.assumeIsolated().whenComplete { result in
                self.client = (try? result.get()) ?? nil
                self.clientResolved = true
                self.handle(request, pipe: pipe, context: context)
            }
            return
        }
        clientResolved = true
        handle(request, pipe: pipe, context: context)
    }

    func beginSocksConnect(_ head: NIOHTTP1.HTTPRequestHead) {
        guard let storedContext else { return }
        let pipe = RequestBodyPipe()
        pipe.receiveEnd()
        start(head, pipe: pipe, context: storedContext)
    }

    private func handle(_ request: NIOHTTPServerRequestFull, pipe: RequestBodyPipe, context: ChannelHandlerContext) {
        let accept = PipelineStage(kind: .accept, outcome: .passed, detail: Self.describe(context.channel.remoteAddress))
        let exchange = Exchange(request: request, stages: [accept], client: client, bodyPipe: pipe)
        if let remote, !remote.allowed {
            exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .failed, detail: "thiết bị ngoài chưa được phép"))
            fail(exchange, status: .forbidden, reason: .badRequest, message: FailureMessage.remoteNotAllowed(remote.ip), context: context)
            return
        }
        if case .forwardProxy = mode, let certificatePage, serveCertificatePage(certificatePage, exchange: exchange, context: context) {
            return
        }
        if case .intercepted(let origin) = mode {
            handleIntercepted(exchange, origin: origin, context: context)
            return
        }
        if case .reverse(let target) = mode {
            handleReverse(exchange, target: target, context: context)
            return
        }
        if request.head.method == .CONNECT {
            handleConnect(exchange, context: context)
            return
        }
        guard let target = ProxyTarget(absoluteURI: request.head.uri) else {
            if rules.snapshot.allowListActive {
                events.suppress(exchange.id)
            }
            exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .failed, detail: FailureMessage.notAbsoluteURI))
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, completed: false)))
            fail(exchange, status: .badRequest, reason: .badRequest, message: FailureMessage.notAbsoluteURI, context: context)
            return
        }
        exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "HTTP/\(request.head.version.major).\(request.head.version.minor)"))
        let snapshot = rules.snapshot
        if !snapshot.allows(url: exchange.rawURL, method: request.head.method.rawValue) {
            events.suppress(exchange.id)
        }
        if !exchange.isWebSocket {
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .plainHTTP, completed: false)))
        }
        Self.logger.info("\(request.head.method.rawValue, privacy: .public) \(exchange.rawURL, privacy: .public)")
        let condition = network.snapshot.condition(url: exchange.rawURL, method: request.head.method.rawValue)
        applyUploadThrottle(condition?.profile, exchange: exchange, host: target.host, connectionLevel: exchange.isWebSocket, context: context)
        runInterceptors(
            exchange,
            snapshot: snapshot,
            target: target,
            scheme: "http",
            route: UpstreamRoute(tls: nil, reusePersistent: false, profile: exchange.isWebSocket ? condition?.profile : nil),
            context: context
        )
    }

    func channelInactive(context: ChannelHandlerContext) {
        clientActive = false
        if let pendingBreakpoint {
            breakpoints.cancel(pendingBreakpoint)
        }
        upstream?.close(promise: nil)
        upstream = nil
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if socksMode, let channelEvent = event as? ChannelEvent, channelEvent == .inputClosed {
            context.close(promise: nil)
            return
        }
        if case .intercepted(let origin) = mode, let tlsEvent = event as? TLSUserEvent,
           case .handshakeCompleted(let negotiated) = tlsEvent {
            tlsStage = PipelineStage(
                kind: .tlsIntercept,
                outcome: .passed,
                detail: "leaf for \(origin.serverName), ALPN \(negotiated ?? "none")",
                duration: ContinuousClock.now - tlsStart
            )
            origin.connectGuard.succeed()
            let pipeline = context.pipeline.syncOperations
            pipeline.removeHandler(origin.connectGuard, promise: nil)
            pipeline.removeHandler(origin.helloTimer, promise: nil)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if case .intercepted(let origin) = mode, TLSInterceptor.isTLSError(error) {
            if tlsStage == nil {
                let described = TLSFailureDescription.client(error)
                Self.logger.notice("client TLS failed for \(origin.serverName, privacy: .public): \(String(describing: error), privacy: .public)")
                origin.connectGuard.fail(described.reason, described.message)
            } else {
                Self.logger.debug("client TLS closed: \(String(describing: error), privacy: .public)")
            }
            context.close(promise: nil)
            return
        }
        Self.logger.error("client channel error: \(String(describing: error), privacy: .public)")
        if error is HTTPParserError, !rules.snapshot.allowListActive {
            let accept = PipelineStage(kind: .accept, outcome: .passed, detail: Self.describe(context.channel.remoteAddress))
            let message = FailureMessage.malformedRequest(error)
            complete(Flow(
                connectionID: connectionID,
                request: Domain.HTTPRequestHead(method: "INVALID", url: URL(string: "/")!, headers: []),
                response: Domain.HTTPResponseHead(statusCode: 400, headers: [HTTPHeader(name: "connection", value: "close")]),
                startedAt: Date(),
                duration: .zero,
                requestBodyBytes: 0,
                responseBodyBytes: 0,
                stages: [accept, PipelineStage(kind: .detectProtocol, outcome: .failed, detail: message), PipelineStage(kind: .record, outcome: .passed)],
                reason: .badRequest,
                failure: message,
                failureCode: FailureMessage.code(from: message),
                client: client
            ))
        }
        context.close(promise: nil)
    }

    struct UpstreamRoute {
        let tls: UpstreamTLSParameters?
        let reusePersistent: Bool
        var shared: SharedUpstream?
        var profile: NetworkProfile?
    }

    func forward(_ exchange: Exchange, to target: ProxyTarget, route: UpstreamRoute, context: ChannelHandlerContext) {
        let route = exchange.isWebSocket ? UpstreamRoute(tls: route.tls, reusePersistent: false, profile: route.profile) : route
        var head = Self.upstreamHead(for: exchange.request, target: target, keepAlive: route.reusePersistent || exchange.isWebSocket)
        if exchange.isWebSocket {
            head.headers.replaceOrAdd(name: "connection", value: "Upgrade")
            head.headers.replaceOrAdd(name: "upgrade", value: exchange.request.head.headers.first(name: "upgrade") ?? "websocket")
        }
        dispatch(exchange, head: head, to: target, route: route, attempt: 0, since: ContinuousClock.now, context: context)
    }

    func dispatch(
        _ exchange: Exchange,
        head: NIOHTTP1.HTTPRequestHead,
        to target: ProxyTarget,
        route: UpstreamRoute,
        attempt: Int,
        since upstreamStart: ContinuousClock.Instant,
        context: ChannelHandlerContext
    ) {
        let relay = ResponseRelay(
            handler: self,
            context: context,
            exchange: exchange,
            head: head,
            target: target,
            route: route,
            attempt: attempt,
            started: upstreamStart
        )
        currentRelay = relay
        obtainUpstream(target: target, route: route, forceNew: attempt > 0, webSocket: exchange.isWebSocket, context: context) { result in
            switch result {
            case .success(let obtained):
                let connection = obtained.connection
                relay.reused = obtained.reused
                relay.upstream = connection
                guard self.clientActive else {
                    connection.channel.close(promise: nil)
                    relay.fail(UpstreamResponseHandler.ClosedBeforeResponse(), beforeHead: true)
                    return
                }
                self.upstream = connection.channel
                connection.handler.expect(relay)
                let channel = connection.channel
                var head = head
                if let proxyRoute = connection.viaHTTPProxy, head.uri.hasPrefix("/") {
                    head.uri = proxyRoute.absolutePrefix + head.uri
                    if let authorization = proxyRoute.authorization {
                        head.headers.replaceOrAdd(name: "proxy-authorization", value: authorization)
                    }
                }
                if connection.isHTTP2, exchange.request.head.headers[canonicalForm: "te"].contains(where: { $0.lowercased() == "trailers" }) {
                    head.headers.add(name: "te", value: "trailers")
                }
                channel.write(HTTPClientRequestPart.head(head), promise: nil)
                if exchange.bodyBuffered {
                    exchange.bodyPipe.sendBuffered(exchange.request.body, to: channel)
                } else if attempt > 0 {
                    exchange.bodyPipe.replay(into: channel)
                } else {
                    exchange.bodyPipe.attach(channel)
                    self.resumeClientReads()
                }
            case .failure(let error):
                relay.fail(error, beforeHead: true)
            }
        }
    }

    func retryOrFinish(_ relay: ResponseRelay, error: Error, context: ChannelHandlerContext) {
        let exchange = relay.exchange
        if SharedUpstream.isRetryable(error) {
            relay.route.shared?.markBroken()
        }
        if relay.attempt == 0, relay.reused, SharedUpstream.isRetryable(error),
           clientActive, !lifecycle.isStopping, Self.isIdempotent(exchange.request.head.method),
           exchange.bodyBuffered || exchange.bodyPipe.isReplayable {
            Self.logger.notice("reused upstream closed, retrying \(exchange.rawURL, privacy: .public) once")
            dispatch(exchange, head: relay.head, to: relay.target, route: relay.route, attempt: 1, since: relay.started, context: context)
            return
        }
        finishUpstream(.failure(error), exchange: exchange, target: relay.target, retried: relay.attempt > 0, since: relay.started, context: context)
    }

    func clearUpstream() {
        upstream = nil
    }


    func finishUpstream(
        _ result: Result<NIOHTTPClientResponseFull, Error>,
        exchange: Exchange,
        target: ProxyTarget,
        retried: Bool,
        since upstreamStart: ContinuousClock.Instant,
        context: ChannelHandlerContext
    ) {
        let elapsed = ContinuousClock.now - upstreamStart
        let retryNote = retried ? ", thử lại 1 lần sau khi kết nối cũ bị đóng" : ""
        guard clientActive else {
            Self.logger.notice("client left before response for \(exchange.rawURL, privacy: .public)")
            let message = cancellationMessage(FailureMessage.clientClosedBeforeResponse)
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .failed, detail: message, duration: elapsed))
            complete(exchange.flow(connectionID: connectionID, response: nil, reason: .clientCancelled, failure: message))
            return
        }
        switch result {
        case .success(let response):
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .passed, detail: target.authority + retryNote, duration: elapsed))
            respond(with: response, to: exchange, context: context)
        case .failure(let error) where lifecycle.isStopping:
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .failed, detail: FailureMessage.proxyStopped, duration: elapsed))
            complete(exchange.flow(connectionID: connectionID, response: nil, reason: .clientCancelled, failure: FailureMessage.proxyStopped))
            Self.logger.notice("dropping \(exchange.rawURL, privacy: .public) on shutdown: \(String(describing: error), privacy: .public)")
            context.close(promise: nil)
        case .failure(let error):
            let timedOut = Self.isTimeout(error)
            let tlsFailed = TLSInterceptor.isTLSError(error)
            let message = FailureMessage.upstream(error)
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .failed, detail: message + retryNote, duration: elapsed))
            fail(
                exchange,
                status: timedOut ? .gatewayTimeout : .badGateway,
                reason: timedOut ? .upstreamTimeout : (tlsFailed ? .upstreamTLSFailed : .upstreamUnreachable),
                message: message,
                context: context
            )
        }
    }

    static func isIdempotent(_ method: HTTPMethod) -> Bool {
        [.GET, .HEAD, .OPTIONS, .PUT, .DELETE].contains(method)
    }

    func respond(
        with response: NIOHTTPClientResponseFull,
        to exchange: Exchange,
        failure: (reason: FlowReason, message: String)? = nil,
        skipBreakpoint: Bool = false,
        context: ChannelHandlerContext
    ) {
        if let pacer = exchange.downloadPacer, !exchange.responsePaced {
            exchange.responsePaced = true
            pacer.schedule(bytes: response.body?.readableBytes ?? 0) {
                self.respond(with: response, to: exchange, failure: failure, skipBreakpoint: skipBreakpoint, context: context)
            }
            return
        }
        if failure == nil, exchange.script != nil, !exchange.responseScriptDone {
            runResponseScript(response, exchange: exchange, skipBreakpoint: skipBreakpoint, context: context)
            return
        }
        if !skipBreakpoint, failure == nil,
           let breakpoint = rules.snapshot.firstBreakpoint(url: exchange.rawURL, method: exchange.request.head.method.rawValue, phase: .response) {
            pauseResponse(response, at: breakpoint, exchange: exchange, context: context)
            return
        }
        let request = exchange.request
        let keepAlive = exchange.clientKeepAlive
        let bodyBytes = response.body?.readableBytes ?? 0
        var headers = response.head.headers
        Self.removeHopByHop(from: &headers)
        let code = response.head.status.code
        let mayHaveBody = Self.allowsBody(status: response.head.status, method: request.head.method)
        if (100..<200).contains(code) || code == 204 {
            headers.remove(name: "content-length")
        } else if mayHaveBody && !headers.contains(name: "content-length") {
            headers.add(name: "content-length", value: String(bodyBytes))
        }
        if !keepAlive {
            headers.add(name: "connection", value: "close")
        }
        let sentBody = mayHaveBody ? response.body : nil
        let head = NIOHTTP1.HTTPResponseHead(version: request.head.version, status: response.head.status, headers: headers)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        if let body = sentBody, body.readableBytes > 0 {
            context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
        }
        context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { result in
            switch result {
            case .success:
                let flow = exchange.flow(
                    connectionID: self.connectionID,
                    response: response.head,
                    responseBody: sentBody,
                    reason: failure?.reason ?? self.successReason,
                    failure: failure?.message
                )
                Self.logger.notice("\(request.head.method.rawValue, privacy: .public) \(exchange.rawURL, privacy: .public) \(code) \(flow.durationMilliseconds)ms \(bodyBytes)B")
                self.complete(flow)
            case .failure(let error):
                Self.logger.notice("could not deliver response for \(exchange.rawURL, privacy: .public): \(String(describing: error), privacy: .public)")
                self.complete(exchange.flow(
                    connectionID: self.connectionID,
                    response: response.head,
                    responseBody: response.body,
                    reason: .clientCancelled,
                    failure: self.cancellationMessage(FailureMessage.clientWriteFailed(error))
                ))
            }
            if !keepAlive {
                context.close(promise: nil)
            }
        }
    }

    func fail(
        _ exchange: Exchange,
        status: HTTPResponseStatus,
        reason: FlowReason,
        message: String,
        context: ChannelHandlerContext
    ) {
        exchange.bodyPipe.discard()
        if socksMode, exchange.request.head.method == .CONNECT {
            let reply = Self.socksReply(code: Self.socksCode(for: status))
            context.writeAndFlush(NIOAny(reply)).assumeIsolated().whenComplete { _ in
                context.close(promise: nil)
            }
            Self.logger.notice("SOCKS CONNECT \(exchange.rawURL, privacy: .public) failed: \(message, privacy: .public)")
            complete(exchange.flow(connectionID: connectionID, response: nil, reason: reason, failure: message))
            return
        }
        Self.logger.notice("\(exchange.request.head.method.rawValue, privacy: .public) \(exchange.rawURL, privacy: .public) \(status.code): \(message, privacy: .public)")
        let body = exchange.request.head.method == .HEAD ? ByteBuffer() : ByteBuffer(string: "Mercury: \(message)\n")
        let head = NIOHTTP1.HTTPResponseHead(
            version: .http1_1,
            status: status,
            headers: HTTPHeaders([
                ("content-type", "text/plain; charset=utf-8"),
                ("content-length", String(body.readableBytes)),
            ] + (exchange.isHTTP2 ? [] : [("connection", "close")]))
        )
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        if body.readableBytes > 0 {
            context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
        }
        context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { _ in
            context.close(promise: nil)
        }
        complete(exchange.flow(connectionID: connectionID, response: head, reason: reason, failure: message))
    }

    static func allowsBody(status: HTTPResponseStatus, method: HTTPMethod) -> Bool {
        let code = status.code
        return method != .HEAD && !(100..<200).contains(code) && code != 204 && code != 304
    }

    private static func upstreamHead(for request: NIOHTTPServerRequestFull, target: ProxyTarget, keepAlive: Bool) -> NIOHTTP1.HTTPRequestHead {
        var headers = request.head.headers
        removeHopByHop(from: &headers)
        headers.replaceOrAdd(name: "host", value: target.authority)
        let bodyBytes = request.body?.readableBytes ?? 0
        if bodyBytes > 0 {
            headers.replaceOrAdd(name: "content-length", value: String(bodyBytes))
        }
        if !keepAlive {
            headers.add(name: "connection", value: "close")
        }
        return NIOHTTP1.HTTPRequestHead(version: .http1_1, method: request.head.method, uri: target.originForm, headers: headers)
    }

    static func removeHopByHop(from headers: inout HTTPHeaders) {
        let listed = headers[canonicalForm: "connection"].map(String.init)
        (hopByHopHeaders + listed).forEach { headers.remove(name: $0) }
    }

    static func isTimeout(_ error: Error) -> Bool {
        if case ChannelError.connectTimeout = error {
            return true
        }
        return error is UpstreamResponseHandler.ReadTimeout
    }

    static let clientLookupTimeout = TimeAmount.milliseconds(250)
    static let keepAliveIdleTimeout = TimeAmount.seconds(60)

    static func describe(_ address: SocketAddress?) -> String? {
        guard let address, let ip = address.ipAddress, let port = address.port else {
            return address.map { "\($0)" }
        }
        return ip.contains(":") ? "[\(ip)]:\(port)" : "\(ip):\(port)"
    }

    static func pointsAtThisListener(host: String, port: Int, context: ChannelHandlerContext) -> Bool {
        guard port == context.channel.localAddress?.port else { return false }
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if name == "localhost" || name == "0.0.0.0" || name == "::" {
            return true
        }
        return RemoteAccessGate.isLocal(RemoteAccessGate.normalize(name))
    }

    static func isLoopback(_ address: SocketAddress) -> Bool {
        guard let ip = address.ipAddress else { return false }
        return ip.hasPrefix("127.") || ip == "::1" || ip.hasPrefix("::ffff:127.")
    }

    static func redactingUserInfo(_ headers: HTTPHeaders) -> [HTTPHeader] {
        headers.map { header in
            guard header.name.lowercased() == "host", let userInfoEnd = header.value.lastIndex(of: "@") else {
                return HTTPHeader(name: header.name, value: header.value)
            }
            return HTTPHeader(name: header.name, value: String(header.value[header.value.index(after: userInfoEnd)...]))
        }
    }

    static func domainHeaders(_ headers: HTTPHeaders) -> [HTTPHeader] {
        headers.map { HTTPHeader(name: $0.name, value: $0.value) }
    }

    var successReason: FlowReason {
        if case .intercepted = mode {
            return .decrypted
        }
        return .plainHTTP
    }

    private func handleIntercepted(_ exchange: Exchange, origin: InterceptedOrigin, context: ChannelHandlerContext) {
        let request = exchange.request
        let tls = tlsStage ?? PipelineStage(kind: .tlsIntercept, outcome: .passed, detail: "leaf for \(origin.serverName)")
        exchange.stages = origin.stages + [tls]
        let defaultAuthority = origin.port == 443 ? origin.serverName : "\(origin.serverName):\(origin.port)"
        let authority = request.head.headers.first(name: "host") ?? defaultAuthority
        let uri = request.head.uri
        exchange.rawURL = "https://\(authority)\(uri)"
        exchange.url = ProxyTarget.displayURL(for: exchange.rawURL)
        guard request.head.method != .CONNECT, uri.hasPrefix("/"), let originForm = ProxyTarget.originForm(Substring(uri)) else {
            if rules.snapshot.allowListActive {
                events.suppress(exchange.id)
            }
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, completed: false)))
            fail(exchange, status: .badRequest, reason: .badRequest, message: FailureMessage.notOriginFormInsideTLS, context: context)
            return
        }
        let snapshot = rules.snapshot
        if !snapshot.allows(url: exchange.rawURL, method: request.head.method.rawValue) {
            events.suppress(exchange.id)
        }
        if !exchange.isWebSocket {
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .decrypted, completed: false)))
        }
        Self.logger.info("decrypted \(request.head.method.rawValue, privacy: .public) \(exchange.rawURL, privacy: .public)")
        let target = ProxyTarget(host: origin.connectHost, port: origin.port, authority: authority, originForm: originForm)
        let condition = network.snapshot.condition(url: exchange.rawURL, method: request.head.method.rawValue)
        applyUploadThrottle(condition?.profile, exchange: exchange, host: origin.connectHost, connectionLevel: false, context: context)
        let route = UpstreamRoute(
            tls: UpstreamTLSParameters(context: origin.upstreamTLS, serverName: origin.serverName, customRoots: origin.customRoots),
            reusePersistent: true,
            shared: origin.shared
        )
        runInterceptors(exchange, snapshot: snapshot, target: target, scheme: "https", route: route, context: context)
    }

    private func obtainUpstream(
        target: ProxyTarget,
        route: UpstreamRoute,
        forceNew: Bool,
        webSocket: Bool = false,
        context: ChannelHandlerContext,
        then: @escaping (Result<(connection: UpstreamConnection, reused: Bool), Error>) -> Void
    ) {
        if let shared = route.shared, !webSocket {
            shared.acquire(forceNew: forceNew, then: then)
            return
        }
        let readTimeout = timeouts.read
        let maxBodyBytes = maxBodyBytes
        let tls = route.tls
        let keepAlive = route.reusePersistent
        let policy = network.snapshot
        let viaHTTPProxy = tls == nil ? UpstreamConnector.plainHTTPProxyRoute(host: target.host, port: target.port, policy: policy) : nil
        UpstreamConnector.connect(
            host: target.host,
            port: target.port,
            policy: policy,
            options: UpstreamConnector.Options(connectTimeout: timeouts.connect, profile: route.profile, forwardPlainHTTP: viaHTTPProxy != nil),
            on: context.eventLoop
        )
        .assumeIsolated()
        .whenComplete { result in
            then(result.flatMap { channel in
                Result {
                    try Self.addUpstreamHandlers(
                        to: channel.pipeline.syncOperations,
                        readTimeout: readTimeout,
                        maxBodyBytes: maxBodyBytes,
                        tls: tls,
                        keepAlive: keepAlive,
                        webSocket: webSocket
                    )
                    return (
                        UpstreamConnection(
                            channel: channel,
                            handler: try channel.pipeline.syncOperations.handler(type: UpstreamResponseHandler.self),
                            viaHTTPProxy: viaHTTPProxy
                        ),
                        false
                    )
                }
            })
        }
    }

    struct UpstreamTLSParameters: Sendable {
        let context: NIOSSLContext
        let serverName: String
        let customRoots: [Certificate]?
    }

    func applyUploadThrottle(_ profile: NetworkProfile?, exchange: Exchange, host: String, connectionLevel: Bool, context: ChannelHandlerContext) {
        let policy = network.snapshot
        var notes: [String] = []
        if let profile {
            notes.append("mạng \(profile.name)")
            if connectionLevel {
                if !uploadThrottled {
                    uploadThrottled = true
                    let handler = ThrottleHandler(profile: profile, upload: true, bucket: policy.bucket(for: profile, upload: true))
                    try? context.pipeline.syncOperations.addHandler(handler, position: .first)
                }
            } else {
                let upload = BodyPacer(profile: profile, bucket: policy.bucket(for: profile, upload: true), applyLatency: false, eventLoop: context.eventLoop)
                upload.onDrain = { [weak self] in self?.resumeClientReads() }
                exchange.bodyPipe.pacer = upload
                exchange.downloadPacer = BodyPacer(profile: profile, bucket: policy.bucket(for: profile, upload: false), applyLatency: true, eventLoop: context.eventLoop)
            }
        }
        if let address = policy.address(for: host) {
            notes.append("DNS \(host) → \(address)")
        }
        if let proxy = policy.externalProxy(for: host) {
            notes.append("qua proxy ngoài \(proxy.kind.rawValue)://\(proxy.host):\(proxy.port)")
        }
        exchange.networkNote = notes.isEmpty ? "" : " · " + notes.joined(separator: " · ")
    }

    static func socksReply(code: UInt8) -> ByteBuffer {
        ByteBuffer(bytes: [0x05, code, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
    }

    static func socksCode(for status: HTTPResponseStatus) -> UInt8 {
        switch status.code {
        case 403, 451: 0x02
        case 504: 0x06
        case 400: 0x01
        default: 0x05
        }
    }

    func writeConnectEstablished(context: ChannelHandlerContext) -> EventLoopFuture<Void> {
        if socksMode {
            return context.writeAndFlush(NIOAny(Self.socksReply(code: 0x00)))
        }
        context.write(wrapOutboundOut(.head(Self.connectEstablished)), promise: nil)
        return context.writeAndFlush(wrapOutboundOut(.end(nil)))
    }

    private func handleReverse(_ exchange: Exchange, target reverse: ReverseProxyTarget, context: ChannelHandlerContext) {
        let request = exchange.request
        let uri = request.head.uri
        guard uri.hasPrefix("/"), let originForm = ProxyTarget.originForm(Substring(reverse.basePath + uri)) else {
            exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .failed, detail: FailureMessage.notOriginFormInsideTLS))
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, completed: false)))
            fail(exchange, status: .badRequest, reason: .badRequest, message: FailureMessage.notOriginFormInsideTLS, context: context)
            return
        }
        exchange.rawURL = "\(reverse.scheme)://\(reverse.authority)\(originForm)"
        exchange.url = ProxyTarget.displayURL(for: exchange.rawURL)
        exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "reverse proxy → \(reverse.scheme)://\(reverse.authority)"))
        let snapshot = rules.snapshot
        if !snapshot.allows(url: exchange.rawURL, method: request.head.method.rawValue) {
            events.suppress(exchange.id)
        }
        if !exchange.isWebSocket {
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .plainHTTP, completed: false)))
        }
        if Self.pointsAtThisListener(host: reverse.host, port: reverse.port, context: context) {
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .skipped, detail: FailureMessage.reverseProxyLoop))
            respondLocally(exchange, status: .custom(code: 508, reasonPhrase: "Loop Detected"), failure: (.badRequest, FailureMessage.reverseProxyLoop), context: context)
            return
        }
        let condition = network.snapshot.condition(url: exchange.rawURL, method: request.head.method.rawValue)
        applyUploadThrottle(condition?.profile, exchange: exchange, host: reverse.host, connectionLevel: exchange.isWebSocket, context: context)
        let authority = reverse.preserveHostHeader ? (request.head.headers.first(name: "host") ?? reverse.authority) : reverse.authority
        var tls: UpstreamTLSParameters?
        if reverse.scheme == "https" {
            guard let reverseTLS = network.snapshot.clientTLS(for: reverse.host, alpn: false) ?? mapRemoteTLS else {
                fail(exchange, status: .badGateway, reason: .upstreamTLSFailed, message: FailureMessage.noTLSContext, context: context)
                return
            }
            tls = UpstreamTLSParameters(context: reverseTLS, serverName: reverse.host, customRoots: nil)
        }
        runInterceptors(
            exchange,
            snapshot: snapshot,
            target: ProxyTarget(host: reverse.host, port: reverse.port, authority: authority, originForm: originForm),
            scheme: reverse.scheme,
            route: UpstreamRoute(tls: tls, reusePersistent: false, profile: exchange.isWebSocket ? condition?.profile : nil),
            context: context
        )
    }

    static func addUpstreamHandlers(
        to pipeline: ChannelPipeline.SynchronousOperations,
        readTimeout: TimeAmount,
        maxBodyBytes: Int,
        tls: UpstreamTLSParameters?,
        keepAlive: Bool,
        webSocket: Bool = false
    ) throws {
        try pipeline.addHandler(IdleStateHandler(allTimeout: readTimeout))
        if let tls {
            let serverName = TLSInterceptor.isIPAddress(tls.serverName) ? nil : tls.serverName
            try pipeline.addHandler(NIOSSLClientHandler(context: tls.context, serverHostname: serverName))
        }
        try pipeline.addHTTPClientHandlers(leftOverBytesStrategy: webSocket ? .forwardBytes : .dropBytes)
        try pipeline.addHandler(UpstreamResponseHandler(
            keepAlive: keepAlive,
            tlsServerName: tls?.serverName,
            customRoots: tls?.customRoots
        ))
    }

    static func addHTTPServerHandlers(
        to pipeline: ChannelPipeline.SynchronousOperations,
        makeHandler: (ClientEOFReader) -> HTTPProxyHandler,
        maxBodyBytes: Int
    ) throws {
        let eofReader = ClientEOFReader()
        try pipeline.addHandler(eofReader)
        try pipeline.addHandler(HTTPResponseEncoder())
        try pipeline.addHandler(ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes)))
        try pipeline.addHandler(HTTPServerPipelineHandler())
        try pipeline.addHandler(NIOHTTPResponseHeadersValidator())
        try pipeline.addHandler(HTTPServerProtocolErrorHandler())
        try pipeline.addHandler(makeHandler(eofReader))
    }
}
