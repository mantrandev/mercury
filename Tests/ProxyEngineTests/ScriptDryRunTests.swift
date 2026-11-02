import Domain
import Foundation
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ScriptDryRunTests {
    private func sampleFlow() -> Flow {
        Flow(
            request: HTTPRequestHead(
                method: "POST",
                url: URL(string: "https://api.test/items")!,
                headers: [HTTPHeader(name: "Content-Type", value: "application/json")],
                rawURL: "https://api.test/items"
            ),
            response: HTTPResponseHead(statusCode: 200, headers: [HTTPHeader(name: "Content-Type", value: "application/json")]),
            startedAt: Date(),
            duration: .milliseconds(5),
            requestBodyBytes: 11,
            responseBodyBytes: 8,
            requestBody: Data(#"{"count":1}"#.utf8),
            responseBody: Data(#"{"ok":1}"#.utf8),
            reason: .decrypted
        )
    }

    private func rule(_ source: String) -> ScriptRule {
        ScriptRule(name: "dry", matcher: RuleMatcher(pattern: "https://api.test/*"), source: source)
    }

    @Test func dryRunEditsRequestAndResponse() async {
        let proxy = NIOProxyServer()
        let source = """
        function onRequest(c, r) {
          const body = JSON.parse(r.body); body.count = 5; r.body = body;
          r.headers["X-Dry"] = "1"; r.url = r.url + "?v=2";
          console.log("request", c.ruleName);
        }
        function onResponse(c, q, r) {
          r.status = 201; r.body = JSON.stringify({ seen: JSON.parse(q.body).count });
          console.log("response");
        }
        """
        let result = await proxy.runScript(rule(source), on: sampleFlow())
        #expect(result.error == nil)
        #expect(result.request.rawURL == "https://api.test/items?v=2")
        #expect(result.request.headers.contains(HTTPHeader(name: "X-Dry", value: "1")))
        #expect(String(decoding: result.requestBody, as: UTF8.self) == #"{"count":5}"#)
        #expect(result.response?.statusCode == 201)
        #expect(result.responseBody.map { String(decoding: $0, as: UTF8.self) } == #"{"seen":5}"#)
        #expect(result.requestChanges.contains("body") && result.responseChanges.contains("status"))
        #expect(result.logs == ["request dry", "response"])
    }

    @Test func dryRunReportsSyntaxErrorsAndTimeouts() async {
        let proxy = NIOProxyServer()
        let broken = await proxy.runScript(rule("function onRequest(c, r) {"), on: sampleFlow())
        #expect(broken.error?.contains("SyntaxError") == true)
        #expect(broken.request == sampleFlow().request)
        let clock = ContinuousClock()
        let started = clock.now
        let looping = await proxy.runScript(rule("function onResponse(c, q, r) { while (true) {} }"), on: sampleFlow())
        #expect(clock.now - started < .seconds(5))
        #expect(looping.error?.contains("quá 1s") == true)
        #expect(looping.response?.statusCode == 200)
    }

    @Test func dryRunWithoutResponseOnlyRunsOnRequest() async {
        let proxy = NIOProxyServer()
        var flow = sampleFlow()
        flow.response = nil
        let result = await proxy.runScript(rule("function onRequest(c, r) { r.method = 'PUT' } function onResponse() { throw new Error('x') }"), on: flow)
        #expect(result.error == nil)
        #expect(result.request.method == "PUT")
        #expect(result.response == nil && result.responseBody == nil)
    }
}
