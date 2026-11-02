import Domain
import Foundation
import NIOCore
import os

final class ThrottleHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = Any

    static let sliceBytes = 4096
    static let maxQueuedBytes = 256 * 1024

    private static let logger = Logger(subsystem: "proxy_woman", category: "ThrottleHandler")

    let profileName: String
    private let bytesPerSecond: Double?
    private let latency: TimeAmount
    private let lossPercent: Double
    private var nextFree = NIODeadline.now()
    private var lastDelivery = NIODeadline.now()
    private var queuedBytes = 0
    private var gated = false
    private var pendingRead = false
    private var blackhole = false
    private let closeOnInputClosed: Bool

    init(profile: NetworkProfile, upload: Bool, closeOnInputClosed: Bool = false) {
        self.closeOnInputClosed = closeOnInputClosed
        profileName = profile.name
        let kbps = upload ? profile.uploadKbps : profile.downloadKbps
        bytesPerSecond = kbps.map { Double(max($0, 1)) * 1000 / 8 }
        latency = upload ? .zero : .milliseconds(Int64(max(profile.latencyMs, 0)))
        lossPercent = min(max(profile.packetLossPercent, 0), 100)
        blackhole = lossPercent >= 100
    }

    func read(context: ChannelHandlerContext) {
        if gated || blackhole || queuedBytes > Self.maxQueuedBytes {
            pendingRead = true
        } else {
            context.read()
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        if blackhole {
            return
        }
        let now = NIODeadline.now()
        while let slice = buffer.readSlice(length: min(Self.sliceBytes, buffer.readableBytes)), slice.readableBytes > 0 {
            var transmit = TimeAmount.zero
            if let bytesPerSecond {
                transmit = .nanoseconds(Int64(Double(slice.readableBytes) / bytesPerSecond * 1_000_000_000))
            }
            nextFree = max(nextFree, now) + transmit
            var deliverAt = max(nextFree + latency, lastDelivery)
            if lossPercent > 0, Double.random(in: 0..<100) < lossPercent {
                deliverAt = deliverAt + max(.milliseconds(200), latency * 2)
            }
            lastDelivery = deliverAt
            queuedBytes += slice.readableBytes
            schedule(at: deliverAt, context: context) {
                self.queuedBytes -= slice.readableBytes
                context.fireChannelRead(self.wrapInboundOut(slice))
                context.fireChannelReadComplete()
                self.resumeIfPossible(context: context)
            }
        }
        if nextFree > now + .milliseconds(10) {
            gated = true
            schedule(at: nextFree, context: context) {
                self.gated = false
                self.resumeIfPossible(context: context)
            }
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        if bytesPerSecond == nil && latency == .zero && lossPercent == 0 {
            context.fireChannelReadComplete()
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        schedule(at: lastDelivery, context: context) {
            if self.closeOnInputClosed, let channelEvent = event as? ChannelEvent, channelEvent == .inputClosed {
                context.close(promise: nil)
            } else {
                context.fireUserInboundEventTriggered(event)
            }
        }
    }

    private func resumeIfPossible(context: ChannelHandlerContext) {
        guard pendingRead, !gated, !blackhole, queuedBytes <= Self.maxQueuedBytes else { return }
        pendingRead = false
        context.read()
    }

    private func schedule(at deadline: NIODeadline, context: ChannelHandlerContext, _ work: @escaping () -> Void) {
        if deadline <= .now() {
            work()
        } else {
            context.eventLoop.assumeIsolated().scheduleTask(deadline: deadline) { work() }
        }
    }
}
