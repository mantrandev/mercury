import Domain
import Foundation
import os

final class FlowSink: Sendable {
    private let continuation: AsyncStream<FlowEvent>.Continuation
    private let webSocket: AsyncStream<(flowID: UUID, message: WebSocketMessage)>.Continuation?
    private let suppressed = OSAllocatedUnfairLock(initialState: Set<UUID>())

    init(
        _ continuation: AsyncStream<FlowEvent>.Continuation,
        webSocket: AsyncStream<(flowID: UUID, message: WebSocketMessage)>.Continuation? = nil
    ) {
        self.continuation = continuation
        self.webSocket = webSocket
    }

    static let maxLivePayloadBytes = 16 * 1024

    func yieldWebSocket(flowID: UUID, message: WebSocketMessage) {
        guard !suppressed.withLock({ $0.contains(flowID) }) else { return }
        var live = message
        if live.payload.count > Self.maxLivePayloadBytes {
            live.payload = Data(Array(live.payload.prefix(Self.maxLivePayloadBytes)))
        }
        webSocket?.yield((flowID: flowID, message: live))
    }

    func suppress(_ flowID: UUID) {
        suppressed.withLock { _ = $0.insert(flowID) }
    }

    func yield(_ event: FlowEvent) {
        switch event {
        case .started(let flow):
            if suppressed.withLock({ $0.contains(flow.id) }) {
                return
            }
        case .completed(let flow):
            if suppressed.withLock({ $0.remove(flow.id) }) != nil {
                return
            }
        }
        continuation.yield(event)
    }
}
