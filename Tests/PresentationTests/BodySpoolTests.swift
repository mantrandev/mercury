import Domain
import Foundation
import Persistence
import Testing
@testable import Presentation

@MainActor
struct BodySpoolTests {
    private func tempRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "pw-spool-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func bigFlow(_ fill: UInt8, size: Int = 100 * 1024, request: Int = 0) -> Flow {
        Flow(
            request: HTTPRequestHead(method: "POST", url: URL(string: "https://api.acme.dev/upload")!, headers: [HTTPHeader(name: "Content-Type", value: "application/octet-stream")]),
            response: HTTPResponseHead(statusCode: 200, headers: [HTTPHeader(name: "Content-Type", value: "application/json")]),
            startedAt: Date(), duration: .milliseconds(5), requestBodyBytes: request, responseBodyBytes: size,
            requestBody: Data(repeating: fill, count: request), responseBody: Data(repeating: fill, count: size), reason: .decrypted
        )
    }

    private func files(_ directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    private func settle(_ model: WorkspaceModel, _ spool: BodySpool) async {
        await spool.flush()
        for _ in 0..<20 { await Task.yield() }
        model.applySpoolResults()
        await spool.flush()
    }

    @Test func largeBodiesAreSpooledMappedAndReadable() async throws {
        let root = tempRoot()
        let spool = BodySpool(directory: root)
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.spool = spool
        let big = bigFlow(7, request: 70 * 1024)
        let small = bigFlow(9, size: 1024)
        model.ingest([.completed(big), .completed(small)])
        let before = try #require(model.store.record(id: big.id))
        #expect(!before.isSpooled)
        #expect(before.responseBody.count == 100 * 1024)
        await settle(model, spool)
        let record = try #require(model.store.record(id: big.id))
        #expect(record.isSpooled)
        #expect(record.flow.responseBody.isEmpty)
        #expect(record.flow.requestBody.isEmpty)
        #expect(record.responseBody == Data(repeating: 7, count: 100 * 1024))
        #expect(record.requestBody == Data(repeating: 7, count: 70 * 1024))
        #expect(record.fullFlow.responseBody == Data(repeating: 7, count: 100 * 1024))
        #expect(record.flow.responseBodyBytes == 100 * 1024)
        #expect(record.estimatedBytes < 20 * 1024)
        #expect(model.store.spoolBytes == 170 * 1024)
        #expect(files(root) == [big.id.uuidString + "-req", big.id.uuidString + "-res"])
        #expect(model.store.record(id: small.id)?.isSpooled == false)
        #expect(model.visible.first { $0.id == big.id }?.isSpooled == true)
        let item = try #require(model.sessionItems(.all).first { $0.flow.id == big.id })
        #expect(item.flow.responseBody.count == 100 * 1024)
        let har = try HARCodec.encode(model.sessionItems(.all).map { HARItem(flow: $0.flow, responseContent: $0.decodedResponse) })
        let decoded = try HARCodec.decode(har)
        #expect(decoded.first { $0.flow.id == big.id }?.flow.responseBody == Data(repeating: 7, count: 100 * 1024))
        try? FileManager.default.removeItem(at: root)
    }

    @Test func evictionUpdateAndClearDeleteFiles() async throws {
        let root = tempRoot()
        let spool = BodySpool(directory: root)
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.store = FlowStore(maxFlows: 3)
        model.spool = spool
        let flows = (0..<3).map { bigFlow(UInt8($0)) }
        model.ingest(flows.map { .completed($0) })
        await settle(model, spool)
        #expect(files(root).count == 3)
        model.ingest([.completed(bigFlow(9))])
        await settle(model, spool)
        #expect(model.store.count == 3)
        #expect(!files(root).contains(flows[0].id.uuidString + "-res"))
        #expect(files(root).count == 3)
        model.clearSession()
        await spool.flush()
        #expect(files(root).isEmpty)
        try? FileManager.default.removeItem(at: root)
    }

    @Test func diskLimitEvictsOldestAndBudgetStaysSmall() async throws {
        let root = tempRoot()
        let spool = BodySpool(directory: root)
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.store = FlowStore(maxFlows: 100, maxBytes: 512 * 1024 * 1024, maxSpoolBytes: 250 * 1024)
        model.spool = spool
        let flows = (0..<4).map { bigFlow(UInt8($0)) }
        model.ingest(flows.map { .completed($0) })
        await settle(model, spool)
        #expect(model.store.spoolBytes <= 250 * 1024)
        #expect(model.store.count == 2)
        #expect(model.store.records.map(\.id) == Array(flows.suffix(2).map(\.id)))
        #expect(files(root).count == 2)
        try? FileManager.default.removeItem(at: root)
    }

    @Test func cleanRootEmptiesSpoolOnLaunch() throws {
        let root = tempRoot()
        let session = BodySpool.session(root: root)
        try Data("x".utf8).write(to: session.directory.appending(path: "stale-res"))
        #expect(!files(root).isEmpty)
        BodySpool.cleanRoot(root)
        #expect(files(root).isEmpty)
        try? FileManager.default.removeItem(at: root)
    }

    @Test func largeWebSocketPayloadsAreSpooled() async throws {
        let root = tempRoot()
        let spool = BodySpool(directory: root)
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.spool = spool
        let big = WebSocketMessage(direction: .serverToClient, opcode: .binary, payload: Data(repeating: 3, count: 80 * 1024))
        let small = WebSocketMessage(direction: .clientToServer, opcode: .text, payload: Data("hi".utf8))
        let flow = Flow(
            request: HTTPRequestHead(method: "GET", url: URL(string: "wss://chat.acme.dev/ws")!, headers: [HTTPHeader(name: "Upgrade", value: "websocket")]),
            response: HTTPResponseHead(statusCode: 101, headers: []),
            startedAt: Date(), duration: .seconds(1), requestBodyBytes: 0, responseBodyBytes: 0, reason: .decrypted, webSocketMessages: [small, big]
        )
        model.ingest([.completed(flow)])
        await settle(model, spool)
        let record = try #require(model.store.record(id: flow.id))
        #expect(record.isSpooled)
        #expect(model.messages(for: flow.id).first { $0.id == big.id }?.payload == Data(repeating: 3, count: 80 * 1024))
        #expect(files(root) == [flow.id.uuidString + "-ws-" + big.id.uuidString])
        try? FileManager.default.removeItem(at: root)
    }
}
