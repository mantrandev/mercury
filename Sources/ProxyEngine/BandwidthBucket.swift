import Domain
import Foundation
import NIOCore
import os

final class BandwidthBucket: Sendable {
    let bytesPerSecond: Double
    private let nextFree = OSAllocatedUnfairLock(initialState: NIODeadline.uptimeNanoseconds(0))

    init(bytesPerSecond: Double) {
        self.bytesPerSecond = bytesPerSecond
    }

    func reserve(_ bytes: Int, now: NIODeadline = .now()) -> NIODeadline {
        let transmit = TimeAmount.nanoseconds(Int64(Double(bytes) / bytesPerSecond * 1_000_000_000))
        return nextFree.withLock { next in
            next = max(next, now) + transmit
            return next
        }
    }
}

final class BandwidthBuckets: Sendable {
    private let buckets = OSAllocatedUnfairLock(initialState: [String: BandwidthBucket]())

    func bucket(for profile: NetworkProfile, upload: Bool) -> BandwidthBucket? {
        guard let kbps = upload ? profile.uploadKbps : profile.downloadKbps else { return nil }
        let key = "\(upload ? "up" : "down")|\(kbps)|\(profile.latencyMs)|\(profile.packetLossPercent)|\(profile.name)"
        return buckets.withLock { buckets in
            if let existing = buckets[key] {
                return existing
            }
            let created = BandwidthBucket(bytesPerSecond: Double(max(kbps, 1)) * 1000 / 8)
            buckets[key] = created
            return created
        }
    }
}

final class BodyPacer {
    static let sliceBytes = 16 * 1024
    static let maxQueuedBytes = 256 * 1024

    private let bucket: BandwidthBucket?
    private let latency: TimeAmount
    private let lossPercent: Double
    private let eventLoop: EventLoop
    private var lastDelivery = NIODeadline.uptimeNanoseconds(0)
    private var pending: [(deadline: NIODeadline, bytes: Int, work: () -> Void)] = []
    private var queuedBytes = 0
    private var scheduled: Scheduled<Void>?
    private var latencyApplied = false
    var onDrain: (() -> Void)?

    init(profile: NetworkProfile, bucket: BandwidthBucket?, applyLatency: Bool, eventLoop: EventLoop) {
        self.bucket = bucket
        latency = applyLatency ? .milliseconds(Int64(max(profile.latencyMs, 0))) : .zero
        lossPercent = min(max(profile.packetLossPercent, 0), 100)
        self.eventLoop = eventLoop
    }

    var isBlackhole: Bool {
        lossPercent >= 100
    }

    var isBacklogged: Bool {
        queuedBytes > Self.maxQueuedBytes
    }

    func schedule(bytes: Int, _ work: @escaping () -> Void) {
        guard !isBlackhole else { return }
        let now = NIODeadline.now()
        var deadline = bucket?.reserve(bytes, now: now) ?? now
        deadline = deadline + latency
        if lossPercent > 0, bytes > 0, Double.random(in: 0..<100) < lossPercent {
            deadline = deadline + max(.milliseconds(200), latency * 2)
        }
        deadline = max(deadline, lastDelivery)
        lastDelivery = deadline
        if pending.isEmpty, deadline <= now {
            work()
            return
        }
        pending.append((deadline, bytes, work))
        queuedBytes += bytes
        arm()
    }

    func cancel() {
        scheduled?.cancel()
        scheduled = nil
        pending.removeAll()
        queuedBytes = 0
    }

    private func arm() {
        guard scheduled == nil, let first = pending.first else { return }
        scheduled = eventLoop.assumeIsolated().scheduleTask(deadline: first.deadline) {
            self.scheduled = nil
            self.fire()
        }
    }

    private func fire() {
        let now = NIODeadline.now()
        let wasBacklogged = isBacklogged
        while let first = pending.first, first.deadline <= now {
            pending.removeFirst()
            queuedBytes -= first.bytes
            first.work()
        }
        if wasBacklogged, !isBacklogged {
            onDrain?()
        }
        arm()
    }
}
