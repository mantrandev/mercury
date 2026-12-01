import Foundation

public enum OnboardingStepKind: String, CaseIterable, Identifiable, Sendable {
    case trustCA
    case systemProxy
    case firstRequest

    public var id: String { rawValue }
}

public enum OnboardingStepState: Equatable, Sendable {
    case done
    case current
    case pending
    case blocked(String)
}

public struct OnboardingStep: Identifiable, Equatable, Sendable {
    public var kind: OnboardingStepKind
    public var state: OnboardingStepState
    public var id: OnboardingStepKind { kind }
}

public struct OnboardingProgress: Equatable, Sendable {
    public static let hiddenKey = "mercury.onboarding.hidden"

    public var steps: [OnboardingStep]

    public init(trust: CATrustStatus, systemProxy: SystemProxyStatus, flowCount: Int) {
        let done: [OnboardingStepKind: Bool] = [
            .trustCA: trust == .trusted,
            .systemProxy: systemProxy == .on,
            .firstRequest: flowCount > 0,
        ]
        var foundCurrent = false
        steps = OnboardingStepKind.allCases.map { kind in
            if done[kind] == true { return OnboardingStep(kind: kind, state: .done) }
            if kind == .trustCA && trust == .unavailable {
                foundCurrent = true
                return OnboardingStep(kind: kind, state: .blocked("Không tìm thấy Root CA. Mở Cài đặt → Chứng chỉ để tạo lại."))
            }
            if case .overridden(let other) = systemProxy, kind == .systemProxy {
                foundCurrent = true
                return OnboardingStep(kind: kind, state: .blocked("System proxy đang trỏ về " + other + ". Bấm Lấy lại để trỏ về Mercury."))
            }
            if !foundCurrent {
                foundCurrent = true
                return OnboardingStep(kind: kind, state: .current)
            }
            return OnboardingStep(kind: kind, state: .pending)
        }
    }

    public var isComplete: Bool { steps.allSatisfy { $0.state == .done } }

    public var doneCount: Int { steps.filter { $0.state == .done }.count }

    public func state(_ kind: OnboardingStepKind) -> OnboardingStepState {
        steps.first { $0.kind == kind }?.state ?? .pending
    }

    public static func shouldShow(progress: OnboardingProgress, hidden: Bool, flowCount: Int) -> Bool {
        !hidden && !progress.isComplete && flowCount == 0
    }
}
