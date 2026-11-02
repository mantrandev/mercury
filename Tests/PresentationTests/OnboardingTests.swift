import Domain
import Foundation
import Testing
@testable import Presentation

@MainActor
struct OnboardingTests {
    @Test func stepsAdvanceInOrder() {
        let fresh = OnboardingProgress(trust: .notTrusted, systemProxy: .off, flowCount: 0)
        #expect(fresh.steps.map(\.state) == [.current, .pending, .pending])
        #expect(!fresh.isComplete)
        #expect(OnboardingProgress.shouldShow(progress: fresh, hidden: false, flowCount: 0))

        let trusted = OnboardingProgress(trust: .trusted, systemProxy: .off, flowCount: 0)
        #expect(trusted.steps.map(\.state) == [.done, .current, .pending])

        let skippedCA = OnboardingProgress(trust: .notTrusted, systemProxy: .on, flowCount: 0)
        #expect(skippedCA.steps.map(\.state) == [.current, .done, .pending])

        let complete = OnboardingProgress(trust: .trusted, systemProxy: .on, flowCount: 3)
        #expect(complete.isComplete)
        #expect(complete.doneCount == 3)
        #expect(!OnboardingProgress.shouldShow(progress: complete, hidden: false, flowCount: 3))
    }

    @Test func blockedStatesAndVisibility() {
        let missing = OnboardingProgress(trust: .unavailable, systemProxy: .overridden("10.0.0.2:3128"), flowCount: 0)
        guard case .blocked = missing.state(.trustCA), case .blocked(let message) = missing.state(.systemProxy) else {
            Issue.record("expected blocked")
            return
        }
        #expect(message.contains("10.0.0.2:3128"))
        #expect(missing.state(.firstRequest) == .pending)
        let partial = OnboardingProgress(trust: .notTrusted, systemProxy: .off, flowCount: 0)
        #expect(!OnboardingProgress.shouldShow(progress: partial, hidden: true, flowCount: 0))
        #expect(!OnboardingProgress.shouldShow(progress: partial, hidden: false, flowCount: 5))
    }

    @Test func liveModelStatusDrivesProgressWithoutRealWrites() async {
        let fake = FakeSystemProxy(state: SystemProxyState(services: [ServiceProxyState(service: "Wi-Fi", http: .disabled, https: .disabled, bypass: [])]))
        let store = PreviousProxyStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-onboard-\(UUID().uuidString)/previous-proxy.json"))
        let trust = TrustFlag()
        let systemProxy = SystemProxyModel(
            controller: fake, store: store, host: "127.0.0.1", port: 9091,
            trust: CATrustActions(isTrusted: { trust.value }, trust: { trust.value = true }, untrust: { trust.value = false }),
            pollInterval: .seconds(60)
        )
        await systemProxy.onLaunch()
        func progress() -> OnboardingProgress { OnboardingProgress(trust: systemProxy.trustStatus, systemProxy: systemProxy.status, flowCount: 0) }
        #expect(progress().steps.map(\.state) == [.current, .pending, .pending])
        await systemProxy.trustCA()
        #expect(progress().state(.trustCA) == .done)
        await systemProxy.enable()
        #expect(progress().steps.map(\.state) == [.done, .done, .current])
        #expect(OnboardingProgress(trust: systemProxy.trustStatus, systemProxy: systemProxy.status, flowCount: 1).isComplete)
        _ = await systemProxy.disable()
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }
}

final class TrustFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}
