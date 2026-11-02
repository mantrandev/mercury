import Domain
import Foundation
import NIOCore
import NIOPosix
import ProxyEngine
import Testing
@testable import Presentation

@MainActor
final class RuleSpy {
    var saved: [RuleSet] = []
    var applied: [RuleSet] = []
}

@MainActor
struct RulesModelTests {
    private func makeRules(_ spy: RuleSpy, directory: URL = FileManager.default.temporaryDirectory.appending(path: "pw-maplocal-\(UUID().uuidString)")) -> RulesModel {
        RulesModel(ruleSet: RuleSet(), mapLocalDirectory: directory, persist: { spy.saved.append($0) }, apply: { spy.applied.append($0) })
    }

    private func waitApplied(_ spy: RuleSpy, count: Int) async throws {
        for _ in 0..<200 where spy.applied.count < count {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func everyChangeIsPersistedAndApplied() async throws {
        let spy = RuleSpy()
        let rules = makeRules(spy)
        rules.blockHost("ads.example.com")
        try await waitApplied(spy, count: 1)
        #expect(spy.saved.count == 1)
        #expect(spy.applied.last?.rules.first?.matcher.pattern == "*://ads.example.com/*")
        let id = rules.ruleSet.rules[0].id
        rules.setEnabled(id, false)
        rules.duplicate(id)
        rules.delete(id)
        try await waitApplied(spy, count: 4)
        #expect(spy.saved.count == 4)
        #expect(rules.ruleSet.rules.map(\.name) == ["Chặn ads.example.com (bản sao)"])
        rules.setEnabled(UUID(), true)
        #expect(spy.saved.count == 4)
    }

    @Test func mapLocalFromFlowWritesBodyFileAndMatchesURL() throws {
        let spy = RuleSpy()
        let directory = FileManager.default.temporaryDirectory.appending(path: "pw-maplocal-\(UUID().uuidString)")
        let rules = makeRules(spy, directory: directory)
        let gzipped = Data(base64Encoded: "H4sIAJG45moAA6tWykjNyclXslJKr8osUKoFAPZPBW8QAAAA")!
        let flow = makeFlow(method: "GET", url: "https://api.acme.dev/v1/orders?page=2", status: 201, responseHeaders: [
            HTTPHeader(name: "Content-Type", value: "application/json"),
            HTTPHeader(name: "Content-Encoding", value: "gzip"),
            HTTPHeader(name: "Content-Length", value: "36"),
            HTTPHeader(name: "X-Trace", value: "abc"),
        ], responseBody: gzipped, reason: .decrypted)
        let record = FlowRecord(number: 1, flow: flow, isCompleted: true)
        let rule = try rules.mapLocal(from: record)
        guard case .mapLocal(let response) = rule.action else { Issue.record("not map local"); return }
        #expect(response.statusCode == 201)
        #expect(response.headers.map(\.name) == ["Content-Type", "X-Trace"])
        let file = try #require(response.filePath)
        #expect(file.hasPrefix(directory.path))
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "{\"hello\":\"gzip\"}")
        #expect(rule.matcher.methods == ["GET"])
        #expect(rule.matcher.matches(url: "https://api.acme.dev/v1/orders?page=9", method: "GET"))
        #expect(!rule.matcher.matches(url: "https://api.acme.dev/v1/orders/9", method: "GET"))
        #expect(!rule.matcher.matches(url: "https://api.acme.dev/v1/orders", method: "POST"))
        #expect(rules.ruleSet.rules == [rule])
    }

    @Test func groupsReorderWithoutTouchingOtherKinds() {
        let rules = makeRules(RuleSpy())
        rules.blockHost("a.dev")
        rules.save(Rule(name: "remote", matcher: RuleMatcher(pattern: "*"), action: .mapRemote(MapRemoteTarget(host: "staging"))))
        rules.blockHost("b.dev")
        rules.blockHost("c.dev")
        rules.move(.block, from: IndexSet(integer: 2), to: 0)
        #expect(rules.ruleSet.rules.map(\.name) == ["Chặn c.dev", "remote", "Chặn a.dev", "Chặn b.dev"])
        rules.setGroupEnabled(.block, false)
        #expect(rules.ruleSet.rules.filter { $0.action.kind == .block }.allSatisfy { !$0.isEnabled })
        #expect(rules.ruleSet.rules.first { $0.name == "remote" }?.isEnabled == true)
        #expect(!rules.isGroupEnabled(.block))
    }

    @Test func recordOnlyHostSetsAllowList() {
        let rules = makeRules(RuleSpy())
        rules.recordOnlyHost("api.acme.dev")
        #expect(rules.ruleSet.allowListEnabled)
        #expect(rules.ruleSet.allowList.map(\.pattern) == ["*://api.acme.dev/*"])
        rules.addAllowPattern("*://cdn.acme.dev/*")
        rules.addAllowPattern("*://cdn.acme.dev/*")
        #expect(rules.ruleSet.allowList.count == 2)
        rules.removeAllowPattern(at: 0)
        #expect(rules.ruleSet.allowList.map(\.pattern) == ["*://cdn.acme.dev/*"])
    }

    @Test func patternTesterAndDraftValidation() {
        let wildcard = RuleMatcher(pattern: "https://api.acme.dev/v1/*", methods: ["POST"])
        #expect(RuleTester.test(wildcard, url: "https://api.acme.dev/v1/orders", method: "POST") == .matches)
        #expect(RuleTester.test(wildcard, url: "https://api.acme.dev/v2/orders", method: "POST") == .noMatch)
        #expect(RuleTester.test(wildcard, url: "https://api.acme.dev/v1/orders", method: "GET") == .noMatch)
        #expect(RuleTester.test(wildcard, url: "", method: "GET") == .empty)
        let broken = RuleMatcher(mode: .regex, pattern: "^https://(api")
        #expect(RuleTester.test(broken, url: "https://api", method: "GET") == .invalid("Regex không hợp lệ"))
        var draft = RuleDraft.new(.mapRemote, url: "https://api.acme.dev/v1/x", method: "GET")
        #expect(draft.validationError == "Nhập ít nhất một trường đích")
        draft.remoteHost = "staging.acme.dev"
        draft.remotePort = "abc"
        #expect(draft.validationError == "Port phải là số")
        draft.remotePort = "8443"
        draft.preserveHost = true
        #expect(draft.validationError == nil)
        #expect(draft.testResult == .matches)
        guard case .mapRemote(let target) = draft.rule.action else { Issue.record("not remote"); return }
        #expect(target == MapRemoteTarget(host: "staging.acme.dev", port: 8443, preserveHostHeader: true))
        #expect(RuleDraft(rule: draft.rule).rule == draft.rule)
        var block = RuleDraft.new(.block, url: "*://ads.dev/*", method: nil)
        block.blockDrops = true
        #expect(block.rule.action == .block(.dropConnection))
    }

    @Test func blockedFlowsAreWarningsNotErrorsAndModifiedChipFilters() {
        var blocked = makeFlow(url: "https://ads.dev/x", status: 403, reason: .decrypted, failure: "bị chặn bởi rule ads (blocked_by_rule)", failureCode: "blocked_by_rule")
        blocked.appliedRules = [AppliedRule(ruleID: UUID(), ruleName: "ads", kind: .block, summary: "403")]
        var mapped = makeFlow(url: "https://api.acme.dev/v1/orders", reason: .decrypted)
        mapped.appliedRules = [AppliedRule(ruleID: UUID(), ruleName: "orders mock", kind: .mapLocal, summary: "file orders.json")]
        let model = WorkspaceModel()
        model.ingest([.completed(blocked), .completed(mapped), .completed(makeFlow(url: "http://plain.dev/"))])
        let blockedRecord = model.store.records[0]
        #expect(blockedRecord.isBlocked && !blockedRecord.isError)
        #expect(model.errorCount == 0)
        let status = PWSemantic.status(blockedRecord)
        #expect(status.label == "Chặn 403")
        #expect(status.style.foreground == PWNSColor.warning)
        #expect(PWSemantic.ruleGlyph(blockedRecord)?.symbol == "nosign")
        #expect(PWSemantic.ruleGlyph(model.store.records[1])?.tooltip == "orders mock: file orders.json")
        model.filter.toggle(.pipeline(.modified))
        #expect(model.visible.count == 2)
        let interceptor = PipelineStage(kind: .interceptors, outcome: .passed, detail: "Block: ads")
        #expect(PWSemantic.decisionChip(interceptor, flow: blocked)?.text == "Chặn")
        #expect(PWSemantic.decisionChip(interceptor, flow: mapped)?.text == "Đã sửa")
    }
}

@MainActor
struct RulesIntegrationTests {
    private func curl(proxyPort: Int, url: String) async throws -> String {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = ["-s", "--max-time", "10", "--proxy", "http://127.0.0.1:" + String(proxyPort), url]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            process.waitUntilExit()
            return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }.value
    }

    @Test func mapLocalCreatedThroughModelServesNextRequest() async throws {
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
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        let directory = FileManager.default.temporaryDirectory.appending(path: "pw-maplocal-\(UUID().uuidString)")
        let rules = RulesModel(ruleSet: RuleSet(), mapLocalDirectory: directory, persist: { _ in }, apply: { [weak model] in await model?.updateRules($0) })
        model.rulesModel = rules
        model.start(patterns: [], host: "127.0.0.1", port: 0) { _ in NIOProxyServer() }
        var proxyPort = 0
        for _ in 0..<400 {
            if case .running(_, let port) = model.proxyState { proxyPort = port; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let url = "http://127.0.0.1:" + String(upstreamPort) + "/v1/data"
        #expect(try await curl(proxyPort: proxyPort, url: url) == "ok")
        var record: FlowRecord?
        for _ in 0..<300 where record == nil {
            record = model.store.records.last { $0.isCompleted && $0.pathAndQuery == "/v1/data" }
            try await Task.sleep(for: .milliseconds(10))
        }
        let original = try #require(record)

        var draft = RuleDraft.new(.mapLocal, url: url, method: "GET")
        draft.statusCode = "202"
        draft.headersText = "Content-Type: text/plain"
        draft.bodyText = "mapped-inline"
        rules.save(draft.rule)
        for _ in 0..<200 where model.currentRules.rules.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await curl(proxyPort: proxyPort, url: url) == "mapped-inline")

        rules.delete(draft.id)
        let fromFlow = try rules.mapLocal(from: original)
        guard case .mapLocal(let response) = fromFlow.action, let file = response.filePath else { Issue.record("no file"); return }
        try Data("patched-from-file".utf8).write(to: URL(fileURLWithPath: file))
        for _ in 0..<200 where model.currentRules.rules.first?.id != fromFlow.id { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await curl(proxyPort: proxyPort, url: url) == "patched-from-file")
        var mapped: FlowRecord?
        for _ in 0..<300 where mapped == nil {
            mapped = model.store.records.last { $0.isModified }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(mapped?.flow.appliedRules.first?.kind == .mapLocal)

        await model.stop()
        try? await upstream.close()
        try? await group.shutdownGracefully()
        try? FileManager.default.removeItem(at: directory)
    }
}
