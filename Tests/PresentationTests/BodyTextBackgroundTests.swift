import Domain
import Foundation
import Testing
@testable import Presentation

@MainActor
struct BodyTextBackgroundTests {
    private func bigFlow(_ word: String, size: Int = 100 * 1024) -> Flow {
        let filler = String(repeating: "x", count: size - word.utf8.count - 20)
        let body = Data(("{\"note\":\"" + word + "\",\"pad\":\"" + filler + "\"}").utf8)
        return makeFlow(url: "https://api.acme.dev/" + word, responseHeaders: [HTTPHeader(name: "Content-Type", value: "application/json")], responseBody: body, reason: .decrypted)
    }

    private func waitForBodyTexts(_ model: WorkspaceModel) async {
        for _ in 0..<400 {
            if model.store.records.allSatisfy({ !$0.bodyTextPending }) { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func largeBodiesAreIndexedInBackgroundAndBodyFilterIsStable() async {
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        let needle = bigFlow("needlealpha")
        let other = bigFlow("haystack")
        let small = makeFlow(url: "https://api.acme.dev/small", responseHeaders: [HTTPHeader(name: "Content-Type", value: "text/plain")], responseBody: Data("needlealpha small".utf8))
        model.applyFilterNow(FilterState(searchText: "body:needlealpha"))
        model.ingest([.completed(needle), .completed(other), .completed(small)])
        #expect(model.store.count == 3)
        #expect(model.store.record(id: needle.id)?.bodyTextPending == true)
        #expect(model.store.record(id: small.id)?.bodyTextPending == false)
        #expect(Set(model.visible.map(\.id)) == [needle.id, small.id])
        await waitForBodyTexts(model)
        model.applyBodyTexts()
        #expect(model.store.records.allSatisfy { !$0.bodyTextPending })
        #expect(model.store.record(id: needle.id)?.bodyText.contains("needlealpha") == true)
        #expect(Set(model.visible.map(\.id)) == [needle.id, small.id])
        #expect(model.visible.allSatisfy { !$0.bodyTextPending })
        model.recomputeVisible()
        #expect(Set(model.visible.map(\.id)) == [needle.id, small.id])
    }

    @Test func evictionWhileIndexingDoesNotCrash() async {
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.store = FlowStore(maxFlows: 5)
        model.ingest((0..<5).map { .completed(bigFlow("first\($0)")) })
        model.ingest((0..<5).map { .completed(bigFlow("second\($0)")) })
        model.clearSession()
        model.ingest((0..<3).map { .completed(bigFlow("third\($0)")) })
        await waitForBodyTexts(model)
        try? await Task.sleep(for: .milliseconds(100))
        model.applyBodyTexts()
        #expect(model.store.count == 3)
        #expect(model.store.records.allSatisfy { !$0.bodyTextPending && $0.bodyText.contains("third") })
    }

    @Test func estimateGrowsWhenTextArrives() {
        var store = FlowStore()
        let flow = bigFlow("estimate")
        store.apply(.completed(flow))
        let before = store.totalBytes
        let record = store.record(id: flow.id)!
        let job = record.bodyTextJob!
        let first = store.attachBodyText(job.run())
        #expect(first)
        #expect(store.totalBytes > before)
        let second = store.attachBodyText(job.run())
        #expect(!second)
    }
}
