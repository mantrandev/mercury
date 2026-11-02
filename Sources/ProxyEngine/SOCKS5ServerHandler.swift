import Darwin
import Foundation
import NIOCore
import NIOHTTP1
import os

final class SOCKS5ServerHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private static let logger = Logger(subsystem: "proxy_woman", category: "SOCKS5ServerHandler")

    private enum Stage {
        case greeting
        case request
        case handedOff
    }

    private var stage = Stage.greeting
    private var buffer = ByteBuffer()
    private let makeHandler: () -> HTTPProxyHandler
    private let handshakeTimeout: TimeAmount
    private var timer: Scheduled<Void>?

    init(handshakeTimeout: TimeAmount = .seconds(10), makeHandler: @escaping () -> HTTPProxyHandler) {
        self.handshakeTimeout = handshakeTimeout
        self.makeHandler = makeHandler
    }

    func handlerAdded(context: ChannelHandlerContext) {
        timer = context.eventLoop.assumeIsolated().scheduleTask(in: handshakeTimeout) {
            guard self.stage != .handedOff else { return }
            self.reject(context: context, reason: "handshake timed out")
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        timer?.cancel()
        timer = nil
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, channelEvent == .inputClosed, stage != .handedOff {
            reject(context: context, reason: "client closed before handshake finished")
            return
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        timer?.cancel()
        timer = nil
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        advance(context: context)
    }

    private func advance(context: ChannelHandlerContext) {
        switch stage {
        case .greeting:
            guard let header = buffer.getBytes(at: buffer.readerIndex, length: 2) else { return }
            guard header[0] == 0x05 else {
                reject(context: context, reason: "not SOCKS5")
                return
            }
            let count = Int(header[1])
            guard let methods = buffer.getBytes(at: buffer.readerIndex + 2, length: count) else { return }
            buffer.moveReaderIndex(forwardBy: 2 + count)
            guard methods.contains(0x00) else {
                context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: [0x05, 0xFF])), promise: nil)
                reject(context: context, reason: "no acceptable auth method")
                return
            }
            context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: [0x05, 0x00])), promise: nil)
            stage = .request
            advance(context: context)
        case .request:
            guard let header = buffer.getBytes(at: buffer.readerIndex, length: 5) else { return }
            let addressLength: Int
            switch header[3] {
            case 0x01: addressLength = 4
            case 0x04: addressLength = 16
            case 0x03: addressLength = 1 + Int(header[4])
            default:
                context.writeAndFlush(wrapOutboundOut(HTTPProxyHandler.socksReply(code: 0x08)), promise: nil)
                reject(context: context, reason: "bad address type")
                return
            }
            guard let request = buffer.readBytes(length: 4 + addressLength + 2) else { return }
            guard header[1] == 0x01 else {
                context.writeAndFlush(wrapOutboundOut(HTTPProxyHandler.socksReply(code: 0x07)), promise: nil)
                reject(context: context, reason: "only CONNECT is supported")
                return
            }
            let address = Array(request[4..<(4 + addressLength)])
            let port = Int(request[4 + addressLength]) << 8 | Int(request[5 + addressLength])
            let host: String
            switch header[3] {
            case 0x01:
                host = address.map(String.init).joined(separator: ".")
            case 0x04:
                host = Self.ipv6String(address)
            default:
                host = String(decoding: address.dropFirst(), as: UTF8.self)
            }
            stage = .handedOff
            timer?.cancel()
            timer = nil
            let authority = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
            let head = NIOHTTP1.HTTPRequestHead(version: .http1_1, method: .CONNECT, uri: authority, headers: HTTPHeaders([("host", authority)]))
            let handler = makeHandler()
            do {
                try context.pipeline.syncOperations.addHandler(handler)
                context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
                handler.beginSocksConnect(head)
            } catch {
                reject(context: context, reason: "\(error)")
            }
        case .handedOff:
            break
        }
    }

    private func reject(context: ChannelHandlerContext, reason: String) {
        Self.logger.notice("SOCKS5 rejected: \(reason, privacy: .public)")
        stage = .handedOff
        context.close(promise: nil)
    }

    private static func ipv6String(_ bytes: [UInt8]) -> String {
        var address = in6_addr()
        withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(AF_INET6, &address, &text, socklen_t(text.count))
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
