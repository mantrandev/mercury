import NIOCore

extension EventLoopFuture where Value: Sendable {
    func checkedValue() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            whenComplete { continuation.resume(with: $0) }
        }
    }
}
