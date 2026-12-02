import Domain
import Foundation
import NIOCore
import NIOHTTP1
import os

extension HTTPProxyHandler {
    private func makeHit(
        _ rule: BreakpointRule,
        phase: BreakpointPhase,
        exchange: Exchange,
        response: NIOHTTPClientResponseFull?
    ) -> BreakpointHit {
        BreakpointHit(
            flowID: exchange.id,
            ruleID: rule.id,
            ruleName: rule.name,
            phase: phase,
            request: Domain.HTTPRequestHead(
                method: exchange.request.head.method.rawValue,
                url: exchange.url,
                headers: Self.domainHeaders(exchange.request.head.headers),
                rawURL: exchange.rawURL
            ),
            requestBody: exchange.request.body.map { Data($0.readableBytesView) } ?? Data(),
            response: response.map {
                Domain.HTTPResponseHead(statusCode: Int($0.head.status.code), headers: Self.domainHeaders($0.head.headers))
            },
            responseBody: response.map { $0.body.map { Data($0.readableBytesView) } ?? Data() }
        )
    }

    private func pause(
        _ rule: BreakpointRule,
        phase: BreakpointPhase,
        exchange: Exchange,
        response: NIOHTTPClientResponseFull?,
        context: ChannelHandlerContext,
        then: @escaping (BreakpointCenter.Outcome, Duration) -> Void
    ) {
        let hit = makeHit(rule, phase: phase, exchange: exchange, response: response)
        let started = ContinuousClock.now
        pendingBreakpoint = hit.id
        breakpoints.pause(hit, on: context.eventLoop, timeout: timeouts.breakpoint).assumeIsolated().whenComplete { result in
            self.pendingBreakpoint = nil
            let outcome = (try? result.get()) ?? .cancelled
            then(self.clientActive ? outcome : .cancelled, ContinuousClock.now - started)
        }
    }

    private func record(
        _ rule: BreakpointRule,
        phase: BreakpointPhase,
        note: String,
        outcome: StageOutcome = .passed,
        duration: Duration,
        exchange: Exchange
    ) {
        let label = phase == .request ? "Breakpoint request" : "Breakpoint response"
        exchange.stages.append(PipelineStage(kind: .interceptors, outcome: outcome, detail: "\(label): \(rule.name), \(note)", duration: duration))
        exchange.appliedRules.append(AppliedRule(
            ruleID: rule.id,
            ruleName: rule.name,
            kind: .breakpoint,
            summary: "Breakpoint: \(rule.name), \(note)",
            breakpointPhase: phase
        ))
    }

    private func cancelAtBreakpoint(_ rule: BreakpointRule, phase: BreakpointPhase, duration: Duration, exchange: Exchange) {
        let message = cancellationMessage(FailureMessage.clientClosedAtBreakpoint)
        record(rule, phase: phase, note: "client đã đóng kết nối", outcome: .failed, duration: duration, exchange: exchange)
        complete(exchange.flow(connectionID: connectionID, response: nil, reason: .clientCancelled, failure: message))
    }

    func pauseRequest(
        at rule: BreakpointRule,
        exchange: Exchange,
        snapshot: RuleEngine.Snapshot,
        target: ProxyTarget,
        scheme: String,
        route: UpstreamRoute,
        context: ChannelHandlerContext
    ) {
        exchange.bodyPipe.bufferAll(limit: maxBodyBytes) { buffered in
            guard let buffered else {
                self.record(rule, phase: .request, note: "body quá lớn để dừng", outcome: .failed, duration: .zero, exchange: exchange)
                self.respondLocally(exchange, status: .payloadTooLarge, failure: (.badRequest, FailureMessage.bodyTooLarge), context: context)
                return
            }
            exchange.request.body = buffered.readableBytes > 0 ? buffered : nil
            exchange.bodyBuffered = true
            self.pauseBufferedRequest(at: rule, exchange: exchange, snapshot: snapshot, target: target, scheme: scheme, route: route, context: context)
        }
    }

    private func pauseBufferedRequest(
        at rule: BreakpointRule,
        exchange: Exchange,
        snapshot: RuleEngine.Snapshot,
        target: ProxyTarget,
        scheme: String,
        route: UpstreamRoute,
        context: ChannelHandlerContext
    ) {
        pause(rule, phase: .request, exchange: exchange, response: nil, context: context) { outcome, duration in
            var target = target
            var scheme = scheme
            var route = route
            switch outcome {
            case .cancelled:
                self.cancelAtBreakpoint(rule, phase: .request, duration: duration, exchange: exchange)
                return
            case .timedOut:
                self.record(rule, phase: .request, note: "hết giờ chờ, tiếp tục không sửa", duration: duration, exchange: exchange)
            case .decided(.continueUnchanged):
                self.record(rule, phase: .request, note: "tiếp tục không sửa", duration: duration, exchange: exchange)
            case .decided(.abort):
                self.record(rule, phase: .request, note: "đã huỷ", duration: duration, exchange: exchange)
                exchange.stages.append(PipelineStage(kind: .upstream, outcome: .skipped, detail: "huỷ tại breakpoint, không gọi server"))
                self.respondAborted(exchange, context: context)
                return
            case .decided(.resume(let edit)):
                var changed: [String] = []
                var head = exchange.request.head
                var body = exchange.request.body
                if let method = edit.method, method != head.method.rawValue {
                    head.method = HTTPMethod(rawValue: method)
                    changed.append("method")
                }
                if let headers = edit.headers {
                    head.headers = HTTPHeaders(headers.map { ($0.name, $0.value) })
                    changed.append("header")
                }
                if let newBody = edit.body {
                    body = ByteBuffer(bytes: newBody)
                    head.headers.remove(name: "transfer-encoding")
                    head.headers.replaceOrAdd(name: "content-length", value: String(newBody.count))
                    changed.append("body")
                }
                if let url = edit.url, url.absoluteString != exchange.rawURL {
                    guard let rerouted = self.route(for: url, current: route) else {
                        self.record(rule, phase: .request, note: "URL mới không hợp lệ", outcome: .failed, duration: duration, exchange: exchange)
                        self.respondLocally(exchange, status: .badRequest, failure: (.badRequest, FailureMessage.invalidConnectTarget(url.absoluteString)), context: context)
                        return
                    }
                    (target, scheme, route) = rerouted
                    exchange.rawURL = url.absoluteString
                    exchange.url = url
                    changed.append("URL")
                }
                exchange.request = NIOHTTPServerRequestFull(head: head, body: body)
                self.record(rule, phase: .request, note: changed.isEmpty ? "tiếp tục không sửa" : "đã sửa " + changed.joined(separator: ", "), duration: duration, exchange: exchange)
            }
            self.runInterceptors(exchange, snapshot: snapshot, target: target, scheme: scheme, route: route, skipBreakpoint: true, context: context)
        }
    }

    func pauseResponse(_ response: NIOHTTPClientResponseFull, at rule: BreakpointRule, exchange: Exchange, context: ChannelHandlerContext) {
        pause(rule, phase: .response, exchange: exchange, response: response, context: context) { outcome, duration in
            switch outcome {
            case .cancelled:
                self.cancelAtBreakpoint(rule, phase: .response, duration: duration, exchange: exchange)
            case .timedOut:
                self.record(rule, phase: .response, note: "hết giờ chờ, tiếp tục không sửa", duration: duration, exchange: exchange)
                self.respond(with: response, to: exchange, skipBreakpoint: true, context: context)
            case .decided(.continueUnchanged):
                self.record(rule, phase: .response, note: "tiếp tục không sửa", duration: duration, exchange: exchange)
                self.respond(with: response, to: exchange, skipBreakpoint: true, context: context)
            case .decided(.abort):
                self.record(rule, phase: .response, note: "đã huỷ", duration: duration, exchange: exchange)
                self.respondAborted(exchange, context: context)
            case .decided(.resume(let edit)):
                var changed: [String] = []
                var head = response.head
                var body = response.body
                if let status = edit.statusCode, status != Int(head.status.code) {
                    head.status = HTTPResponseStatus(statusCode: status)
                    changed.append("status")
                }
                if let headers = edit.headers {
                    head.headers = HTTPHeaders(headers.map { ($0.name, $0.value) })
                    changed.append("header")
                }
                if let newBody = edit.body {
                    body = ByteBuffer(bytes: newBody)
                    head.headers.remove(name: "transfer-encoding")
                    head.headers.replaceOrAdd(name: "content-length", value: String(newBody.count))
                    changed.append("body")
                }
                self.record(rule, phase: .response, note: changed.isEmpty ? "tiếp tục không sửa" : "đã sửa " + changed.joined(separator: ", "), duration: duration, exchange: exchange)
                self.respond(with: NIOHTTPClientResponseFull(head: head, body: body), to: exchange, skipBreakpoint: true, context: context)
            }
        }
    }

    private func respondAborted(_ exchange: Exchange, context: ChannelHandlerContext) {
        let message = FailureMessage.abortedByBreakpoint
        let body = ByteBuffer(string: "Mercury: \(message)\n")
        let head = NIOHTTP1.HTTPResponseHead(
            version: .http1_1,
            status: .badGateway,
            headers: HTTPHeaders([("content-type", "text/plain; charset=utf-8"), ("content-length", String(body.readableBytes))])
        )
        respond(with: NIOHTTPClientResponseFull(head: head, body: body), to: exchange, failure: (.badRequest, message), skipBreakpoint: true, context: context)
    }

    func route(for url: URL, current: UpstreamRoute) -> (ProxyTarget, String, UpstreamRoute)? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else {
            return nil
        }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = url.port ?? defaultPort
        let path = url.path(percentEncoded: true)
        let originForm = (path.isEmpty ? "/" : path) + (url.query(percentEncoded: true).map { "?\($0)" } ?? "")
        let hostForURL = host.contains(":") ? "[\(host)]" : host
        let authority = port == defaultPort ? hostForURL : "\(hostForURL):\(port)"
        var tls: UpstreamTLSParameters?
        if scheme == "https" {
            guard let context = network.snapshot.clientTLS(for: host, alpn: false) ?? current.tls?.context ?? mapRemoteTLS else { return nil }
            tls = UpstreamTLSParameters(context: context, serverName: host, customRoots: current.tls?.customRoots)
        }
        let target = ProxyTarget(host: host, port: port, authority: authority, originForm: ProxyTarget.originForm(Substring(originForm)) ?? originForm)
        return (target, scheme, UpstreamRoute(tls: tls, reusePersistent: false))
    }
}
