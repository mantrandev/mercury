import Domain
import Foundation
import NIOCore
import NIOPosix
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ScriptTests {
    struct Setup {
        let group: MultiThreadedEventLoopGroup
        let upstream: Channel
        let base: String
        let proxy: NIOProxyServer
        let proxyPort: Int

        func send(_ path: String, method: String = "GET", body: String = "", headers: String = "") async throws -> String {
            let length = body.isEmpty ? "" : "Content-Length: \(body.utf8.count)\r\n"
            return try await sendRaw(
                "\(method) \(base)\(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\(headers)\(length)Connection: close\r\n\r\n\(body)",
                toPort: proxyPort,
                group: group
            )
        }

        func flow() async throws -> Flow {
            try #require(await nextFlow(of: proxy.events).completed)
        }

        func shutdown() async throws {
            try await proxy.stop()
            try await upstream.close().checkedGet()
            try await group.shutdownGracefully()
        }
    }

    private func setUp(_ scripts: (String) -> [ScriptRule], rules: (String) -> [Rule] = { _ in [] }) async throws -> Setup {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let base = "http://127.0.0.1:\(try #require(upstream.localAddress?.port))"
        let proxy = NIOProxyServer(rules: RuleSet(rules: rules(base), scripts: scripts(base)))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        return Setup(group: group, upstream: upstream, base: base, proxy: proxy, proxyPort: proxyPort)
    }

    @Test func requestAndResponseHeadersAreEdited() async throws {
        let source = """
        function onRequest(context, request) {
          request.headers["X-Added"] = "from-" + context.ruleName;
          delete request.headers["X-Remove"];
          return request;
        }
        function onResponse(context, request, response) {
          response.headers["X-Script"] = request.headers["X-Added"];
          response.status = 299;
        }
        """
        let setup = try await setUp { base in [ScriptRule(name: "hdr", matcher: RuleMatcher(pattern: "\(base)/h*"), source: source)] }
        let raw = try await setup.send("/h1", headers: "X-Remove: yes\r\n")
        #expect(raw.hasPrefix("HTTP/1.1 299 "))
        #expect(raw.contains("X-Script: from-hdr\r\n"))
        let flow = try await setup.flow()
        #expect(flow.request.headers.contains(HTTPHeader(name: "X-Added", value: "from-hdr")))
        #expect(!flow.request.headers.contains { $0.name == "X-Remove" })
        #expect(flow.appliedRules.map(\.kind) == [.script, .script])
        #expect(flow.failure == nil)
        try await setup.shutdown()
    }

    @Test func jsonBodiesAreEditedBothWays() async throws {
        let source = """
        function onRequest(context, request) {
          const data = JSON.parse(request.body);
          data.count += 1;
          request.body = data;
          console.log("count", data.count);
        }
        function onResponse(context, request, response) {
          const data = JSON.parse(response.body);
          data.patched = true;
          response.body = JSON.stringify(data);
        }
        """
        let setup = try await setUp(
            { base in [ScriptRule(name: "json", matcher: RuleMatcher(pattern: "\(base)/*"), source: source)] },
            rules: { base in [Rule(name: "local", matcher: RuleMatcher(pattern: "\(base)/local"), action: .mapLocal(MapLocalResponse(body: Data(#"{"ok":1}"#.utf8))))] }
        )
        let echoed = try await setup.send("/echo", method: "POST", body: #"{"count":1}"#)
        #expect(echoed.contains(#"body={"count":2}"#))
        let first = try await setup.flow()
        #expect(first.scriptLogs == ["count 2"])

        let local = try await setup.send("/local")
        #expect(local.hasSuffix(#"{"ok":1,"patched":true}"#))
        _ = try await setup.flow()
        try await setup.shutdown()
    }

    @Test func urlCanBeRewritten() async throws {
        let source = #"function onRequest(c, r) { r.url = r.url.replace("/old", "/new"); r.method = "put"; }"#
        let setup = try await setUp { base in [ScriptRule(name: "url", matcher: RuleMatcher(pattern: "\(base)/old"), source: source)] }
        let raw = try await setup.send("/old")
        #expect(raw.contains("method=PUT uri=/new "))
        let flow = try await setup.flow()
        #expect(flow.request.rawURL == "\(setup.base)/new")
        try await setup.shutdown()
    }

    @Test func syntaxErrorIsRecordedAndRequestContinues() async throws {
        let setup = try await setUp { base in
            [ScriptRule(name: "broken", matcher: RuleMatcher(pattern: "\(base)/*"), source: "function onRequest(c, r) { return r")]
        }
        let raw = try await setup.send("/s")
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        let flow = try await setup.flow()
        #expect(flow.failureCode == "script_error")
        #expect(flow.failure?.contains("SyntaxError") == true)
        try await setup.shutdown()
    }

    @Test func infiniteLoopTimesOutAndProxyStaysHealthy() async throws {
        let setup = try await setUp { base in
            [
                ScriptRule(name: "loop", matcher: RuleMatcher(pattern: "\(base)/loop"), source: #"function onRequest(c, r) { console.log("start", {a: 1}); while (true) {} }"#),
                ScriptRule(name: "ok", matcher: RuleMatcher(pattern: "\(base)/ok"), source: #"function onRequest(c, r) { r.headers["X-Ok"] = "1" }"#),
            ]
        }
        let clock = ContinuousClock()
        let started = clock.now
        async let looping = setup.send("/loop")
        try await Task.sleep(for: .milliseconds(200))
        let during = try await setup.send("/ok")
        let servedDuring = clock.now - started
        let raw = try await looping
        let elapsed = clock.now - started
        #expect(during.hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(servedDuring < elapsed, "ok \(servedDuring) loop \(elapsed)")
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(elapsed >= .milliseconds(900) && elapsed < .seconds(5), "\(elapsed)")
        var flows = [try await setup.flow(), try await setup.flow()]
        flows.sort { ($0.failureCode ?? "") > ($1.failureCode ?? "") }
        let flow = flows[0]
        #expect(flows[1].failure == nil)
        #expect(flow.failureCode == "script_error")
        #expect(flow.failure?.contains("quá 1s") == true)
        #expect(flow.scriptLogs == [#"start {"a":1}"#])

        let again = try await setup.send("/loop")
        #expect(again.hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(try await setup.flow().failureCode == "script_error")
        let ok = try await setup.send("/ok")
        #expect(ok.hasPrefix("HTTP/1.1 201 Created\r\n"))
        let okFlow = try await setup.flow()
        #expect(okFlow.failure == nil)
        #expect(okFlow.request.headers.contains(HTTPHeader(name: "X-Ok", value: "1")))
        try await setup.shutdown()
    }

    @Test func disabledScriptDoesNothing() async throws {
        let setup = try await setUp { base in
            [ScriptRule(name: "off", isEnabled: false, matcher: RuleMatcher(pattern: "\(base)/*"), source: "function onRequest(c, r) { r.url = 'http://nowhere.invalid/' }")]
        }
        let raw = try await setup.send("/d")
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        let flow = try await setup.flow()
        #expect(flow.appliedRules.isEmpty)
        #expect(flow.scriptLogs.isEmpty)
        try await setup.shutdown()
    }

    @Test func scriptsCanBeUpdatedAtRuntime() async throws {
        let setup = try await setUp { _ in [] }
        await setup.proxy.updateRules(RuleSet(scripts: [
            ScriptRule(name: "late", matcher: RuleMatcher(pattern: "\(setup.base)/*"), source: "function onResponse(c, q, r) { r.body = 'replaced' }"),
        ]))
        let raw = try await setup.send("/late")
        #expect(raw.hasSuffix("\r\n\r\nreplaced"))
        _ = try await setup.flow()
        try await setup.shutdown()
    }
}
