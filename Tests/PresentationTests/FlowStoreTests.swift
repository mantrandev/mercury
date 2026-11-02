import Domain
import Foundation
@testable import Presentation
import Testing

func makeFlow(
    id: UUID = UUID(),
    method: String = "GET",
    url: String = "http://example.com/",
    status: Int? = 200,
    requestHeaders: [HTTPHeader] = [],
    responseHeaders: [HTTPHeader] = [],
    responseBody: Data = Data(),
    reason: FlowReason = .plainHTTP,
    failure: String? = nil,
    failureCode: String? = nil
) -> Flow {
    Flow(
        id: id,
        request: HTTPRequestHead(method: method, url: URL(string: url)!, headers: requestHeaders),
        response: status.map { HTTPResponseHead(statusCode: $0, headers: responseHeaders) },
        startedAt: Date(timeIntervalSince1970: 0),
        duration: .milliseconds(12),
        requestBodyBytes: 0,
        responseBodyBytes: responseBody.count,
        responseBody: responseBody,
        reason: reason,
        failure: failure,
        failureCode: failureCode
    )
}

struct FlowStoreTests {
    @Test func startedThenCompletedUpdatesSameRow() {
        var store = FlowStore()
        let id = UUID()
        #expect(store.apply(.started(makeFlow(id: id, status: nil))) == .inserted(id))
        #expect(store.record(id: id)?.isCompleted == false)
        #expect(store.apply(.completed(makeFlow(id: id, status: 201))) == .updated(id))
        #expect(store.count == 1)
        #expect(store.record(id: id)?.isCompleted == true)
        #expect(store.record(id: id)?.flow.response?.statusCode == 201)
        #expect(store.record(id: id)?.number == 1)
    }

    @Test func completedWithoutStartedInserts() {
        var store = FlowStore()
        let id = UUID()
        #expect(store.apply(.completed(makeFlow(id: id))) == .inserted(id))
        #expect(store.record(id: id)?.isCompleted == true)
    }

    @Test func lateStartedAfterCompletedIsIgnored() {
        var store = FlowStore()
        let id = UUID()
        store.apply(.completed(makeFlow(id: id, status: 200)))
        #expect(store.apply(.started(makeFlow(id: id, status: nil))) == .ignored)
        #expect(store.record(id: id)?.flow.response?.statusCode == 200)
    }

    @Test func ringBufferDropsOldestByCount() {
        var store = FlowStore(maxFlows: 3)
        let ids = (0..<5).map { _ in UUID() }
        for id in ids { store.apply(.completed(makeFlow(id: id))) }
        #expect(store.count == 3)
        #expect(store.records.map(\.id) == Array(ids.suffix(3)))
        #expect(store.evictedCount == 2)
        #expect(store.record(id: ids[0]) == nil)
        #expect(store.apply(.completed(makeFlow(id: ids[4], status: 500))) == .updated(ids[4]))
        #expect(store.record(id: ids[4])?.flow.response?.statusCode == 500)
    }

    @Test func ringBufferDropsOldestByBytes() {
        let ids = (0..<4).map { _ in UUID() }
        let flows = ids.map { makeFlow(id: $0, responseBody: Data(repeating: 1, count: 400)) }
        let perFlow = FlowRecord(number: 1, flow: flows[0], isCompleted: true).estimatedBytes
        #expect(perFlow > 400 + FlowRecord.recordOverhead)
        var store = FlowStore(maxFlows: 100, maxBytes: perFlow * 2 + perFlow / 2)
        for flow in flows {
            store.apply(.completed(flow))
        }
        #expect(store.count == 2)
        #expect(store.totalBytes == perFlow * 2)
        #expect(store.records.map(\.id) == Array(ids.suffix(2)))
        #expect(store.lastEvictedCount == 1)
    }

    @Test func estimateCountsHeadersStagesAndSearchText() {
        let small = FlowRecord(number: 1, flow: makeFlow(), isCompleted: true).estimatedBytes
        let headers = (0..<20).map { HTTPHeader(name: "X-Header-\($0)", value: String(repeating: "v", count: 100)) }
        let withHeaders = FlowRecord(number: 1, flow: makeFlow(requestHeaders: headers), isCompleted: true).estimatedBytes
        #expect(withHeaders - small > 20 * 100 * 2)
        let text = FlowRecord(number: 1, flow: makeFlow(responseHeaders: [HTTPHeader(name: "Content-Type", value: "text/plain")], responseBody: Data(String(repeating: "Ả", count: 4000).utf8)), isCompleted: true)
        #expect(text.estimatedBytes >= text.flow.responseBody.count + text.bodyText.utf8.count)
    }

    @MainActor @Test func footprintOverLimitTrimsButKeepsHalfTheBudget() {
        let model = WorkspaceModel()
        let perFlow = FlowRecord(number: 1, flow: makeFlow(responseBody: Data(repeating: 65, count: 10_000)), isCompleted: true).estimatedBytes
        model.store = FlowStore(maxFlows: 1000, maxBytes: perFlow * 100)
        model.memoryRelief = {}
        model.footprintHeadroom = 0
        model.processFootprint = { 0 }
        model.ingest((0..<90).map { _ in .completed(makeFlow(responseBody: Data(repeating: 65, count: 10_000))) })
        #expect(model.store.count == 90)
        model.processFootprint = { perFlow * 110 }
        model.ingest([.completed(makeFlow(responseBody: Data(repeating: 65, count: 10_000)))])
        #expect(model.store.count == 81)
        model.processFootprint = { perFlow * 10_000 }
        model.ingest([.completed(makeFlow(responseBody: Data(repeating: 65, count: 10_000)))])
        #expect(model.store.totalBytes >= model.store.maxBytes / 2)
        #expect(model.store.count == 50)
        #expect(model.visible.count == model.store.count)
    }

    @MainActor @Test func heavyEvictionTriggersMemoryRelief() {
        let model = WorkspaceModel()
        model.store = FlowStore(maxFlows: 100, maxBytes: 100 * 1024 * 1024)
        let counter = ReliefCounter()
        model.memoryRelief = { counter.increment() }
        model.ingest((0..<100).map { _ in .completed(makeFlow()) })
        #expect(counter.value == 0)
        model.ingest((0..<4).map { _ in .completed(makeFlow()) })
        #expect(counter.value == 0)
        model.ingest((0..<10).map { _ in .completed(makeFlow()) })
        #expect(counter.value == 1)
    }

    @Test func tenThousandFlowsStayWithinLimits() {
        var store = FlowStore(maxBytes: 512 * 1024)
        for _ in 0..<12_000 {
            store.apply(.completed(makeFlow(responseBody: Data(repeating: 7, count: 100))))
        }
        #expect(store.count <= FlowStore.defaultMaxFlows)
        #expect(store.totalBytes <= 512 * 1024)
        #expect(store.totalBytes == store.records.reduce(0) { $0 + $1.estimatedBytes })
    }

    @Test func blockedInsertDoesNotAddButUpdates() {
        var store = FlowStore()
        let id = UUID()
        store.apply(.started(makeFlow(id: id, status: nil)))
        #expect(store.apply(.completed(makeFlow()), allowInsert: false) == .ignored)
        #expect(store.apply(.completed(makeFlow(id: id)), allowInsert: false) == .updated(id))
        #expect(store.count == 1)
    }
}

final class ReliefCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
