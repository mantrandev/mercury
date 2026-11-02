import Domain
import Foundation
import NIOCore
import NIOPosix
import ProxyEngine
import Testing
@testable import Presentation

@MainActor
struct BreakpointModelTests {
    private func startedModel(timeout: Duration = .seconds(300)) async throws -> (WorkspaceModel, FakeProxyServer) {
        let log = FactoryLog()
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.breakpointTimeout = timeout
        model.start(patterns: [], host: "127.0.0.1", port: 9091) { patterns in
            let server = FakeProxyServer()
            log.calls.append((patterns, server))
            return server
        }
        for _ in 0..<200 where log.calls.isEmpty || model.proxyState != .running(host: "127.0.0.1", port: 9091) {
            try await Task.sleep(for: .milliseconds(5))
        }
        return (model, log.calls[0].server)
    }

    private func hit(for flow: Flow, phase: BreakpointPhase = .request) -> BreakpointHit {
        BreakpointHit(flowID: flow.id, ruleID: UUID(), ruleName: "orders", phase: phase, request: flow.request, requestBody: Data("{\"qty\":1}".utf8), response: phase == .response ? HTTPResponseHead(statusCode: 200, headers: [HTTPHeader(name: "X-A", value: "1")]) : nil, responseBody: phase == .response ? Data("{\"ok\":true}".utf8) : nil)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func hitPausesRowAndResumeSendsEditedBody() async throws {
        let (model, server) = try await startedModel()
        let flow = makeFlow(method: "POST", url: "https://api.acme.dev/v1/orders", status: nil, reason: .decrypted)
        model.ingest([.started(flow)])
        let incoming = hit(for: flow)
        server.hitContinuation.yield(incoming)
        try await waitFor { model.activeHit != nil }
        #expect(model.activeHit?.id == incoming.id)
        let record = try #require(model.store.record(id: flow.id))
        #expect(record.isPaused)
        #expect(PWSemantic.status(record).label == "Đang dừng")
        #expect(PWSemantic.ruleGlyph(record)?.symbol == "pause.fill")
        #expect(model.hitDeadline(incoming.id) != nil)

        var draft = BreakpointEditDraft(hit: incoming)
        draft.bodyText = "{\"qty\":5}"
        draft.headersText += "\nX-Edited: yes"
        await model.resolveBreakpoint(incoming.id, .resume(draft.edit))
        #expect(model.activeHit == nil)
        #expect(model.store.record(id: flow.id)?.isPaused == false)
        let decisions = await server.resolutions
        guard case .resume(let edit) = decisions.first else { Issue.record("expected resume"); return }
        #expect(edit.body == Data("{\"qty\":5}".utf8))
        #expect(edit.method == "POST")
        #expect(edit.url?.absoluteString == "https://api.acme.dev/v1/orders")
        #expect(edit.headers?.contains(HTTPHeader(name: "X-Edited", value: "yes")) == true)
    }

    @Test func hitBeforeFlowStillMarksRowAndAbortWorks() async throws {
        let (model, server) = try await startedModel()
        let flow = makeFlow(url: "https://api.acme.dev/x", status: nil, reason: .decrypted)
        let incoming = hit(for: flow)
        server.hitContinuation.yield(incoming)
        try await waitFor { model.activeHit != nil }
        model.ingest([.started(flow)])
        #expect(model.store.record(id: flow.id)?.isPaused == true)
        await model.resolveBreakpoint(incoming.id, .abort)
        #expect(await server.resolutions == [.abort])
        #expect(model.store.record(id: flow.id)?.isPaused == false)
    }

    @Test func queueResolvesInOrderAndTimesOutUnchanged() async throws {
        let (model, server) = try await startedModel(timeout: .milliseconds(60))
        let first = hit(for: makeFlow(url: "https://a.dev/1", reason: .decrypted))
        let second = hit(for: makeFlow(url: "https://a.dev/2", reason: .decrypted))
        server.hitContinuation.yield(first)
        server.hitContinuation.yield(second)
        try await waitFor { model.breakpointQueue.count == 2 }
        #expect(model.activeHit?.id == first.id)
        try await waitFor { model.breakpointQueue.isEmpty }
        for _ in 0..<200 where await server.resolvedIDs.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(Set(await server.resolvedIDs) == [first.id, second.id])
        #expect(await server.resolutions == [.continueUnchanged, .continueUnchanged])
    }

    @Test func responseDraftEditsStatusHeadersBody() {
        let flow = makeFlow(url: "https://a.dev/x", reason: .decrypted)
        var draft = BreakpointEditDraft(hit: hit(for: flow, phase: .response))
        #expect(draft.statusCode == "200")
        #expect(draft.headersText == "X-A: 1")
        draft.statusCode = "418"
        draft.bodyText = "teapot"
        #expect(draft.edit == BreakpointEdit(statusCode: 418, headers: [HTTPHeader(name: "X-A", value: "1")], body: Data("teapot".utf8)))
        draft.statusCode = "9"
        #expect(draft.validationError != nil)
        var binary = BreakpointHit(flowID: flow.id, ruleID: UUID(), ruleName: "b", phase: .request, request: flow.request, requestBody: Data([0, 1, 2]))
        binary.requestBody = Data([0, 1, 2])
        let binaryDraft = BreakpointEditDraft(hit: binary)
        #expect(binaryDraft.bodyIsBinary)
        #expect(binaryDraft.edit.body == nil)
    }

    @Test func breakpointRulesAreSavedAndPrefilledFromFlow() {
        let spy = RuleSpy()
        let rules = RulesModel(ruleSet: RuleSet(), mapLocalDirectory: FileManager.default.temporaryDirectory, persist: { spy.saved.append($0) }, apply: { spy.applied.append($0) })
        let record = FlowRecord(number: 1, flow: makeFlow(method: "POST", url: "https://api.acme.dev/v1/orders?x=1", reason: .decrypted), isCompleted: true)
        rules.beginBreakpoint(for: record)
        var draft = try! #require(rules.editingBreakpoint)
        #expect(draft.testResult == .matches)
        draft.onRequest = false
        #expect(draft.validationError == "Chọn ít nhất một pha: request hoặc response")
        draft.onResponse = true
        rules.saveBreakpoint(draft.rule)
        #expect(rules.breakpoints.count == 1)
        #expect(rules.breakpoints[0].onResponse && !rules.breakpoints[0].onRequest)
        #expect(spy.saved.last?.breakpoints.count == 1)
        rules.setBreakpointEnabled(draft.id, false)
        #expect(rules.breakpoints[0].isEnabled == false)
        rules.deleteBreakpoint(draft.id)
        #expect(rules.breakpoints.isEmpty)
    }
}

@MainActor
struct BreakpointIntegrationTests {
    @Test func editedHeaderReachesUpstream() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let box = CaptureBox()
        let upstream = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(CaptureHandler { box.set($0) })
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let upstreamPort = try #require(upstream.localAddress?.port)
        let url = "http://127.0.0.1:" + String(upstreamPort) + "/v1/pause"
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        let rules = RulesModel(ruleSet: RuleSet(), mapLocalDirectory: FileManager.default.temporaryDirectory, persist: { _ in }, apply: { [weak model] in await model?.updateRules($0) })
        model.start(patterns: [], host: "127.0.0.1", port: 0) { _ in NIOProxyServer() }
        var proxyPort = 0
        for _ in 0..<400 {
            if case .running(_, let port) = model.proxyState { proxyPort = port; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        rules.saveBreakpoint(BreakpointRule(name: "pause", matcher: RuleMatcher(pattern: url), onRequest: true))
        for _ in 0..<200 where model.currentRules.breakpoints.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

        let port = proxyPort
        let response = Task.detached { () -> String in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = ["-s", "--max-time", "20", "--proxy", "http://127.0.0.1:" + String(port), url]
            let output = Pipe()
            process.standardOutput = output
            try? process.run()
            process.waitUntilExit()
            return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        for _ in 0..<500 where model.activeHit == nil { try await Task.sleep(for: .milliseconds(10)) }
        let hit = try #require(model.activeHit)
        #expect(hit.phase == .request)
        #expect(box.get() == nil)
        var draft = BreakpointEditDraft(hit: hit)
        draft.headersText += "\nX-Edited: yes"
        await model.resolveBreakpoint(hit.id, .resume(draft.edit))
        #expect(await response.value == "ok")
        let received = try #require(box.get())
        #expect(received.headers.contains { $0.0 == "X-Edited" && $0.1 == "yes" })
        var recorded: FlowRecord?
        for _ in 0..<300 where recorded == nil {
            recorded = model.store.records.last { $0.isCompleted && $0.pathAndQuery == "/v1/pause" }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(recorded?.flow.appliedRules.contains { $0.kind == .breakpoint } == true)
        #expect(recorded?.isPaused == false)

        await model.stop()
        try? await upstream.close()
        try? await group.shutdownGracefully()
    }
}
