import os

final class ProxyLifecycle: Sendable {
    private let stopping = OSAllocatedUnfairLock(initialState: false)

    var isStopping: Bool {
        stopping.withLock { $0 }
    }

    func markStopping() {
        stopping.withLock { $0 = true }
    }
}
