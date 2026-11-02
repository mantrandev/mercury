import Domain
import Foundation
import Persistence
import Testing
@testable import Presentation

@MainActor
struct ScriptRuleTests {
    @Test func scriptsPersistApplyAndReload() async throws {
        let store = RuleSetStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-scripts-\(UUID().uuidString)/rules.json"))
        var applied: [RuleSet] = []
        let rules = RulesModel(ruleSet: RuleSet(), mapLocalDirectory: FileManager.default.temporaryDirectory, persist: { try store.save($0) }, apply: { applied.append($0) })
        rules.beginNewScript(matcher: RuleMatcher(pattern: "*://api.acme.dev/*"), name: "Thêm header")
        let draft = try #require(rules.editingScript)
        #expect(draft.source == ScriptDraft.template)
        #expect(draft.validationError == nil)
        rules.saveScript(draft.rule)
        for _ in 0..<100 where applied.isEmpty { await Task.yield() }
        #expect(applied.last?.scripts.map(\.name) == ["Thêm header"])
        rules.duplicateScript(draft.id)
        rules.setScriptEnabled(draft.id, false)
        let reloaded = try store.load()
        #expect(reloaded.scripts.count == 2)
        #expect(reloaded.scripts[0].isEnabled == false)
        #expect(reloaded.scripts[0].source.contains("function onResponse(context, request, response)"))
        #expect(reloaded.scripts[1].name == "Thêm header (bản sao)")
        rules.setScriptsEnabled(true)
        #expect(rules.scripts.allSatisfy { $0.isEnabled })
        rules.deleteScript(draft.id)
        #expect(try store.load().scripts.count == 1)
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    @Test func draftValidation() {
        var draft = ScriptDraft(rule: ScriptRule(name: "x", matcher: RuleMatcher(pattern: "*"), source: "function onRequest(c, r) { return r }"), testURL: "")
        #expect(draft.validationError == nil)
        draft.source = "console.log(1)"
        #expect(draft.validationError == "Script cần hàm onRequest hoặc onResponse")
        draft.pattern = " "
        #expect(draft.validationError == "Cần nhập pattern")
        #expect(RuleKind.script.title == "Script")
        #expect(RuleKind.script.symbol == "curlybraces")
    }

    @Test func highlighterFindsKeywordsStringsCommentsAndNumbers() {
        let source = "const a = \"x\\\"y\"; // note\nlet b = 42 /* c */ + 'q'; return `t`"
        let tokens = JSHighlighter.tokens(source)
        let utf16 = Array(source.utf16)
        func text(_ token: JSToken) -> String { String(utf16CodeUnits: Array(utf16[token.range]), count: token.range.count) }
        #expect(tokens.filter { $0.kind == .keyword }.map(text) == ["const", "let", "return"])
        #expect(tokens.filter { $0.kind == .string }.map(text) == ["\"x\\\"y\"", "'q'", "`t`"])
        #expect(tokens.filter { $0.kind == .comment }.map(text) == ["// note", "/* c */"])
        #expect(tokens.filter { $0.kind == .number }.map(text) == ["42"])
        #expect(JSHighlighter.tokens("abc1 x2").isEmpty)
        #expect(!JSHighlighter.tokens(ScriptDraft.template).filter { $0.kind == .comment }.isEmpty)
    }

    @Test func scriptErrorsAreWarningsAndLogsAreShown() {
        let flow = Flow(
            request: HTTPRequestHead(method: "GET", url: URL(string: "https://api.acme.dev/x")!, headers: []),
            response: HTTPResponseHead(statusCode: 200, headers: []),
            startedAt: Date(), duration: .milliseconds(5), requestBodyBytes: 0, responseBodyBytes: 0,
            reason: .decrypted, failure: "TypeError: body is undefined", failureCode: "script_error",
            scriptLogs: ["onRequest GET https://api.acme.dev/x", "error: TypeError: body is undefined"]
        )
        let record = FlowRecord(number: 1, flow: flow, isCompleted: true)
        #expect(record.isScriptError)
        #expect(!record.isError)
        let status = PWSemantic.status(record)
        #expect(status.label == "Script lỗi · 200")
        #expect(status.style.foreground == PWNSColor.warning)
        #expect(ScriptLogView.isProblem(flow.scriptLogs[1]))
        #expect(!ScriptLogView.isProblem(flow.scriptLogs[0]))
    }
}

@MainActor
struct TestURLPrefillTests {
    @Test func newDraftsUseSelectedFlowURL() {
        let rules = RulesModel(ruleSet: RuleSet(rules: [Rule(name: "r", matcher: RuleMatcher(pattern: "*"), action: .block(.dropConnection))]), mapLocalDirectory: FileManager.default.temporaryDirectory, persist: { _ in }, apply: { _ in })
        rules.beginNew(.block)
        #expect(rules.editing?.testURL == "")
        rules.selectedURL = { "https://api.acme.dev/v1/orders?page=2" }
        rules.beginNew(.block)
        #expect(rules.editing?.testURL == "https://api.acme.dev/v1/orders?page=2")
        rules.beginNew(.mapRemote, prefill: "https://x.dev/a")
        #expect(rules.editing?.testURL == "https://x.dev/a")
        rules.beginNewBreakpoint()
        #expect(rules.editingBreakpoint?.testURL == "https://api.acme.dev/v1/orders?page=2")
        rules.beginNewScript()
        #expect(rules.editingScript?.testURL == "https://api.acme.dev/v1/orders?page=2")
        rules.beginEdit(rules.ruleSet.rules[0].id)
        #expect(rules.editing?.testURL == "https://api.acme.dev/v1/orders?page=2")
    }

    @Test func workspaceSelectedTestURLSkipsConnect() {
        let model = WorkspaceModel()
        let connect = makeFlow(method: "CONNECT", url: "https://maps.apple.com:443", status: nil, reason: .tunneledNotInSSLList)
        let get = makeFlow(url: "https://api.acme.dev/v1/x?y=1")
        model.ingest([.completed(connect), .completed(get)])
        model.selection = connect.id
        #expect(model.selectedTestURL == nil)
        model.selection = get.id
        #expect(model.selectedTestURL == "https://api.acme.dev/v1/x?y=1")
    }
}
