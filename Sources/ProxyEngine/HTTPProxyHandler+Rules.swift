import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import os

extension HTTPProxyHandler {
    private static let rulesLogger = Logger(subsystem: "mercury", category: "RulesInterceptor")

    func runInterceptors(
        _ exchange: Exchange,
        snapshot: RuleEngine.Snapshot,
        target: ProxyTarget,
        scheme: String,
        route: UpstreamRoute,
        skipBreakpoint: Bool = false,
        context: ChannelHandlerContext
    ) {
        if !exchange.requestScriptDone, let script = snapshot.firstScript(url: exchange.rawURL, method: exchange.request.head.method.rawValue) {
            runRequestScript(script, exchange: exchange, snapshot: snapshot, target: target, scheme: scheme, route: route, context: context)
            return
        }
        if !skipBreakpoint,
           let breakpoint = snapshot.firstBreakpoint(url: exchange.rawURL, method: exchange.request.head.method.rawValue, phase: .request) {
            pauseRequest(at: breakpoint, exchange: exchange, snapshot: snapshot, target: target, scheme: scheme, route: route, context: context)
            return
        }
        guard let rule = snapshot.firstRule(url: exchange.rawURL, method: exchange.request.head.method.rawValue) else {
            exchange.stages.append(PipelineStage(kind: .interceptors, outcome: .skipped, detail: "0 rule"))
            forward(exchange, to: target, route: route, context: context)
            return
        }
        Self.rulesLogger.notice("rule \(rule.name, privacy: .public) matched \(exchange.rawURL, privacy: .public)")
        switch rule.action {
        case .mapLocal(let response):
            exchange.bodyPipe.discard()
            applyMapLocal(rule, response: response, to: exchange, context: context)
        case .block(let behavior):
            exchange.bodyPipe.discard()
            applyBlock(rule, behavior: behavior, to: exchange, context: context)
        case .mapRemote(let remote):
            applyMapRemote(rule, remote: remote, to: exchange, target: target, scheme: scheme, route: route, context: context)
        }
    }

    private func applyMapLocal(_ rule: Rule, response: MapLocalResponse, to exchange: Exchange, context: ChannelHandlerContext) {
        exchange.stages.append(PipelineStage(kind: .interceptors, outcome: .passed, detail: "Map Local: \(rule.name)"))
        let source = response.directoryPath.map { "thư mục \($0)" } ?? response.filePath.map { "file \($0)" } ?? "nội dung cố định"
        exchange.appliedRules.append(AppliedRule(
            ruleID: rule.id,
            ruleName: rule.name,
            kind: .mapLocal,
            summary: "Trả \(source) thay server, status \(response.statusCode)"
        ))
        let requestPath = exchange.url.path(percentEncoded: false)
        let matcher = rule.matcher
        let started = ContinuousClock.now
        NIOThreadPool.singleton.runIfActive(eventLoop: context.eventLoop) {
            try MapLocalLoader.load(response, requestPath: requestPath, matcher: matcher)
        }.assumeIsolated().whenComplete { result in
            let skipped = PipelineStage(kind: .upstream, outcome: .skipped, detail: "Map Local trả thay server", duration: ContinuousClock.now - started)
            exchange.stages.append(skipped)
            guard self.clientActive else {
                self.complete(exchange.flow(
                    connectionID: self.connectionID,
                    response: nil,
                    reason: .clientCancelled,
                    failure: self.cancellationMessage(FailureMessage.clientClosedBeforeResponse)
                ))
                return
            }
            switch result {
            case .success(.file(let file)):
                self.streamFile(file, to: exchange, context: context)
            case .success(.inline(let loaded)):
                var headers = HTTPHeaders(loaded.headers.map { ($0.name, $0.value) })
                headers.replaceOrAdd(name: "content-length", value: String(loaded.body.count))
                let head = NIOHTTP1.HTTPResponseHead(
                    version: .http1_1,
                    status: HTTPResponseStatus(statusCode: loaded.statusCode),
                    headers: headers
                )
                self.respond(with: NIOHTTPClientResponseFull(head: head, body: ByteBuffer(bytes: loaded.body)), to: exchange, context: context)
            case .failure(let error):
                let message: String
                switch error as? MapLocalLoader.Failure {
                case .outsideDirectory(let path):
                    message = FailureMessage.mapLocalOutsideDirectory(path)
                case .missing(let path):
                    message = FailureMessage.mapLocalMissing(path)
                case nil:
                    message = FailureMessage.mapLocalMissing(String(describing: error))
                }
                self.respondLocally(exchange, status: .notFound, failure: (self.successReason, message), context: context)
            }
        }
    }

    func applyBlock(_ rule: Rule, behavior: BlockBehavior, to exchange: Exchange, context: ChannelHandlerContext) {
        exchange.stages.append(PipelineStage(kind: .interceptors, outcome: .passed, detail: "Block: \(rule.name)"))
        let message = FailureMessage.blocked(by: rule.name)
        switch behavior {
        case .returnStatus(let status):
            exchange.appliedRules.append(AppliedRule(ruleID: rule.id, ruleName: rule.name, kind: .block, summary: "Chặn, trả status \(status)"))
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .skipped, detail: "bị chặn, không gọi server"))
            if exchange.request.head.method == .CONNECT {
                fail(exchange, status: HTTPResponseStatus(statusCode: status), reason: .badRequest, message: message, context: context)
            } else {
                respondLocally(exchange, status: HTTPResponseStatus(statusCode: status), failure: (.badRequest, message), context: context)
            }
        case .dropConnection:
            exchange.appliedRules.append(AppliedRule(ruleID: rule.id, ruleName: rule.name, kind: .block, summary: "Chặn, đóng kết nối"))
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .skipped, detail: "bị chặn, đóng kết nối"))
            complete(exchange.flow(connectionID: connectionID, response: nil, reason: .badRequest, failure: message))
            context.close(promise: nil)
        }
    }

    private func streamFile(_ file: MapLocalLoader.FileSource, to exchange: Exchange, context: ChannelHandlerContext) {
        let request = exchange.request
        let keepAlive = exchange.clientKeepAlive
        let status = HTTPResponseStatus(statusCode: file.statusCode)
        var headers = HTTPHeaders(file.headers.map { ($0.name, $0.value) })
        headers.replaceOrAdd(name: "content-length", value: String(file.size))
        if !keepAlive {
            headers.add(name: "connection", value: "close")
        }
        let head = NIOHTTP1.HTTPResponseHead(version: request.head.version, status: status, headers: headers)
        let sendsBody = Self.allowsBody(status: status, method: request.head.method)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        let bound = NIOLoopBound((handler: self, context: context), eventLoop: context.eventLoop)
        let captured = NIOLoopBoundBox(Data(), eventLoop: context.eventLoop)
        let sent = NIOLoopBoundBox(0, eventLoop: context.eventLoop)
        let limit = Flow.maxStoredBodyBytes
        let fileIO = NonBlockingFileIO(threadPool: .singleton)

        let streamed: EventLoopFuture<Void> = sendsBody
            ? fileIO.openFile(_deprecatedPath: file.path, eventLoop: context.eventLoop).flatMap { handle, region in
                fileIO.readChunked(fileRegion: region, chunkSize: 64 * 1024, allocator: ByteBufferAllocator(), eventLoop: bound.value.context.eventLoop) { chunk in
                    if captured.value.count < limit {
                        captured.value.append(contentsOf: chunk.readableBytesView.prefix(limit - captured.value.count))
                    }
                    let size = chunk.readableBytes
                    return bound.value.context.writeAndFlush(bound.value.handler.wrapOutboundOut(.body(.byteBuffer(chunk)))).map {
                        sent.value += size
                    }
                }.always { _ in
                    try? handle.close()
                }
            }
            : context.eventLoop.makeSucceededVoidFuture()

        streamed.assumeIsolated().whenComplete { result in
            switch result {
            case .success:
                context.writeAndFlush(self.wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { _ in
                    if !keepAlive {
                        context.close(promise: nil)
                    }
                }
                self.complete(exchange.flow(
                    connectionID: self.connectionID,
                    response: head,
                    reason: self.successReason,
                    responseData: (captured.value, sendsBody ? file.size : 0)
                ))
            case .failure(let error):
                context.close(promise: nil)
                self.complete(exchange.flow(
                    connectionID: self.connectionID,
                    response: head,
                    reason: self.clientActive ? self.successReason : .clientCancelled,
                    failure: self.cancellationMessage(FailureMessage.clientWriteFailed(error)),
                    responseData: (Data(captured.value.prefix(sent.value)), sent.value)
                ))
            }
        }
    }

    func respondLocally(
        _ exchange: Exchange,
        status: HTTPResponseStatus,
        failure: (reason: FlowReason, message: String),
        context: ChannelHandlerContext
    ) {
        let body = exchange.request.head.method == .HEAD ? ByteBuffer() : ByteBuffer(string: "Mercury: \(failure.message)\n")
        let head = NIOHTTP1.HTTPResponseHead(
            version: .http1_1,
            status: status,
            headers: HTTPHeaders([("content-type", "text/plain; charset=utf-8"), ("content-length", String(body.readableBytes))])
        )
        respond(with: NIOHTTPClientResponseFull(head: head, body: body), to: exchange, failure: failure, context: context)
    }

    private func applyMapRemote(
        _ rule: Rule,
        remote: MapRemoteTarget,
        to exchange: Exchange,
        target: ProxyTarget,
        scheme: String,
        route: UpstreamRoute,
        context: ChannelHandlerContext
    ) {
        let baseDefaultPort = scheme == "https" ? 443 : 80
        let base = ProxyTarget.parseAuthority(Substring(target.authority), defaultPort: baseDefaultPort)
        let newScheme = (remote.scheme ?? scheme).lowercased()
        let newDefaultPort = newScheme == "https" ? 443 : 80
        let newHost = remote.host ?? base?.host ?? target.host
        let newPort = remote.port ?? (remote.scheme != nil && newScheme != scheme ? newDefaultPort : (base?.port ?? target.port))
        let pathAndQuery = target.originForm.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let newPath = remote.path ?? String(pathAndQuery.first ?? "/")
        let baseQuery = pathAndQuery.count > 1 ? String(pathAndQuery[1]) : nil
        let newQuery = remote.query ?? baseQuery
        let originForm = (newPath.hasPrefix("/") ? newPath : "/" + newPath) + ((newQuery?.isEmpty == false) ? "?\(newQuery!)" : "")
        let hostForURL = newHost.contains(":") ? "[\(newHost)]" : newHost
        let newAuthority = newPort == newDefaultPort ? hostForURL : "\(hostForURL):\(newPort)"
        let newURL = "\(newScheme)://\(newAuthority)\(originForm)"

        exchange.stages.append(PipelineStage(kind: .interceptors, outcome: .passed, detail: "Map Remote: \(rule.name) → \(newURL)"))
        exchange.appliedRules.append(AppliedRule(ruleID: rule.id, ruleName: rule.name, kind: .mapRemote, summary: "Chuyển tới \(newURL)"))

        let loopbackNames: Set<String> = ["127.0.0.1", "localhost", "::1"]
        if loopbackNames.contains(newHost.lowercased()) || newHost.hasPrefix("127."), newPort == context.channel.localAddress?.port {
            exchange.stages.append(PipelineStage(kind: .upstream, outcome: .skipped, detail: FailureMessage.mapRemoteLoop))
            respondLocally(exchange, status: .custom(code: 508, reasonPhrase: "Loop Detected"), failure: (.badRequest, FailureMessage.mapRemoteLoop), context: context)
            return
        }
        var tls: UpstreamTLSParameters?
        if newScheme == "https" {
            guard let context = network.snapshot.clientTLS(for: newHost, alpn: false) ?? route.tls?.context ?? mapRemoteTLS else {
                fail(exchange, status: .badGateway, reason: .upstreamTLSFailed, message: FailureMessage.noTLSContext, context: context)
                return
            }
            tls = UpstreamTLSParameters(context: context, serverName: newHost, customRoots: route.tls?.customRoots)
        }
        let mapped = ProxyTarget(
            host: newHost,
            port: newPort,
            authority: remote.preserveHostHeader ? target.authority : newAuthority,
            originForm: ProxyTarget.originForm(Substring(originForm)) ?? originForm
        )
        forward(exchange, to: mapped, route: UpstreamRoute(tls: tls, reusePersistent: false), context: context)
    }
}
