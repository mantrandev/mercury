import Foundation

public struct BreakpointRule: Identifiable, Sendable, Equatable, Codable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var matcher: RuleMatcher
    public var onRequest: Bool
    public var onResponse: Bool

    public init(id: UUID = UUID(), name: String, isEnabled: Bool = true, matcher: RuleMatcher, onRequest: Bool = true, onResponse: Bool = false) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.matcher = matcher
        self.onRequest = onRequest
        self.onResponse = onResponse
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        matcher = try container.decode(RuleMatcher.self, forKey: .matcher)
        onRequest = try container.decodeIfPresent(Bool.self, forKey: .onRequest) ?? true
        onResponse = try container.decodeIfPresent(Bool.self, forKey: .onResponse) ?? false
    }
}

public enum BreakpointPhase: String, Sendable, Codable {
    case request
    case response
}

public struct BreakpointHit: Identifiable, Sendable, Equatable {
    public var id: UUID
    public var flowID: UUID
    public var ruleID: UUID
    public var ruleName: String
    public var phase: BreakpointPhase
    public var request: HTTPRequestHead
    public var requestBody: Data
    public var response: HTTPResponseHead?
    public var responseBody: Data?

    public init(
        id: UUID = UUID(),
        flowID: UUID,
        ruleID: UUID,
        ruleName: String,
        phase: BreakpointPhase,
        request: HTTPRequestHead,
        requestBody: Data,
        response: HTTPResponseHead? = nil,
        responseBody: Data? = nil
    ) {
        self.id = id
        self.flowID = flowID
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.phase = phase
        self.request = request
        self.requestBody = requestBody
        self.response = response
        self.responseBody = responseBody
    }
}

public struct BreakpointEdit: Sendable, Equatable {
    public var method: String?
    public var url: URL?
    public var statusCode: Int?
    public var headers: [HTTPHeader]?
    public var body: Data?

    public init(method: String? = nil, url: URL? = nil, statusCode: Int? = nil, headers: [HTTPHeader]? = nil, body: Data? = nil) {
        self.method = method
        self.url = url
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public enum BreakpointDecision: Sendable, Equatable {
    case resume(BreakpointEdit)
    case abort
    case continueUnchanged
}
