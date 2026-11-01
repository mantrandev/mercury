import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOTLS
import os
import X509

final class HTTPProxyHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = NIOHTTPServerRequestFull
    typealias OutboundOut = HTTPServerResponsePart

    struct Timeouts {
        let connect: TimeAmount
        let read: TimeAmount
        let clientHello: TimeAmount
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
    }

    struct UpstreamConnection {
        let channel: Channel
        let handler: UpstreamResponseHandler
    }

    enum Mode {
        case forwardProxy(TLSInterceptor?)
        case intercepted(InterceptedOrigin)
    }

    final class Exchange {
        let id = UUID()
        let request: NIOHTTPServerRequestFull
        var url: URL
        var rawURL: String
        var redactHostUserInfo = false
        let startedAt = Date()
        let clockStart = ContinuousClock.now
        var stages: [PipelineStage]
        let client: ClientApp?

        init(request: NIOHTTPServerRequestFull, stages: [PipelineStage], client: ClientApp?) {
            self.request = request
            self.client = client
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
            completed: Bool = true
        ) -> Flow {
            Flow(
                id: id,
                connectionID: connectionID,
                request: Domain.HTTPRequestHead(
                    method: request.head.method.rawValue,
                    url: url,
                    headers: redactHostUserInfo ? HTTPProxyHandler.redactingUserInfo(request.head.headers) : HTTPProxyHandler.domainHeaders(request.head.headers),
                    rawURL: rawURL
                ),
                response: response.map {
                    Domain.HTTPResponseHead(statusCode: Int($0.status.code), headers: HTTPProxyHandler.domainHeaders($0.headers))
                },
                startedAt: startedAt,
                duration: completed ? ContinuousClock.now - clockStart : .zero,
                requestBodyBytes: transferred?.fromClient ?? request.body?.readableBytes ?? 0,
                responseBodyBytes: transferred?.fromUpstream ?? responseBody?.readableBytes ?? 0,
                requestBody: request.body.map { Data($0.readableBytesView) } ?? Data(),
                responseBody: responseBody.map { Data($0.readableBytesView) } ?? Data(),
                stages: completed ? stages + [PipelineStage(kind: .record, outcome: .passed)] : stages,
                reason: reason,
                failure: failure,
                failureCode: failure.flatMap(FailureMessage.code(from:)),
                client: client
            )
        }
    }

    private static let logger = Logger(subsystem: "proxy_woman", category: "HTTPProxyHandler")
    private static let hopByHopHeaders = [
        "connection", "proxy-connection", "keep-alive", "proxy-authorization", "proxy-authenticate",
        "te", "trailer", "transfer-encoding", "upgrade",
    ]

    let events: AsyncStream<FlowEvent>.Continuation
    let maxBodyBytes: Int
    let timeouts: Timeouts
    let connectionID: UUID
    let mode: Mode
    private let tlsStart = ContinuousClock.now
    private var tlsStage: PipelineStage?
    private var upstream: Channel?
    private var persistentUpstream: UpstreamConnection?
    var clientActive = true

    let lifecycle: ProxyLifecycle
    private let eofReader: ClientEOFReader?
    private let clientResolver: ClientAppResolver?
    private(set) var client: ClientApp?
    private var clientLookup: EventLoopFuture<ClientApp?>?
    private var clientResolved: Bool

    init(
        events: AsyncStream<FlowEvent>.Continuation,
        maxBodyBytes: Int,
        timeouts: Timeouts,
        lifecycle: ProxyLifecycle,
        eofReader: ClientEOFReader?,
        mode: Mode,
        connectionID: UUID = UUID(),
        persistentUpstream: UpstreamConnection? = nil,
        clientResolver: ClientAppResolver? = nil,
        client: ClientApp? = nil
    ) {
        self.clientResolver = clientResolver
        self.client = client
        self.clientResolved = clientResolver == nil
        self.mode = mode
        self.persistentUpstream = persistentUpstream
        self.connectionID = connectionID
        self.events = events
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

    func handlerAdded(context: ChannelHandlerContext) {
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
        let request = unwrapInboundIn(data)
        eofReader?.requestStarted()
        guard clientResolved || clientLookup == nil else {
            clientLookup?.assumeIsolated().whenComplete { result in
                self.client = (try? result.get()) ?? nil
                self.clientResolved = true
                self.handle(request, context: context)
            }
            return
        }
        clientResolved = true
        handle(request, context: context)
    }

    private func handle(_ request: NIOHTTPServerRequestFull, context: ChannelHandlerContext) {
        let accept = PipelineStage(kind: .accept, outcome: .passed, detail: Self.describe(context.channel.remoteAddress))
        let exchange = Exchange(request: request, stages: [accept], client: client)
        if case .intercepted(let origin) = mode {
            handleIntercepted(exchange, origin: origin, context: context)
            return
        }
        if request.head.method == .CONNECT {
            handleConnect(exchange, context: context)
            return
        }
        guard let target = ProxyTarget(absoluteURI: request.head.uri) else {
            exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .failed, detail: FailureMessage.notAbsoluteURI))
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, completed: false)))
            fail(exchange, status: .badRequest, reason: .badRequest, message: FailureMessage.notAbsoluteURI, context: context)
            return
        }
        exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "HTTP/\(request.head.version.major).\(request.head.version.minor)"))
        events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .plainHTTP, completed: false)))
        Self.logger.info("\(request.head.method.rawValue, privacy: .public) \(exchange.rawURL, privacy: .public)")
        forward(exchange, to: target, context: context)
    }

    func channelInactive(context: ChannelHandlerContext) {
        clientActive = false
        upstream?.close(promise: nil)
        upstream = nil
        persistentUpstream?.channel.close(promise: nil)
        persistentUpstream = nil
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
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
        if error is HTTPParserError {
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

    private func forward(
        _ exchange: Exchange,
        to target: ProxyTarget,
        upstreamTLS: InterceptedOrigin? = nil,
        context: ChannelHandlerContext
    ) {
        let head = Self.upstreamHead(for: exchange.request, target: target, keepAlive: upstreamTLS != nil)
        exchange.stages.append(PipelineStage(kind: .interceptors, outcome: .skipped, detail: "no rules"))
        dispatch(exchange, head: head, to: target, upstreamTLS: upstreamTLS, attempt: 0, since: ContinuousClock.now, context: context)
    }

    private func dispatch(
        _ exchange: Exchange,
        head: NIOHTTP1.HTTPRequestHead,
        to target: ProxyTarget,
        upstreamTLS: InterceptedOrigin?,
        attempt: Int,
        since upstreamStart: ContinuousClock.Instant,
        context: ChannelHandlerContext
    ) {
        let promise = context.eventLoop.makePromise(of: NIOHTTPClientResponseFull.self)
        let keepUpstream = upstreamTLS != nil
        let body = exchange.request.body
        var reused = false

        obtainUpstream(target: target, origin: upstreamTLS, forceNew: attempt > 0, context: context) { result in
            switch result {
            case .success(let obtained):
                let connection = obtained.connection
                reused = obtained.reused
                guard self.clientActive else {
                    promise.fail(UpstreamResponseHandler.ClosedBeforeResponse())
                    connection.channel.close(promise: nil)
                    return
                }
                self.upstream = connection.channel
                if keepUpstream {
                    self.persistentUpstream = connection
                }
                connection.handler.expect(promise)
                let channel = connection.channel
                channel.write(HTTPClientRequestPart.head(head), promise: nil)
                if let body, body.readableBytes > 0 {
                    channel.write(HTTPClientRequestPart.body(.byteBuffer(body)), promise: nil)
                }
                channel.writeAndFlush(HTTPClientRequestPart.end(nil)).whenFailure { error in
                    promise.fail(error)
                    channel.close(promise: nil)
                }
            case .failure(let error):
                promise.fail(error)
            }
        }

        promise.futureResult.assumeIsolated().whenComplete { result in
            self.upstream = nil
            if case .failure(let error) = result {
                self.persistentUpstream?.channel.close(promise: nil)
                self.persistentUpstream = nil
                if attempt == 0, reused, error is UpstreamResponseHandler.ClosedBeforeResponse,
                   self.clientActive, !self.lifecycle.isStopping, Self.isIdempotent(exchange.request.head.method) {
                    Self.logger.notice("reused upstream closed, retrying \(exchange.rawURL, privacy: .public) once")
                    self.dispatch(exchange, head: head, to: target, upstreamTLS: upstreamTLS, attempt: 1, since: upstreamStart, context: context)
                    return
                }
            }
            self.finishUpstream(result, exchange: exchange, target: target, retried: attempt > 0, since: upstreamStart, context: context)
        }
    }

    private func finishUpstream(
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

    private static func isIdempotent(_ method: HTTPMethod) -> Bool {
        [.GET, .HEAD, .OPTIONS, .PUT, .DELETE].contains(method)
    }

    private func respond(with response: NIOHTTPClientResponseFull, to exchange: Exchange, context: ChannelHandlerContext) {
        let request = exchange.request
        let keepAlive = request.head.isKeepAlive
        let bodyBytes = response.body?.readableBytes ?? 0
        var headers = response.head.headers
        Self.removeHopByHop(from: &headers)
        let code = response.head.status.code
        let mayHaveBody = request.head.method != .HEAD && !(100..<200).contains(code) && code != 204 && code != 304
        if mayHaveBody && !headers.contains(name: "content-length") {
            headers.add(name: "content-length", value: String(bodyBytes))
        }
        if !keepAlive {
            headers.add(name: "connection", value: "close")
        }
        let head = NIOHTTP1.HTTPResponseHead(version: request.head.version, status: response.head.status, headers: headers)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        if let body = response.body, body.readableBytes > 0 {
            context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
        }
        context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { result in
            switch result {
            case .success:
                let flow = exchange.flow(connectionID: self.connectionID, response: response.head, responseBody: response.body, reason: self.successReason)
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
        Self.logger.notice("\(exchange.request.head.method.rawValue, privacy: .public) \(exchange.rawURL, privacy: .public) \(status.code): \(message, privacy: .public)")
        let body = exchange.request.head.method == .HEAD ? ByteBuffer() : ByteBuffer(string: "proxy_woman: \(message)\n")
        let head = NIOHTTP1.HTTPResponseHead(
            version: .http1_1,
            status: status,
            headers: HTTPHeaders([
                ("content-type", "text/plain; charset=utf-8"),
                ("content-length", String(body.readableBytes)),
                ("connection", "close"),
            ])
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

    private static func removeHopByHop(from headers: inout HTTPHeaders) {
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

    static func describe(_ address: SocketAddress?) -> String? {
        guard let address, let ip = address.ipAddress, let port = address.port else {
            return address.map { "\($0)" }
        }
        return ip.contains(":") ? "[\(ip)]:\(port)" : "\(ip):\(port)"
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

    private var successReason: FlowReason {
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
            events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, completed: false)))
            fail(exchange, status: .badRequest, reason: .badRequest, message: FailureMessage.notOriginFormInsideTLS, context: context)
            return
        }
        events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .decrypted, completed: false)))
        Self.logger.info("decrypted \(request.head.method.rawValue, privacy: .public) \(exchange.rawURL, privacy: .public)")
        let target = ProxyTarget(host: origin.connectHost, port: origin.port, authority: authority, originForm: originForm)
        forward(exchange, to: target, upstreamTLS: origin, context: context)
    }

    private func obtainUpstream(
        target: ProxyTarget,
        origin: InterceptedOrigin?,
        forceNew: Bool,
        context: ChannelHandlerContext,
        then: @escaping (Result<(connection: UpstreamConnection, reused: Bool), Error>) -> Void
    ) {
        if origin != nil, !forceNew, let existing = persistentUpstream, existing.channel.isActive, existing.handler.isReusable {
            then(.success((existing, true)))
            return
        }
        persistentUpstream?.channel.close(promise: nil)
        persistentUpstream = nil
        let readTimeout = timeouts.read
        let maxBodyBytes = maxBodyBytes
        let tls = origin.map { UpstreamTLSParameters(context: $0.upstreamTLS, serverName: $0.serverName, customRoots: $0.customRoots) }
        ClientBootstrap(group: context.eventLoop)
            .connectTimeout(timeouts.connect)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try Self.addUpstreamHandlers(
                        to: channel.pipeline.syncOperations,
                        readTimeout: readTimeout,
                        maxBodyBytes: maxBodyBytes,
                        tls: tls
                    )
                }
            }
            .connect(host: target.host, port: target.port)
            .assumeIsolated()
            .whenComplete { result in
                then(result.flatMap { channel in
                    Result {
                        (
                            UpstreamConnection(
                                channel: channel,
                                handler: try channel.pipeline.syncOperations.handler(type: UpstreamResponseHandler.self)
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

    static func addUpstreamHandlers(
        to pipeline: ChannelPipeline.SynchronousOperations,
        readTimeout: TimeAmount,
        maxBodyBytes: Int,
        tls: UpstreamTLSParameters?
    ) throws {
        try pipeline.addHandler(IdleStateHandler(readTimeout: readTimeout))
        if let tls {
            let serverName = TLSInterceptor.isIPAddress(tls.serverName) ? nil : tls.serverName
            try pipeline.addHandler(NIOSSLClientHandler(context: tls.context, serverHostname: serverName))
        }
        try pipeline.addHTTPClientHandlers()
        try pipeline.addHandler(NIOHTTPClientResponseAggregator(maxContentLength: maxBodyBytes))
        try pipeline.addHandler(UpstreamResponseHandler(
            keepAlive: tls != nil,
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
        try pipeline.addHandler(NIOHTTPServerRequestAggregator(maxContentLength: maxBodyBytes))
        try pipeline.addHandler(makeHandler(eofReader))
    }
}
