import Domain
import Foundation
import NIOCore
import NIOHTTP1
import Scripting

extension HTTPProxyHandler {
    func runRequestScript(
        _ script: ScriptRule,
        exchange: Exchange,
        snapshot: RuleEngine.Snapshot,
        target: ProxyTarget,
        scheme: String,
        route: UpstreamRoute,
        context: ChannelHandlerContext
    ) {
        exchange.script = script
        exchange.requestScriptDone = true
        exchange.bodyPipe.bufferAll(limit: maxBodyBytes) { buffered in
            guard let buffered else {
                self.recordScript(script, phase: "request", note: "body quá lớn để chạy script", outcome: .failed, duration: .zero, exchange: exchange)
                self.respondLocally(exchange, status: .payloadTooLarge, failure: (.badRequest, FailureMessage.bodyTooLarge), context: context)
                return
            }
            exchange.request.body = buffered.readableBytes > 0 ? buffered : nil
            exchange.bodyBuffered = true
            let message = Self.scriptMessage(for: exchange)
            let started = ContinuousClock.now
            let loop = context.eventLoop
            let bound = NIOLoopBound((handler: self, context: context, exchange: exchange, snapshot: snapshot, target: target, scheme: scheme, route: route), eventLoop: loop)
            self.scripts.onRequest(script, request: message) { result in
                loop.execute {
                    let state = bound.value
                    state.handler.finishRequestScript(
                        script,
                        result: result,
                        duration: ContinuousClock.now - started,
                        exchange: state.exchange,
                        snapshot: state.snapshot,
                        target: state.target,
                        scheme: state.scheme,
                        route: state.route,
                        context: state.context
                    )
                }
            }
        }
    }

    private func finishRequestScript(
        _ script: ScriptRule,
        result: ScriptRunResult,
        duration: Duration,
        exchange: Exchange,
        snapshot: RuleEngine.Snapshot,
        target: ProxyTarget,
        scheme: String,
        route: UpstreamRoute,
        context: ChannelHandlerContext
    ) {
        exchange.scriptLogs += result.logs
        if !result.hasOnResponse {
            exchange.script = nil
        }
        guard clientActive else {
            complete(exchange.flow(
                connectionID: connectionID,
                response: nil,
                reason: .clientCancelled,
                failure: cancellationMessage(FailureMessage.clientClosedBeforeResponse)
            ))
            return
        }
        var target = target
        var scheme = scheme
        var route = route
        if let error = result.error {
            exchange.scriptFailure = FailureMessage.scriptFailed(script.name, error)
            recordScript(script, phase: "request", note: "lỗi, request đi tiếp không sửa", outcome: .failed, duration: duration, exchange: exchange)
        } else if result.ran, let message = result.message {
            var head = exchange.request.head
            var body = exchange.request.body
            if result.changed.contains("method"), let method = message.method {
                head.method = HTTPMethod(rawValue: method)
            }
            if result.changed.contains("header") {
                head.headers = HTTPHeaders(message.headers.map { ($0.name, $0.value) })
            }
            if result.changed.contains("body") {
                body = message.body.isEmpty ? nil : ByteBuffer(bytes: message.body)
            }
            if result.changed.contains("header") || result.changed.contains("body") {
                Self.fixLength(&head.headers, bodyBytes: body?.readableBytes ?? 0)
            }
            if result.changed.contains("URL"), let text = message.url {
                guard let url = URL(string: text), let rerouted = self.route(for: url, current: route) else {
                    exchange.scriptFailure = FailureMessage.scriptFailed(script.name, "URL mới không hợp lệ: \(text)")
                    recordScript(script, phase: "request", note: "URL mới không hợp lệ", outcome: .failed, duration: duration, exchange: exchange)
                    respondLocally(exchange, status: .badRequest, failure: (.badRequest, exchange.scriptFailure!), context: context)
                    return
                }
                (target, scheme, route) = rerouted
                exchange.rawURL = url.absoluteString
                exchange.url = url
                head.headers.replaceOrAdd(name: "host", value: target.authority)
            }
            exchange.request = NIOHTTPServerRequestFull(head: head, body: body)
            let note = result.changed.isEmpty ? "chạy, không sửa" : "đã sửa " + result.changed.joined(separator: ", ")
            recordScript(script, phase: "request", note: note, duration: duration, exchange: exchange)
        }
        runInterceptors(exchange, snapshot: snapshot, target: target, scheme: scheme, route: route, context: context)
    }

    func runResponseScript(_ response: NIOHTTPClientResponseFull, exchange: Exchange, skipBreakpoint: Bool, context: ChannelHandlerContext) {
        exchange.responseScriptDone = true
        guard let script = exchange.script else {
            respond(with: response, to: exchange, skipBreakpoint: skipBreakpoint, context: context)
            return
        }
        let request = Self.scriptMessage(for: exchange)
        let message = ScriptMessage(
            status: Int(response.head.status.code),
            headers: Self.domainHeaders(response.head.headers),
            body: response.body.map { Data($0.readableBytesView) } ?? Data()
        )
        let started = ContinuousClock.now
        let loop = context.eventLoop
        let bound = NIOLoopBound((handler: self, context: context, exchange: exchange, response: response), eventLoop: loop)
        scripts.onResponse(script, request: request, response: message) { result in
            loop.execute {
                let state = bound.value
                state.handler.finishResponseScript(
                    script,
                    result: result,
                    duration: ContinuousClock.now - started,
                    response: state.response,
                    exchange: state.exchange,
                    skipBreakpoint: skipBreakpoint,
                    context: state.context
                )
            }
        }
    }

    private func finishResponseScript(
        _ script: ScriptRule,
        result: ScriptRunResult,
        duration: Duration,
        response: NIOHTTPClientResponseFull,
        exchange: Exchange,
        skipBreakpoint: Bool,
        context: ChannelHandlerContext
    ) {
        exchange.scriptLogs += result.logs
        var output = response
        if let error = result.error {
            exchange.scriptFailure = FailureMessage.scriptFailed(script.name, error)
            recordScript(script, phase: "response", note: "lỗi, response đi tiếp không sửa", outcome: .failed, duration: duration, exchange: exchange)
        } else if result.ran, let message = result.message {
            var head = response.head
            var body = response.body
            if result.changed.contains("status"), let status = message.status {
                head.status = HTTPResponseStatus(statusCode: status)
            }
            if result.changed.contains("header") {
                head.headers = HTTPHeaders(message.headers.map { ($0.name, $0.value) })
            }
            if result.changed.contains("body") {
                body = ByteBuffer(bytes: message.body)
            }
            if result.changed.contains("header") || result.changed.contains("body") {
                Self.fixLength(&head.headers, bodyBytes: body?.readableBytes ?? 0)
            }
            output = NIOHTTPClientResponseFull(head: head, body: body)
            let note = result.changed.isEmpty ? "chạy, không sửa" : "đã sửa " + result.changed.joined(separator: ", ")
            recordScript(script, phase: "response", note: note, duration: duration, exchange: exchange)
        }
        respond(with: output, to: exchange, skipBreakpoint: skipBreakpoint, context: context)
    }

    private func recordScript(
        _ script: ScriptRule,
        phase: String,
        note: String,
        outcome: StageOutcome = .passed,
        duration: Duration,
        exchange: Exchange
    ) {
        exchange.stages.append(PipelineStage(kind: .interceptors, outcome: outcome, detail: "Script \(phase): \(script.name), \(note)", duration: duration))
        exchange.appliedRules.append(AppliedRule(
            ruleID: script.id,
            ruleName: script.name,
            kind: .script,
            summary: "Script \(phase): \(script.name), \(note)"
        ))
    }

    private static func scriptMessage(for exchange: Exchange) -> ScriptMessage {
        ScriptMessage(
            method: exchange.request.head.method.rawValue,
            url: exchange.rawURL,
            headers: domainHeaders(exchange.request.head.headers),
            body: exchange.request.body.map { Data($0.readableBytesView) } ?? Data()
        )
    }

    private static func fixLength(_ headers: inout HTTPHeaders, bodyBytes: Int) {
        headers.remove(name: "transfer-encoding")
        if bodyBytes > 0 || headers.contains(name: "content-length") {
            headers.replaceOrAdd(name: "content-length", value: String(bodyBytes))
        }
    }
}
