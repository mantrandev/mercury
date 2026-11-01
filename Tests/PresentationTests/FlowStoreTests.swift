import Domain
import Foundation
import Presentation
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
        var store = FlowStore(maxFlows: 100, maxBodyBytes: 1000)
        let ids = (0..<4).map { _ in UUID() }
        for id in ids {
            store.apply(.completed(makeFlow(id: id, responseBody: Data(repeating: 1, count: 400))))
        }
        #expect(store.count == 2)
        #expect(store.totalBodyBytes == 800)
        #expect(store.records.map(\.id) == Array(ids.suffix(2)))
    }

    @Test func tenThousandFlowsStayWithinLimits() {
        var store = FlowStore(maxBodyBytes: 512 * 1024)
        for _ in 0..<12_000 {
            store.apply(.completed(makeFlow(responseBody: Data(repeating: 7, count: 100))))
        }
        #expect(store.count <= FlowStore.defaultMaxFlows)
        #expect(store.totalBodyBytes <= 512 * 1024)
        #expect(store.totalBodyBytes == store.records.reduce(0) { $0 + $1.storedBodyBytes })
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
