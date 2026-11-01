import Foundation

public enum PipelineStageKind: String, Sendable, CaseIterable {
    case accept
    case detectProtocol
    case connect
    case readSNI
    case sslDecision
    case tlsIntercept
    case tunnel
    case interceptors
    case upstream
    case record
}

public enum StageOutcome: String, Sendable {
    case passed
    case skipped
    case failed
}

public struct PipelineStage: Sendable, Equatable {
    public var kind: PipelineStageKind
    public var outcome: StageOutcome
    public var detail: String?
    public var duration: Duration?

    public init(kind: PipelineStageKind, outcome: StageOutcome, detail: String? = nil, duration: Duration? = nil) {
        self.kind = kind
        self.outcome = outcome
        self.detail = detail
        self.duration = duration
    }
}
