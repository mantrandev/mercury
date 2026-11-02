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

    var shouldPauseReads: Bool {
        switch mode {
        case .queueing: queuedBytes > Self.maxQueuedBytes
        case .streaming(let channel): !channel.isWritable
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
            channel.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(body)), promise: nil)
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
            channel.writeAndFlush(HTTPClientRequestPart.end(trailers), promise: nil)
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
            channel.write(HTTPClientRequestPart.body(.byteBuffer(part)), promise: nil)
        }
        queued.removeAll()
        queuedBytes = 0
        if ended {
            mode = .done
            channel.writeAndFlush(HTTPClientRequestPart.end(trailers), promise: nil)
        } else {
            mode = .streaming(channel)
            channel.flush()
        }
    }

    func replay(into channel: Channel) {
        if !capture.data.isEmpty {
            channel.write(HTTPClientRequestPart.body(.byteBuffer(ByteBuffer(bytes: capture.data))), promise: nil)
        }
        channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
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
