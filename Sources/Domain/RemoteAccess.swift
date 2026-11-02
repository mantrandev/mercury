import Foundation

public struct RemoteAccessSettings: Sendable, Equatable, Codable {
    public var isEnabled: Bool
    public var allowedClients: [String]
    public var requireApproval: Bool

    public init(isEnabled: Bool = false, allowedClients: [String] = [], requireApproval: Bool = true) {
        self.isEnabled = isEnabled
        self.allowedClients = allowedClients
        self.requireApproval = requireApproval
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        allowedClients = try container.decodeIfPresent([String].self, forKey: .allowedClients) ?? []
        requireApproval = try container.decodeIfPresent(Bool.self, forKey: .requireApproval) ?? true
    }
}

public struct RemoteAccessRequest: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var ip: String
    public var requestedAt: Date

    public init(id: UUID = UUID(), ip: String, requestedAt: Date = Date()) {
        self.id = id
        self.ip = ip
        self.requestedAt = requestedAt
    }
}
