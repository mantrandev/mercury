import Foundation

public enum FlowEvent: Sendable, Equatable {
    case started(Flow)
    case completed(Flow)
}
