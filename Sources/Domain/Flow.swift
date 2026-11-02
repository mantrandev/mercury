import Foundation

public struct Flow: Sendable, Identifiable, Equatable {
    public static let maxStoredBodyBytes = 10 * 1024 * 1024

    public let id: UUID
    public var connectionID: UUID
    public var request: HTTPRequestHead
    public var response: HTTPResponseHead?
    public var startedAt: Date
    public var duration: Duration
    public var requestBodyBytes: Int
    public var responseBodyBytes: Int
    public private(set) var requestBody: Data
    public private(set) var responseBody: Data
    public private(set) var bodyTruncated: Bool
    public var stages: [PipelineStage]
    public var reason: FlowReason
    public var failure: String?
    public var failureCode: String?
    public var client: ClientApp?
    public var appliedRules: [AppliedRule]
    public var webSocketMessages: [WebSocketMessage]
    public var scriptLogs: [String]

    public init(
        id: UUID = UUID(),
        connectionID: UUID = UUID(),
        request: HTTPRequestHead,
        response: HTTPResponseHead?,
        startedAt: Date,
        duration: Duration,
        requestBodyBytes: Int,
        responseBodyBytes: Int,
        requestBody: Data = Data(),
        responseBody: Data = Data(),
        bodyTruncated: Bool = false,
        stages: [PipelineStage] = [],
        reason: FlowReason,
        failure: String? = nil,
        failureCode: String? = nil,
        client: ClientApp? = nil,
        appliedRules: [AppliedRule] = [],
        webSocketMessages: [WebSocketMessage] = [],
        scriptLogs: [String] = []
    ) {
        let limit = Self.maxStoredBodyBytes
        self.id = id
        self.connectionID = connectionID
        self.request = request
        self.response = response
        self.startedAt = startedAt
        self.duration = duration
        self.requestBodyBytes = requestBodyBytes
        self.responseBodyBytes = responseBodyBytes
        self.requestBody = Data(requestBody.prefix(limit))
        self.responseBody = Data(responseBody.prefix(limit))
        self.bodyTruncated = bodyTruncated || requestBody.count > limit || responseBody.count > limit
        self.stages = stages
        self.reason = reason
        self.failure = failure
        self.failureCode = failureCode
        self.client = client
        self.appliedRules = appliedRules
        self.webSocketMessages = webSocketMessages
        self.scriptLogs = scriptLogs
    }

    public var durationMilliseconds: Int {
        let components = duration.components
        return Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }
}
