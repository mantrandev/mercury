import Domain
import Foundation
import NIOCore
import NIOPosix
import ProxyEngine
import Testing

func nextHit(of stream: AsyncStream<BreakpointHit>, within timeout: Duration = .seconds(5)) async -> BreakpointHit? {
    await withTaskGroup(of: BreakpointHit?.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

@Suite(.timeLimit(.minutes(1)))
struct BreakpointTests {
    private func breakpoint(_ pattern: String, request: Bool = true, response: Bool = false) -> RuleSet {
        RuleSet(breakpoints: [BreakpointRule(name: "bp", matcher: RuleMatcher(pattern: pattern), onRequest: request, onResponse: response)])
    }

    @Test func pausedRequestCanBeEdited() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.upstreamPort)/edit"
        await plain.proxy.updateRules(breakpoint(url))

        async let raw = plain.send("POST", url, body: "original")
        let hit = try #require(await nextHit(of: plain.proxy.breakpointHits))
        #expect(hit.phase == .request)
        #expect(hit.requestBody == Data("original".utf8))
        #expect(hit.request.method == "POST")
        await plain.proxy.resolveBreakpoint(hit.id, .resume(BreakpointEdit(
            method: "PUT",
            headers: [HTTPHeader(name: "X-Edited", value: "yes"), HTTPHeader(name: "Connection", value: "close")],
            body: Data("changed!!".utf8)
        )))

        let response = try await raw
        #expect(response.hasSuffix("method=PUT uri=/edit host=127.0.0.1:\(plain.upstreamPort) body=changed!!"))
        #expect(response.lowercased().contains("x-seen-headers: x-edited,") || response.lowercased().contains(",x-edited"))
        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.id == hit.flowID)
        let applied = try #require(flow.appliedRules.first)
        #expect(applied.kind == .breakpoint)
        #expect(applied.breakpointPhase == .request)
        #expect(applied.summary == "Breakpoint: bp, đã sửa method, header, body")
        let stage = try #require(flow.stages.first { $0.detail?.hasPrefix("Breakpoint request") == true })
        #expect(stage.duration.map { $0 > .zero } == true)
        #expect(flow.request.method == "PUT")
        #expect(flow.requestBody == Data("changed!!".utf8))
        try await plain.shutdown()
    }

    @Test func pausedResponseCanBeEdited() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.upstreamPort)/resp"
        await plain.proxy.updateRules(breakpoint(url, request: false, response: true))

        async let raw = plain.send("GET", url)
        let hit = try #require(await nextHit(of: plain.proxy.breakpointHits))
        #expect(hit.phase == .response)
        #expect(hit.response?.statusCode == 201)
        #expect(hit.responseBody.map { String(decoding: $0, as: UTF8.self).hasPrefix("method=GET") } == true)
        await plain.proxy.resolveBreakpoint(hit.id, .resume(BreakpointEdit(statusCode: 202, body: Data("patched".utf8))))

        let response = try await raw
        #expect(response.hasPrefix("HTTP/1.1 202 Accepted\r\n"))
        #expect(response.lowercased().contains("content-length: 7\r\n"))
        #expect(response.hasSuffix("\r\n\r\npatched"))
        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.response?.statusCode == 202)
        #expect(flow.appliedRules.first?.summary == "Breakpoint: bp, đã sửa status, body")
        #expect(flow.appliedRules.first?.breakpointPhase == .response)
        try await plain.shutdown()
    }

    @Test func abortReturns502WithoutCallingUpstream() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.deadPort)/abort"
        await plain.proxy.updateRules(breakpoint(url))

        async let raw = plain.send("GET", url)
        let hit = try #require(await nextHit(of: plain.proxy.breakpointHits))
        await plain.proxy.resolveBreakpoint(hit.id, .abort)

        #expect(try await raw.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))
        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.failureCode == "aborted_by_breakpoint")
        #expect(flow.stages.first { $0.kind == .upstream }?.outcome == .skipped)
        try await plain.shutdown()
    }

    @Test func unresolvedBreakpointTimesOutAndContinues() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let url = "http://127.0.0.1:\(upstreamPort)/slow"
        let proxy = NIOProxyServer(rules: breakpoint(url), breakpointTimeout: .milliseconds(200))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        async let raw = sendRaw("GET \(url) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        _ = try #require(await nextHit(of: proxy.breakpointHits))
        #expect(try await raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.appliedRules.first?.summary == "Breakpoint: bp, hết giờ chờ, tiếp tục không sửa")
        #expect(flow.failure == nil)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func clientLeavingWhilePausedIsRecorded() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.upstreamPort)/leave"
        await plain.proxy.updateRules(breakpoint(url))

        let (client, _) = try await openRaw("GET \(url) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", toPort: plain.proxyPort, group: plain.group)
        let hit = try #require(await nextHit(of: plain.proxy.breakpointHits))
        try await client.close().checkedGet()

        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.reason == .clientCancelled)
        #expect(flow.failure == "client đóng kết nối khi đang dừng ở breakpoint (client_closed)")
        await plain.proxy.resolveBreakpoint(hit.id, .continueUnchanged)
        try await plain.shutdown()
    }

    @Test func concurrentBreakpointsResolveIndependently() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let base = "http://127.0.0.1:\(plain.upstreamPort)"
        await plain.proxy.updateRules(breakpoint("\(base)/c*"))

        async let first = plain.send("GET", "\(base)/c1")
        let hitA = try #require(await nextHit(of: plain.proxy.breakpointHits))
        async let second = plain.send("GET", "\(base)/c2")
        let hitB = try #require(await nextHit(of: plain.proxy.breakpointHits))
        #expect(Set([hitA.request.url.path, hitB.request.url.path]) == ["/c1", "/c2"])

        await plain.proxy.resolveBreakpoint(hitB.id, .resume(BreakpointEdit(headers: [HTTPHeader(name: "Connection", value: "close")], body: Data("B".utf8))))
        await plain.proxy.resolveBreakpoint(hitA.id, .continueUnchanged)
        let responses = try await [first, second]
        let edited = hitB.request.url.path == "/c1" ? responses[0] : responses[1]
        let untouched = hitB.request.url.path == "/c1" ? responses[1] : responses[0]
        #expect(edited.hasSuffix("body=B"))
        #expect(untouched.hasSuffix("body="))
        try await plain.shutdown()
    }

    @Test func breakpointWorksOnDecryptedRequests() async throws {
        let fixture = try await InterceptionTests.Fixture.make(patterns: ["localhost"])
        await fixture.proxy.updateRules(breakpoint("https://localhost/bp"))
        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(fixture.upstreamPort)", group: fixture.group)
        let tls = try clientContext(trusting: [try fixture.proxyCA])

        async let response = sendHTTPSRequest(over: tunnel.channel, serverName: "localhost", path: "/bp", tls: tls)
        let hit = try #require(await nextHit(of: fixture.proxy.breakpointHits))
        #expect(hit.request.rawURL == "https://localhost/bp")
        await fixture.proxy.resolveBreakpoint(hit.id, .resume(BreakpointEdit(body: Data("secret".utf8))))

        let result = try await response
        #expect(result.head.status.code == 201)
        #expect(result.body.map { String(buffer: $0) }?.hasSuffix("body=secret") == true)
        let flow = try #require(await nextFlow(of: fixture.proxy.events).completed)
        #expect(flow.reason == .decrypted)
        #expect(flow.appliedRules.first?.kind == .breakpoint)

        try? await tunnel.channel.close().checkedGet()
        try await fixture.shutdown()
    }
}
