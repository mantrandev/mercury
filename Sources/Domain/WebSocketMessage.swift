import Foundation

public enum WebSocketDirection: String, Sendable, Codable {
    case clientToServer
    case serverToClient
}

public enum WebSocketOpcode: String, Sendable, Codable {
    case text
    case binary
    case ping
    case pong
    case close
}

public struct WebSocketMessage: Identifiable, Sendable, Equatable, Codable {
    public var id: UUID
    public var direction: WebSocketDirection
    public var opcode: WebSocketOpcode
    public var payload: Data
    public var timestamp: Date
    public var size: Int

    public init(id: UUID = UUID(), direction: WebSocketDirection, opcode: WebSocketOpcode, payload: Data, timestamp: Date = Date(), size: Int? = nil) {
        self.id = id
        self.direction = direction
        self.opcode = opcode
        self.payload = payload
        self.timestamp = timestamp
        self.size = size ?? payload.count
    }
}
