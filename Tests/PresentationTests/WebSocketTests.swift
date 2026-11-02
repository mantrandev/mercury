import Domain
import Foundation
import Persistence
import Testing
@testable import Presentation

@MainActor
struct WebSocketUITests {
    private func wsFlow(id: UUID = UUID(), messages: [WebSocketMessage] = []) -> Flow {
        var flow = makeFlow(id: id, url: "https://ws.acme.dev/live", status: 101, requestHeaders: [HTTPHeader(name: "Upgrade", value: "websocket")], reason: .decrypted)
        flow.webSocketMessages = messages
        return flow
    }

    private func message(_ text: String, _ direction: WebSocketDirection, at offset: TimeInterval = 0) -> WebSocketMessage {
        WebSocketMessage(direction: direction, opcode: .text, payload: Data(text.utf8), timestamp: Date(timeIntervalSince1970: 1000 + offset))
    }

    @Test func streamMessagesAttachToTheRightFlow() async throws {
        let log = FactoryLog()
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        model.start(patterns: [], host: "127.0.0.1", port: 9091) { patterns in
            let server = FakeProxyServer()
            log.calls.append((patterns, server))
            return server
        }
        for _ in 0..<200 where log.calls.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let server = log.calls[0].server
        let first = wsFlow()
        let second = wsFlow()
        model.ingest([.started(first), .started(second)])
        #expect(model.store.records.allSatisfy { $0.isWebSocket })
        #expect(PWSemantic.status(model.store.records[0]).label == "WS 101")
        server.webSocketContinuation.yield((first.id, message("a", .clientToServer)))
        server.webSocketContinuation.yield((second.id, message("b", .serverToClient)))
        server.webSocketContinuation.yield((first.id, message("c", .serverToClient, at: 1)))
        for _ in 0..<200 where (model.liveMessages[first.id]?.count ?? 0) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.messages(for: first.id).map { String(decoding: $0.payload, as: UTF8.self) } == ["a", "c"])
        #expect(model.messages(for: second.id).map { String(decoding: $0.payload, as: UTF8.self) } == ["b"])
    }

    @Test func liveAndStoredMessagesMergeWithoutDuplicatesAndRespectLimit() {
        let model = WorkspaceModel()
        let shared = message("x", .clientToServer)
        let id = UUID()
        model.ingest([.completed(wsFlow(id: id, messages: [shared, message("y", .serverToClient, at: 2)]))])
        model.appendMessages([(id, shared), (id, message("z", .serverToClient, at: 3))])
        #expect(model.messages(for: id).map { String(decoding: $0.payload, as: UTF8.self) } == ["x", "y", "z"])
        model.webSocketLimit = 3
        model.appendMessages((0..<5).map { (id, message("n\($0)", .serverToClient, at: Double(10 + $0))) })
        #expect(model.liveMessages[id]?.count == 3)
        #expect(model.messages(for: id).count == 3)
    }

    @Test func filterByTextAndDirection() {
        let messages = [
            message("{\"op\":\"subscribe\"}", .clientToServer),
            message("{\"price\":101}", .serverToClient),
            message("{\"price\":102}", .serverToClient),
            WebSocketMessage(direction: .serverToClient, opcode: .binary, payload: Data([0xde, 0xad])),
        ]
        #expect(WebSocketFilter.apply(messages, text: "", direction: .all).count == 4)
        #expect(WebSocketFilter.apply(messages, text: "", direction: .sent).count == 1)
        #expect(WebSocketFilter.apply(messages, text: "PRICE", direction: .received).count == 2)
        #expect(WebSocketFilter.apply(messages, text: "price", direction: .sent).isEmpty)
        #expect(WebSocketFilter.apply(messages, text: "de ad", direction: .all).count == 1)
        #expect(WebSocketFilter.preview(messages[3]) == "de ad")
    }

    @Test func wsChipAndHARExportIncludeMessages() throws {
        let model = WorkspaceModel()
        model.archiver = SessionArchiver(
            encode: { try HARCodec.encode($0.map { HARItem(flow: $0.flow) }) },
            decode: { try HARCodec.decode($0).map { SessionItem(flow: $0.flow) } }
        )
        let id = UUID()
        model.ingest([.started(wsFlow(id: id)), .completed(makeFlow(url: "https://api.acme.dev/x", reason: .decrypted))])
        model.appendMessages([(id, message("hello", .clientToServer)), (id, message("world", .serverToClient, at: 1))])
        model.filter.scheme = .websocket
        #expect(model.visible.map(\.id) == [id])
        model.filter.clear()
        let data = try model.exportData(.all)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("_webSocketMessages"))
        let back = try HARCodec.decode(data).first { $0.flow.id == id }
        #expect(back?.flow.webSocketMessages.map { String(decoding: $0.payload, as: UTF8.self) } == ["hello", "world"])
    }
}
