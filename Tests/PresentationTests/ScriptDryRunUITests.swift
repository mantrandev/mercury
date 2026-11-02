import Domain
import Foundation
import ProxyEngine
import Testing
@testable import Presentation

@MainActor
struct ScriptDryRunUITests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func sampleFlow() -> Flow {
        Flow(
            request: HTTPRequestHead(method: "POST", url: URL(string: "https://api.acme.dev/v1/orders")!, headers: [HTTPHeader(name: "Content-Type", value: "application/json")]),
            response: HTTPResponseHead(statusCode: 200, headers: [HTTPHeader(name: "Content-Type", value: "application/json")]),
            startedAt: Date(), duration: .milliseconds(5), requestBodyBytes: 2, responseBodyBytes: 16,
            requestBody: Data("{}".utf8), responseBody: Data(#"{"paid":false}"#.utf8), reason: .decrypted
        )
    }

    private func rule(_ source: String) -> ScriptRule {
        ScriptRule(name: "t", matcher: RuleMatcher(pattern: "*"), source: source)
    }

    @Test func reportShowsOnlyChangedRowsLogsAndError() {
        let flow = sampleFlow()
        var request = flow.request
        request.headers.append(HTTPHeader(name: "X-Debug", value: "1"))
        let result = ScriptDryRunResult(request: request, requestBody: Data(#"{"a":1}"#.utf8), response: flow.response, responseBody: nil, requestChanges: ["headers", "body"], logs: ["hi"], error: "TypeError: x")
        let report = ScriptDryRunReport(original: flow, result: result)
        #expect(report.sections.map(\.title) == ["Request header", "Request body"])
        #expect(report.sections[0].rows.map(\.kind) == [.added])
        #expect(report.sections[0].rows.first?.label == "X-Debug")
        #expect(report.sections[1].rows.allSatisfy { $0.kind != .same })
        #expect(report.changes == ["Request: headers, body"])
        #expect(report.logs == ["hi"])
        #expect(report.error == "TypeError: x")
        let unchanged = ScriptDryRunReport(original: flow, result: ScriptDryRunResult(request: flow.request, requestBody: flow.requestBody, response: flow.response, responseBody: flow.responseBody))
        #expect(!unchanged.hasChanges)
    }

    @Test func runnerUsesSelectedFlowThroughFakeServer() async throws {
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        let servers = FactoryLog()
        let connect = makeFlow(method: "CONNECT", url: "https://maps.apple.com:443", status: nil, reason: .tunneledNotInSSLList)
        let flow = sampleFlow()
        let runner = model.scriptDryRunner
        #expect(runner.target() == nil)
        let offline = await runner.run(rule("x"), flow)
        #expect(offline.error == "Proxy chưa chạy")
        model.start(patterns: [], host: "127.0.0.1", port: 0) { patterns in
            let server = FakeProxyServer()
            servers.calls.append((patterns, server))
            return server
        }
        try await waitUntil { model.proxyState == .running(host: "127.0.0.1", port: 50_000) }
        model.ingest([.completed(connect), .completed(flow)])
        model.selection = connect.id
        #expect(runner.target() == nil)
        model.selection = flow.id
        let target = try #require(runner.target())
        #expect(target.label.hasSuffix("POST https://api.acme.dev/v1/orders"))
        let result = await runner.run(rule("function onRequest(c, r) { throw new Error('boom') }"), target.flow)
        let server = try #require(servers.calls.first?.server)
        #expect(await server.scriptRuns.count == 1)
        #expect(await server.scriptRuns.first?.1.id == flow.id)
        let report = ScriptDryRunReport(original: target.flow, result: result)
        #expect(report.error == "Error: boom, dòng 1")
        #expect(report.sections.map(\.title) == ["Request header", "Request body", "Response status"])
        #expect(report.sections.last?.rows.first?.right == "299 " + HTTPStatusText.phrase(for: 299))
        await model.stop()
    }

    @Test func realEngineDryRunEditsHeaderBodyAndLogs() async throws {
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.start(patterns: [], host: "127.0.0.1", port: 0) { _ in NIOProxyServer() }
        try await waitUntil { if case .running = model.proxyState { true } else { false } }
        let source = """
        function onRequest(context, request) {
          request.headers["X-Debug"] = "1";
          const body = JSON.parse(request.body || "{}");
          body.coupon = "FALL26";
          request.body = JSON.stringify(body);
          console.log("onRequest", request.method);
          return request;
        }
        function onResponse(context, request, response) {
          const body = JSON.parse(response.body);
          body.paid = true;
          response.body = JSON.stringify(body);
          return response;
        }
        """
        let flow = sampleFlow()
        let result = await model.runScript(rule(source), on: flow)
        #expect(result.error == nil, "\(result.error ?? "")")
        let report = ScriptDryRunReport(original: flow, result: result)
        let titles = report.sections.map(\.title)
        #expect(titles.contains("Request header"))
        #expect(titles.contains("Request body"))
        #expect(titles.contains("Response body"))
        #expect(report.sections.first { $0.title == "Request header" }?.rows.contains { $0.label == "X-Debug" && $0.kind == .added } == true)
        #expect(report.sections.first { $0.title == "Response body" }?.rows.contains { $0.right?.contains("true") == true } == true)
        #expect(report.logs.contains { $0.contains("onRequest") && $0.contains("POST") })

        let broken = await model.runScript(rule("function onRequest(c, r) { return r.nope.x }"), on: flow)
        #expect(broken.error != nil)
        #expect(ScriptDryRunReport(original: flow, result: broken).error != nil)
        await model.stop()
    }
}
