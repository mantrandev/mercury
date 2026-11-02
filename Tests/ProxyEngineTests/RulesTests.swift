import Certificates
import Domain
import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RulesTests {
    struct Plain {
        let group: MultiThreadedEventLoopGroup
        let upstream: Channel
        let upstreamPort: Int
        let deadPort: Int
        let proxy: NIOProxyServer
        let proxyPort: Int

        static func make(rules: RuleSet) async throws -> Plain {
            let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
            let upstream = try await startUpstream(group: group)
            let dead = try await startUpstream(group: group)
            let deadPort = try #require(dead.localAddress?.port)
            try await dead.close().checkedGet()
            let proxy = NIOProxyServer(rules: rules)
            let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
            return Plain(
                group: group,
                upstream: upstream,
                upstreamPort: try #require(upstream.localAddress?.port),
                deadPort: deadPort,
                proxy: proxy,
                proxyPort: proxyPort
            )
        }

        func send(_ method: String, _ url: String, body: String = "") async throws -> String {
            let host = URL(string: url)?.host ?? "127.0.0.1"
            var request = "\(method) \(url) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n"
            if !body.isEmpty {
                request += "Content-Length: \(body.utf8.count)\r\n"
            }
            return try await sendRaw(request + "\r\n" + body, toPort: proxyPort, group: group)
        }

        func shutdown() async throws {
            try await proxy.stop()
            try await upstream.close().checkedGet()
            try await group.shutdownGracefully()
        }
    }

    private func rule(_ name: String, _ matcher: RuleMatcher, _ action: RuleAction, enabled: Bool = true) -> Rule {
        Rule(name: name, isEnabled: enabled, matcher: matcher, action: action)
    }

    @Test func mapLocalBodyAnswersWithoutCallingUpstream() async throws {
        let mock = MapLocalResponse(statusCode: 201, headers: [HTTPHeader(name: "content-type", value: "application/json")], body: Data(#"{"ok":true}"#.utf8))
        let plain = try await Plain.make(rules: RuleSet())
        await plain.proxy.updateRules(RuleSet(rules: [rule("mock", RuleMatcher(pattern: "http://127.0.0.1:\(plain.deadPort)/api/*"), .mapLocal(mock))]))

        let raw = try await plain.send("GET", "http://127.0.0.1:\(plain.deadPort)/api/users")
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(raw.lowercased().contains("content-length: 11\r\n"))
        #expect(raw.hasSuffix(#"{"ok":true}"#))

        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.reason == .plainHTTP)
        #expect(flow.failure == nil)
        #expect(flow.appliedRules.map(\.ruleName) == ["mock"])
        #expect(flow.appliedRules.first?.kind == .mapLocal)
        #expect(flow.stages.first { $0.kind == .interceptors }?.detail == "Map Local: mock")
        let upstreamStage = try #require(flow.stages.first { $0.kind == .upstream })
        #expect(upstreamStage.outcome == .skipped)
        #expect(upstreamStage.detail == "Map Local trả thay server")
        #expect(flow.responseBody == Data(#"{"ok":true}"#.utf8))
        try await plain.shutdown()
    }

    @Test func mapLocalDirectoryServesFilesAndRejectsEscapes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pw-maplocal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "css"), withIntermediateDirectories: true)
        try Data("body{}".utf8).write(to: root.appending(path: "css/app.css"))
        try Data("<h1>home</h1>".utf8).write(to: root.appending(path: "index.html"))
        let plain = try await Plain.make(rules: RuleSet())
        let base = "http://127.0.0.1:\(plain.deadPort)"
        await plain.proxy.updateRules(RuleSet(rules: [
            rule("static", RuleMatcher(pattern: "\(base)/static/*"), .mapLocal(MapLocalResponse(directoryPath: root.path))),
        ]))

        let css = try await plain.send("GET", "\(base)/static/css/app.css")
        #expect(css.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(css.lowercased().contains("content-type: text/css"))
        #expect(css.hasSuffix("body{}"))
        _ = try #require(await nextFlow(of: plain.proxy.events).completed)

        let index = try await plain.send("GET", "\(base)/static/")
        #expect(index.hasSuffix("<h1>home</h1>"))
        _ = try #require(await nextFlow(of: plain.proxy.events).completed)

        let missing = try await plain.send("GET", "\(base)/static/nope.js")
        #expect(missing.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        let missingFlow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(missingFlow.failureCode == "map_local_file_missing")

        let escape = try await plain.send("GET", "\(base)/static/%2e%2e/%2e%2e/etc/passwd")
        #expect(escape.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(!escape.contains("root:"))
        let escapeFlow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(escapeFlow.failureCode == "map_local_outside_directory")

        try await plain.shutdown()
    }

    @Test func regexRuleWithMethodFilterBlocksOnlyMatchingMethod() async throws {
        let plain = try await Plain.make(rules: RuleSet())
        await plain.proxy.updateRules(RuleSet(rules: [
            rule("no-post", RuleMatcher(mode: .regex, pattern: #"/users/\d+$"#, methods: ["POST"]), .block(.returnStatus(451))),
        ]))
        let base = "http://127.0.0.1:\(plain.upstreamPort)"

        let blocked = try await plain.send("POST", "\(base)/users/5", body: "x")
        #expect(blocked.hasPrefix("HTTP/1.1 451 "))
        #expect(blocked.contains("proxy_woman: bị chặn bởi rule no-post (blocked_by_rule)"))
        let blockedFlow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(blockedFlow.failureCode == "blocked_by_rule")
        #expect(blockedFlow.reason == .badRequest)
        #expect(blockedFlow.appliedRules.first?.kind == .block)

        let allowed = try await plain.send("GET", "\(base)/users/5")
        #expect(allowed.hasPrefix("HTTP/1.1 201 Created\r\n"))
        let allowedFlow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(allowedFlow.appliedRules.isEmpty)
        #expect(allowedFlow.stages.first { $0.kind == .interceptors }?.detail == "0 rule")

        try await plain.shutdown()
    }

    @Test func disabledRuleIsIgnoredAndFirstEnabledRuleWins() async throws {
        let plain = try await Plain.make(rules: RuleSet())
        let base = "http://127.0.0.1:\(plain.upstreamPort)"
        await plain.proxy.updateRules(RuleSet(rules: [
            rule("off", RuleMatcher(pattern: "\(base)/*"), .block(.returnStatus(403)), enabled: false),
            rule("first", RuleMatcher(pattern: "\(base)/x*"), .mapLocal(MapLocalResponse(body: Data("first".utf8)))),
            rule("second", RuleMatcher(pattern: "\(base)/*"), .mapLocal(MapLocalResponse(body: Data("second".utf8)))),
        ]))

        #expect(try await plain.send("GET", "\(base)/xyz").hasSuffix("first"))
        #expect(try await plain.send("GET", "\(base)/abc").hasSuffix("second"))
        let flows = [try #require(await nextFlow(of: plain.proxy.events).completed), try #require(await nextFlow(of: plain.proxy.events).completed)]
        #expect(flows.map { $0.appliedRules.first?.ruleName } == ["first", "second"])

        try await plain.shutdown()
    }

    @Test func updatingRulesAppliesToNextRequest() async throws {
        let plain = try await Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.upstreamPort)/live"
        #expect(try await plain.send("GET", url).hasPrefix("HTTP/1.1 201 Created\r\n"))
        await plain.proxy.updateRules(RuleSet(rules: [rule("now", RuleMatcher(pattern: url), .block(.default))]))
        #expect(try await plain.send("GET", url).hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
        await plain.proxy.updateRules(RuleSet())
        #expect(try await plain.send("GET", url).hasPrefix("HTTP/1.1 201 Created\r\n"))
        try await plain.shutdown()
    }

    @Test func blockCanDropTheConnection() async throws {
        let plain = try await Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.upstreamPort)/drop"
        await plain.proxy.updateRules(RuleSet(rules: [rule("drop", RuleMatcher(pattern: url), .block(.dropConnection))]))
        #expect(try await plain.send("GET", url).isEmpty)
        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.response == nil)
        #expect(flow.failureCode == "blocked_by_rule")
        try await plain.shutdown()
    }

    @Test(arguments: [false, true])
    func mapRemoteRewritesTargetAndHostHeader(preserveHost: Bool) async throws {
        let plain = try await Plain.make(rules: RuleSet())
        let original = "http://127.0.0.1:\(plain.deadPort)"
        await plain.proxy.updateRules(RuleSet(rules: [
            rule("staging", RuleMatcher(pattern: "\(original)/*"), .mapRemote(MapRemoteTarget(port: plain.upstreamPort, path: "/v2/items", preserveHostHeader: preserveHost))),
        ]))

        let raw = try await plain.send("GET", "\(original)/v1/items?page=2")
        let expectedHost = preserveHost ? "127.0.0.1:\(plain.deadPort)" : "127.0.0.1:\(plain.upstreamPort)"
        #expect(raw.hasSuffix("method=GET uri=/v2/items?page=2 host=\(expectedHost) body="))
        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.request.rawURL == "\(original)/v1/items?page=2")
        #expect(flow.appliedRules.first?.summary == "Chuyển tới http://127.0.0.1:\(plain.upstreamPort)/v2/items?page=2")
        #expect(flow.stages.first { $0.kind == .upstream }?.outcome == .passed)
        try await plain.shutdown()
    }

    @Test func allowListRecordsOnlyMatchingFlowsButLetsOthersThrough() async throws {
        let plain = try await Plain.make(rules: RuleSet())
        let base = "http://127.0.0.1:\(plain.upstreamPort)"
        await plain.proxy.updateRules(RuleSet(allowList: [RuleMatcher(pattern: "\(base)/keep")], allowListEnabled: true))

        #expect(try await plain.send("GET", "\(base)/skip").hasPrefix("HTTP/1.1 201 Created\r\n"))
        #expect(try await plain.send("GET", "\(base)/keep").hasPrefix("HTTP/1.1 201 Created\r\n"))
        let pair = await nextFlow(of: plain.proxy.events)
        #expect(pair.completed?.request.rawURL == "\(base)/keep")
        #expect(pair.started?.request.rawURL == "\(base)/keep")
        try await plain.shutdown()
    }

    @Test func mitmMapLocalBlockAndMapRemoteToPlainHTTP() async throws {
        let fixture = try await InterceptionTests.Fixture.make(patterns: ["localhost"])
        let plainUpstream = try await startUpstream(group: fixture.group)
        let plainPort = try #require(plainUpstream.localAddress?.port)
        await fixture.proxy.updateRules(RuleSet(rules: [
            rule("mock", RuleMatcher(pattern: "https://localhost/mock"), .mapLocal(MapLocalResponse(statusCode: 202, body: Data("from-disk".utf8)))),
            rule("deny", RuleMatcher(pattern: "https://localhost/deny"), .block(.returnStatus(451))),
            rule("to-http", RuleMatcher(pattern: "https://localhost/remote*"), .mapRemote(MapRemoteTarget(scheme: "http", host: "127.0.0.1", port: plainPort))),
        ]))

        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(fixture.upstreamPort)", group: fixture.group)
        let responses = try await sendHTTPSRequests(
            over: tunnel.channel,
            serverName: "localhost",
            paths: ["/mock", "/deny", "/remote/a?b=1", "/real"],
            tls: try clientContext(trusting: [try fixture.proxyCA])
        )
        #expect(responses.map(\.head.status.code) == [202, 451, 201, 201])
        #expect(responses[0].body.map { String(buffer: $0) } == "from-disk")
        #expect(responses[2].body.map { String(buffer: $0) } == "method=GET uri=/remote/a?b=1 host=127.0.0.1:\(plainPort) body=")

        var flows: [Flow] = []
        for _ in 0..<4 {
            flows.append(try #require(await nextFlow(of: fixture.proxy.events).completed))
        }
        let byPath = Dictionary(uniqueKeysWithValues: flows.map { ($0.request.url.path, $0) })
        #expect(byPath["/mock"]?.reason == .decrypted)
        #expect(byPath["/mock"]?.appliedRules.first?.kind == .mapLocal)
        #expect(byPath["/deny"]?.failureCode == "blocked_by_rule")
        #expect(byPath["/remote/a"]?.appliedRules.first?.kind == .mapRemote)
        #expect(byPath["/real"]?.appliedRules.isEmpty == true)
        #expect(byPath["/real"]?.failure == nil)

        try? await tunnel.channel.close().checkedGet()
        try await plainUpstream.close().checkedGet()
        try await fixture.shutdown()
    }

    @Test(arguments: [BlockBehavior.returnStatus(403), .dropConnection])
    func connectToBlockedHostIsRefused(behavior: BlockBehavior) async throws {
        let plain = try await Plain.make(rules: RuleSet(rules: [
            Rule(name: "ads", matcher: RuleMatcher(pattern: "https://ads.test"), action: .block(behavior)),
        ]))
        let raw = try await sendRaw("CONNECT ads.test:443 HTTP/1.1\r\nHost: ads.test:443\r\n\r\n", toPort: plain.proxyPort, group: plain.group)
        if case .returnStatus = behavior {
            #expect(raw.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
        } else {
            #expect(raw.isEmpty)
        }
        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.request.method == "CONNECT")
        #expect(flow.failureCode == "blocked_by_rule")
        try await plain.shutdown()
    }

    @Test func rulesCannotApplyToTunnelAndSayWhy() async throws {
        let fixture = try await InterceptionTests.Fixture.make(patterns: [])
        await fixture.proxy.updateRules(RuleSet(rules: [
            Rule(name: "mock", matcher: RuleMatcher(pattern: "https://localhost:\(fixture.upstreamPort)/*"), action: .mapLocal(MapLocalResponse(body: Data("x".utf8)))),
        ]))
        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(fixture.upstreamPort)", group: fixture.group)
        let response = try await sendHTTPSRequest(
            over: tunnel.channel,
            serverName: "localhost",
            path: "/real",
            tls: try clientContext(trusting: [try fixture.pki.caNIOCertificate])
        )
        #expect(response.head.status.code == 201)
        try await tunnel.channel.close().checkedGet()
        let flow = try #require(await nextFlow(of: fixture.proxy.events).completed)
        #expect(flow.reason == .tunneledNotInSSLList)
        let note = try #require(flow.stages.first { $0.kind == .interceptors })
        #expect(note.outcome == .skipped)
        #expect(note.detail == "rule mock không áp được cho tunnel (chưa giải mã)")
        try await fixture.shutdown()
    }
}
