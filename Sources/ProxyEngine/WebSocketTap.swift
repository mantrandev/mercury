import Domain
import Foundation
import NIOCore
import os

final class WebSocketTap {
    static let maxStoredMessages = 1000
    static let maxStoredBytes = 10 * 1024 * 1024
    static let maxCapturedMessageBytes = 1024 * 1024

    private struct FrameReader {
        struct Frame {
            let fin: Bool
            let opcode: UInt8
            let payload: Data
            let size: Int
        }

        private struct Pending {
            let fin: Bool
            let opcode: UInt8
            let mask: [UInt8]?
            let length: Int
            var received = 0
            var payload = Data()
        }

        private var header = ByteBuffer()
        private var pending: Pending?

        mutating func feed(_ input: ByteBuffer, capture: Int, onFrame: (Frame) -> Void) {
            var bytes = input
            while bytes.readableBytes > 0 || (pending != nil && pending!.length == pending!.received) {
                if pending == nil {
                    var chunk = bytes
                    header.writeBuffer(&chunk)
                    bytes.moveReaderIndex(to: bytes.writerIndex)
                    guard let parsed = parseHeader() else { return }
                    pending = parsed
                    bytes = header
                    header = ByteBuffer()
                }
                guard var frame = pending else { return }
                let take = min(frame.length - frame.received, bytes.readableBytes)
                if take > 0, let slice = bytes.readBytes(length: take) {
                    let room = max(0, capture - frame.payload.count)
                    if room > 0 {
                        var kept = Array(slice.prefix(room))
                        if let mask = frame.mask {
                            for index in kept.indices {
                                kept[index] ^= mask[(frame.received + index) % 4]
                            }
                        }
                        frame.payload.append(contentsOf: kept)
                    }
                    frame.received += take
                }
                if frame.received == frame.length {
                    pending = nil
                    onFrame(Frame(fin: frame.fin, opcode: frame.opcode, payload: frame.payload, size: frame.length))
                } else {
                    pending = frame
                    return
                }
            }
        }

        private mutating func parseHeader() -> Pending? {
            guard let first = header.getInteger(at: header.readerIndex, as: UInt8.self),
                  let second = header.getInteger(at: header.readerIndex + 1, as: UInt8.self)
            else { return nil }
            var offset = 2
            var length = Int(second & 0x7F)
            if length == 126 {
                guard let extended = header.getInteger(at: header.readerIndex + offset, as: UInt16.self) else { return nil }
                length = Int(extended)
                offset += 2
            } else if length == 127 {
                guard let extended = header.getInteger(at: header.readerIndex + offset, as: UInt64.self) else { return nil }
                length = Int(clamping: extended)
                offset += 8
            }
            var mask: [UInt8]?
            if second & 0x80 != 0 {
                guard let key = header.getBytes(at: header.readerIndex + offset, length: 4) else { return nil }
                mask = key
                offset += 4
            }
            header.moveReaderIndex(forwardBy: offset)
            return Pending(fin: first & 0x80 != 0, opcode: first & 0x0F, mask: mask, length: length)
        }
    }

    private var readers: [Bool: FrameReader] = [true: FrameReader(), false: FrameReader()]
    private var partial: [Bool: (opcode: Domain.WebSocketOpcode, data: Data, size: Int)] = [:]
    private var storedBytes = 0
    private(set) var stored: [WebSocketMessage] = []
    private let onMessage: (WebSocketMessage) -> Void

    init(onMessage: @escaping (WebSocketMessage) -> Void) {
        self.onMessage = onMessage
    }

    func feed(_ buffer: ByteBuffer, fromClient: Bool) {
        var frames: [FrameReader.Frame] = []
        readers[fromClient]?.feed(buffer, capture: Self.maxCapturedMessageBytes) { frames.append($0) }
        frames.forEach { handle($0, fromClient: fromClient) }
    }

    private func handle(_ frame: FrameReader.Frame, fromClient: Bool) {
        switch frame.opcode {
        case 0x1, 0x2:
            let opcode: Domain.WebSocketOpcode = frame.opcode == 0x1 ? .text : .binary
            if frame.fin {
                emit(opcode, frame.payload, size: frame.size, fromClient: fromClient)
            } else {
                partial[fromClient] = (opcode, frame.payload, frame.size)
            }
        case 0x0:
            guard var pending = partial[fromClient] else { return }
            let room = max(0, Self.maxCapturedMessageBytes - pending.data.count)
            pending.data.append(frame.payload.prefix(room))
            pending.size += frame.size
            if frame.fin {
                partial[fromClient] = nil
                emit(pending.opcode, pending.data, size: pending.size, fromClient: fromClient)
            } else {
                partial[fromClient] = pending
            }
        case 0x9:
            emit(.ping, frame.payload, size: frame.size, fromClient: fromClient)
        case 0xA:
            emit(.pong, frame.payload, size: frame.size, fromClient: fromClient)
        case 0x8:
            emit(.close, frame.payload, size: frame.size, fromClient: fromClient)
        default:
            break
        }
    }

    private func emit(_ opcode: Domain.WebSocketOpcode, _ data: Data, size: Int, fromClient: Bool) {
        let message = WebSocketMessage(direction: fromClient ? .clientToServer : .serverToClient, opcode: opcode, payload: data, size: size)
        onMessage(message)
        if stored.count < Self.maxStoredMessages, storedBytes + data.count <= Self.maxStoredBytes {
            stored.append(message)
            storedBytes += data.count
        }
    }
}
