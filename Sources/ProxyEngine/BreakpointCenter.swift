import Domain
import Foundation
import NIOCore
import os

final class BreakpointCenter: Sendable {
    enum Outcome: Sendable {
        case decided(BreakpointDecision)
        case timedOut
        case cancelled
    }

    private static let logger = Logger(subsystem: "proxy_woman", category: "BreakpointCenter")

    let hits: AsyncStream<BreakpointHit>
    private let continuation: AsyncStream<BreakpointHit>.Continuation
    private let pending = OSAllocatedUnfairLock(initialState: [UUID: EventLoopPromise<Outcome>]())

    init() {
        (hits, continuation) = AsyncStream.makeStream(of: BreakpointHit.self, bufferingPolicy: .bufferingNewest(256))
    }

    func pause(_ hit: BreakpointHit, on eventLoop: EventLoop, timeout: TimeAmount) -> EventLoopFuture<Outcome> {
        let promise = eventLoop.makePromise(of: Outcome.self)
        pending.withLock { $0[hit.id] = promise }
        let timer = eventLoop.scheduleTask(in: timeout) {
            self.finish(hit.id, .timedOut)
        }
        promise.futureResult.whenComplete { _ in timer.cancel() }
        Self.logger.notice("breakpoint \(hit.ruleName, privacy: .public) paused \(hit.phase.rawValue, privacy: .public) of \(hit.request.rawURL ?? hit.request.url.absoluteString, privacy: .public)")
        continuation.yield(hit)
        return promise.futureResult
    }

    func resolve(_ id: UUID, _ decision: BreakpointDecision) {
        finish(id, .decided(decision))
    }

    func cancel(_ id: UUID) {
        finish(id, .cancelled)
    }

    func cancelAll() {
        let all = pending.withLock { pending in
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        all.forEach { $0.succeed(.cancelled) }
    }

    private func finish(_ id: UUID, _ outcome: Outcome) {
        pending.withLock { $0.removeValue(forKey: id) }?.succeed(outcome)
    }
}
