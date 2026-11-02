import Foundation

public struct ScriptRule: Identifiable, Sendable, Equatable, Codable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var matcher: RuleMatcher
    public var source: String

    public init(id: UUID = UUID(), name: String, isEnabled: Bool = true, matcher: RuleMatcher, source: String) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.matcher = matcher
        self.source = source
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Script"
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        matcher = try container.decode(RuleMatcher.self, forKey: .matcher)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
    }

    public var validationIssue: String? {
        matcher.validationIssue
    }
}

public struct ScriptDryRunResult: Sendable, Equatable {
    public var request: HTTPRequestHead
    public var requestBody: Data
    public var response: HTTPResponseHead?
    public var responseBody: Data?
    public var requestChanges: [String]
    public var responseChanges: [String]
    public var logs: [String]
    public var error: String?

    public init(
        request: HTTPRequestHead,
        requestBody: Data,
        response: HTTPResponseHead?,
        responseBody: Data?,
        requestChanges: [String] = [],
        responseChanges: [String] = [],
        logs: [String] = [],
        error: String? = nil
    ) {
        self.request = request
        self.requestBody = requestBody
        self.response = response
        self.responseBody = responseBody
        self.requestChanges = requestChanges
        self.responseChanges = responseChanges
        self.logs = logs
        self.error = error
    }
}
