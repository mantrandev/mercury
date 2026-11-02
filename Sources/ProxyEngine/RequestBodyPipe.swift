import Domain
import Foundation
import NIOCore
import NIOHTTP1

final class BodyCapture {
    private(set) var data = Data()
    private(set) var total = 0
    let limit: Int

    init(limit: Int = Flow.maxStoredBodyBytes) {
        self.limit = limit
    }

    func append(_ buffer: ByteBuffer) {
        total += buffer.readableBytes
        if data.count < limit {
            data.append(contentsOf: buffer.readableBytesView.prefix(limit - data.count))
        }
    }

    var isComplete: Bool {
        total <= limit
    }
}

final class RequestBodyPipe {
    static let maxQueuedBytes = 1024 * 1024

    private enum Mode {
        case queueing
        case streaming(Channel)
        case buffering(limit: Int, completion: (ByteBuffer?) -> Void)
        case discarding
        case done
    }

    private var mode = Mode.queueing
    private var queued: [ByteBuffer] = []
    private var queuedBytes = 0
    private var buffer = ByteBuffer()
    private(set) var ended = false
    private var trailers: HTTPHeaders?
    let capture = BodyCapture()
    var pacer: BodyPacer?

    var shouldPauseReads: Bool {
        switch mode {
        case .queueing: queuedBytes > Self.maxQueuedBytes
        case .streaming(let channel): !channel.isWritable || pacer?.isBacklogged == true
        default: false
        }
    }

    var isReplayable: Bool {
        ended && capture.isComplete
    }

    func receive(body: ByteBuffer) {
        capture.append(body)
        switch mode {
        case .queueing:
            queued.append(body)
            queuedBytes += body.readableBytes
        case .streaming(let channel):
            emit(body, to: channel)
        case .buffering(let limit, let completion):
            if buffer.readableBytes + body.readableBytes > limit {
                mode = .discarding
                buffer.clear()
                completion(nil)
            } else {
                var chunk = body
                buffer.writeBuffer(&chunk)
            }
        case .discarding, .done:
            break
        }
    }

    func receiveEnd(trailers: HTTPHeaders? = nil) {
        ended = true
        self.trailers = trailers
        switch mode {
        case .streaming(let channel):
            mode = .done
            emitEnd(trailers, to: channel)
        case .buffering(_, let completion):
            mode = .done
            completion(buffer)
        default:
            break
        }
    }

    func attach(_ channel: Channel) {
        guard case .queueing = mode else { return }
        for part in queued {
            emit(part, to: channel, flush: false)
        }
        queued.removeAll()
        queuedBytes = 0
        if ended {
            mode = .done
            emitEnd(trailers, to: channel)
        } else {
            mode = .streaming(channel)
            channel.flush()
        }
    }

    func replay(into channel: Channel) {
        sendBuffered(capture.data.isEmpty ? nil : ByteBuffer(bytes: capture.data), to: channel)
    }

    func sendBuffered(_ body: ByteBuffer?, to channel: Channel) {
        if let body, body.readableBytes > 0 {
            emit(body, to: channel, flush: false)
        }
        emitEnd(nil, to: channel)
    }

    private func emit(_ body: ByteBuffer, to channel: Channel, flush: Bool = true) {
        guard let pacer else {
            if flush {
                channel.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(body)), promise: nil)
            } else {
                channel.write(HTTPClientRequestPart.body(.byteBuffer(body)), promise: nil)
            }
            return
        }
        var remaining = body
        while let slice = remaining.readSlice(length: min(BodyPacer.sliceBytes, remaining.readableBytes)), slice.readableBytes > 0 {
            pacer.schedule(bytes: slice.readableBytes) {
                channel.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(slice)), promise: nil)
            }
        }
    }

    private func emitEnd(_ trailers: HTTPHeaders?, to channel: Channel) {
        guard let pacer else {
            channel.writeAndFlush(HTTPClientRequestPart.end(trailers), promise: nil)
            return
        }
        pacer.schedule(bytes: 0) {
            channel.writeAndFlush(HTTPClientRequestPart.end(trailers), promise: nil)
        }
    }

    func bufferAll(limit: Int, completion: @escaping (ByteBuffer?) -> Void) {
        guard case .queueing = mode else {
            completion(nil)
            return
        }
        for var part in queued {
            buffer.writeBuffer(&part)
        }
        queued.removeAll()
        queuedBytes = 0
        if buffer.readableBytes > limit {
            mode = .discarding
            completion(nil)
        } else if ended {
            mode = .done
            completion(buffer)
        } else {
            mode = .buffering(limit: limit, completion: completion)
        }
    }

    func discard() {
        queued.removeAll()
        queuedBytes = 0
        buffer.clear()
        mode = ended ? .done : .discarding
    }
}
