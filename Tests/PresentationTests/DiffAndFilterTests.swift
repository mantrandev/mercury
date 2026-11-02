import Domain
import Foundation
import Testing
@testable import Presentation

struct LineDiffTests {
    @Test func identicalInputsAreAllSame() {
        let rows = LineDiff.rows(["a", "b"], ["a", "b"])
        #expect(rows.map(\.kind) == [.same, .same])
        #expect(rows.map(\.leftNumber) == [1, 2])
    }

    @Test func pairsReplacementAndKeepsAlignment() {
        let rows = LineDiff.rows(["a", "b", "c", "d"], ["a", "B", "c", "d", "e"])
        #expect(rows.map(\.kind) == [.same, .changed, .same, .same, .added])
        #expect(rows[1].left == "b" && rows[1].right == "B")
        #expect(rows[4].leftNumber == nil && rows[4].rightNumber == 5)
    }

    @Test func removalsAndInsertionsOnEitherSide() {
        let rows = LineDiff.rows(["x", "a", "b"], ["a", "b", "y"])
        #expect(rows.map(\.kind) == [.removed, .same, .same, .added])
        #expect(LineDiff.rows([], ["n"]).map(\.kind) == [.added])
        #expect(LineDiff.rows(["o"], []).map(\.kind) == [.removed])
        #expect(LineDiff.rows([], []).isEmpty)
    }

    @Test func everyInputLineAppearsOnceInOrder() {
        let left = (0..<200).map { "l\($0 % 17)" }
        let right = (0..<230).map { "l\(($0 * 7) % 19)" }
        let rows = LineDiff.rows(left, right)
        #expect(rows.compactMap(\.left) == left)
        #expect(rows.compactMap(\.right) == right)
        #expect(rows.filter { $0.kind == .same }.allSatisfy { $0.left == $0.right })
    }

    @Test func headerDiffClassifiesAndIgnoresVolatile() {
        let left = [HTTPHeader(name: "Date", value: "Mon"), HTTPHeader(name: "Content-Type", value: "json"), HTTPHeader(name: "X-Old", value: "1"), HTTPHeader(name: "Set-Cookie", value: "a"), HTTPHeader(name: "set-cookie", value: "b")]
        let right = [HTTPHeader(name: "date", value: "Tue"), HTTPHeader(name: "Content-Type", value: "json"), HTTPHeader(name: "X-New", value: "2"), HTTPHeader(name: "Set-Cookie", value: "a"), HTTPHeader(name: "Set-Cookie", value: "c")]
        let all = HeaderDiff.rows(left, right)
        #expect(all.rows.map { $0.label ?? "" } == ["Date", "Content-Type", "X-Old", "Set-Cookie", "X-New"])
        #expect(all.rows.map(\.kind) == [.changed, .same, .removed, .changed, .added])
        #expect(all.rows[3].left == "a\nb")
        let filtered = HeaderDiff.rows(left, right, ignoring: FlowComparison.volatileHeaders)
        #expect(filtered.hidden == 1)
        #expect(!filtered.rows.contains { $0.label == "Date" })
    }

    @Test func jsonBodiesAreNormalizedBeforeDiff() {
        let a = FlowRecord(number: 1, flow: makeFlow(responseHeaders: [HTTPHeader(name: "Content-Type", value: "application/json")], responseBody: Data(#"{"b":1,"a":{"x":true}}"#.utf8)), isCompleted: true)
        let b = FlowRecord(number: 2, flow: makeFlow(status: 201, responseHeaders: [HTTPHeader(name: "Content-Type", value: "application/json")], responseBody: Data(#"{"a":{"x":false},"b":1}"#.utf8)), isCompleted: true)
        let comparison = FlowComparison(left: a, right: b)
        let rows = comparison.body(.response)
        #expect(rows.filter { $0.kind != .same }.count == 1)
        #expect(rows.first { $0.kind == .changed }?.right?.contains("false") == true)
        #expect(comparison.startLine(.response).kind == .changed)
        #expect(comparison.startLine(.request).kind == .same)
        #expect(comparison.swapped.left.number == 2)
    }

    @Test func binaryBodiesCompareByDigest() {
        let flow = makeFlow(responseHeaders: [HTTPHeader(name: "Content-Type", value: "image/png")], responseBody: Data([0, 1, 2, 3]))
        let lines = FlowComparison.bodyLines(flow, .response)
        #expect(lines.count == 1 && lines[0].hasPrefix("nhị phân"))
    }
}

struct AdvancedFilterTests {
    private func record(_ flow: Flow, completed: Bool = true) -> FlowRecord {
        FlowRecord(number: 1, flow: flow, isCompleted: completed)
    }

    private var sample: FlowRecord {
        var flow = makeFlow(
            url: "https://api.acme.dev/v1/Orders/42?x=1",
            requestHeaders: [HTTPHeader(name: "Authorization", value: "Bearer ABC"), HTTPHeader(name: "X-Trace", value: "t-1")],
            responseHeaders: [HTTPHeader(name: "Content-Type", value: "application/json; charset=utf-8")],
            responseBody: Data(#"{"status":"Shipped","items":[1,2]}"#.utf8)
        )
        flow.duration = .milliseconds(750)
        flow.responseBodyBytes = 12 * 1024
        return record(flow)
    }

    private func matches(_ text: String, _ record: FlowRecord) -> Bool {
        FilterState(searchText: text).matches(record)
    }

    @Test func headerTerms() {
        #expect(matches("header:authorization", sample))
        #expect(matches("header:Authorization=bearer", sample))
        #expect(matches("header:content-type=json", sample))
        #expect(!matches("header:authorization=xyz", sample))
        #expect(!matches("header:cookie", sample))
    }

    @Test func bodyTermsUsePrecomputedLowercasedText() {
        #expect(matches("body:shipped", sample))
        #expect(matches("body:[1,2]", sample))
        #expect(!matches("body:cancelled", sample))
        #expect(sample.bodyText.contains("shipped"))
    }

    @Test func regexMatchesURLAndKeepsCase() {
        #expect(matches("regex:/v1/orders/\\d+", sample))
        #expect(!matches("regex:/v2/", sample))
        let broken = FilterState(searchText: "regex:[oops")
        #expect(broken.searchIssues == ["regex:[oops"])
        #expect(!broken.matches(sample))
    }

    @Test func sizeAndDurationComparisons() {
        #expect(matches("size>10kb", sample))
        #expect(!matches("size>12kb", sample))
        #expect(matches("size>=12kb", sample))
        #expect(matches("size<1mb", sample))
        #expect(matches("duration>500ms", sample))
        #expect(matches("duration<1s", sample))
        #expect(!matches("duration>0.8s", sample))
        #expect(FilterState(searchText: "size>abc").searchIssues == ["size>abc"])
        #expect(matches("sizeable", record(makeFlow(url: "http://sizeable.dev/"))))
        var pending = makeFlow(status: nil)
        pending.duration = .seconds(5)
        #expect(!matches("duration>1s", record(pending, completed: false)))
    }

    @Test func termsCombineWithAndAndQuotesGroupSpaces() {
        #expect(matches("host:acme header:x-trace body:shipped size>1kb", sample))
        #expect(!matches("host:acme body:missing", sample))
        let quoted = record(makeFlow(responseHeaders: [HTTPHeader(name: "Content-Type", value: "text/plain")], responseBody: Data("hello big world".utf8)))
        #expect(matches("body:\"big world\"", quoted))
        #expect(!matches("body:\"world big\"", quoted))
        #expect(FilterState(searchText: "host:").isActive == false)
    }

    @Test func bodySearchSkipsBinaryAndLimitsBytes() {
        let image = record(makeFlow(responseHeaders: [HTTPHeader(name: "Content-Type", value: "image/png")], responseBody: Data("needle".utf8)))
        #expect(image.bodyText.isEmpty)
        let big = String(repeating: "a", count: FlowRecord.bodySearchLimit) + "needle"
        let large = record(makeFlow(responseHeaders: [HTTPHeader(name: "Content-Type", value: "text/plain")], responseBody: Data(big.utf8)))
        #expect(large.bodyTextPending)
        #expect(large.searchableBodyText.utf8.count == FlowRecord.bodySearchLimit)
        #expect(!matches("body:needle", large))
    }

    @Test @MainActor func savedFilterApplyUpdatesSearchFieldOnNextTurn() async throws {
        let model = WorkspaceModel()
        model.ingest([.completed(makeFlow(url: "http://a.dev/x")), .completed(makeFlow(url: "http://b.dev/y"))])
        model.filter = FilterState(searchText: "a.dev")
        let saved = try #require(model.saveCurrentFilter(name: "a"))
        model.applyFilterNow(FilterState())
        #expect(model.visible.count == 2)
        model.applySavedFilter(saved.id)
        #expect(model.visible.count == 1)
        for _ in 0..<50 where model.searchFieldText != "a.dev" { await Task.yield() }
        #expect(model.searchFieldText == "a.dev")
        model.searchFieldText = "b.dev"
        #expect(model.filter.searchText == "b.dev")
    }

    @Test @MainActor func savedFiltersRoundTripAndApply() {
        let model = WorkspaceModel()
        var persisted: [SavedFilter] = []
        model.onSavedFiltersChanged = { persisted = $0 }
        #expect(model.saveCurrentFilter(name: "x") == nil)
        model.filter = FilterState(tokens: [.status(.s5xx)], searchText: "header:x-trace")
        let saved = model.saveCurrentFilter(name: "  ")
        #expect(saved?.name == "5xx header:x-trace")
        #expect(persisted.count == 1)
        #expect(SavedFilter.decode(SavedFilter.encode(persisted)) == persisted)
        model.filter.clear()
        #expect(!model.isCurrentFilter(persisted[0]))
        model.applySavedFilter(persisted[0].id)
        #expect(model.filter.tokens == [.status(.s5xx)])
        #expect(model.filter.searchText == "header:x-trace")
        #expect(model.isCurrentFilter(persisted[0]))
        model.renameSavedFilter(persisted[0].id, to: "Lỗi server")
        #expect(persisted[0].name == "Lỗi server")
        model.deleteSavedFilter(persisted[0].id)
        #expect(persisted.isEmpty)
        let scoped = SavedFilter(name: "a", filter: FilterState(tokens: [.scope(.appDomain("com.x", "acme.dev")), .scheme(.websocket)]))
        #expect(SavedFilter.decode(SavedFilter.encode([scoped])) == [scoped])
    }
}
