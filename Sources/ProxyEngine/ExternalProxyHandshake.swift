import Domain
import Foundation
import NIOCore

struct ExternalProxyError: Error, CustomStringConvertible {
    enum Kind {
        case unreachable
        case authFailed
        case refused
    }

    let kind: Kind
    let detail: String

    var description: String {
        detail
    }
}

final class ExternalProxyHandshake: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private enum Stage {
        case httpReply
        case socksGreeting
        case socksAuth
        case socksReply
        case done
    }

    private let proxy: ExternalProxy
    private let targetHost: String
    private let targetPort: Int
    private let promise: EventLoopPromise<Void>
    private var stage: Stage
    private var started = false
    private var buffer = ByteBuffer()

    init(proxy: ExternalProxy, targetHost: String, targetPort: Int, promise: EventLoopPromise<Void>) {
        self.proxy = proxy
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.promise = promise
        stage = proxy.kind == .http ? .httpReply : .socksGreeting
    }

    func handlerAdded(context: ChannelHandlerContext) {
        guard context.channel.isActive else { return }
        start(context: context)
    }

    func channelActive(context: ChannelHandlerContext) {
        start(context: context)
        context.fireChannelActive()
    }

    private func start(context: ChannelHandlerContext) {
        guard !started else { return }
        started = true
        switch proxy.kind {
        case .http:
            let authority = targetHost.contains(":") ? "[\(targetHost)]:\(targetPort)" : "\(targetHost):\(targetPort)"
            var request = "CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n"
            if let username = proxy.username {
                let token = Data("\(username):\(proxy.password ?? "")".utf8).base64EncodedString()
                request += "Proxy-Authorization: Basic \(token)\r\n"
            }
            context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: request + "\r\n")), promise: nil)
        case .socks5:
            let methods: [UInt8] = proxy.username == nil ? [0x00] : [0x00, 0x02]
            context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: [0x05, UInt8(methods.count)] + methods)), promise: nil)
        }
        context.read()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        do {
            try advance(context: context)
        } catch {
            fail(error, context: context)
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        if stage != .done {
            context.read()
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        promise.fail(ExternalProxyError(kind: .refused, detail: "proxy ngoài đóng kết nối"))
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, channelEvent == .inputClosed, stage != .done {
            fail(ExternalProxyError(kind: .refused, detail: "proxy ngoài đóng kết nối"), context: context)
            return
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        fail(ExternalProxyError(kind: .unreachable, detail: FailureMessage.detail(of: error)), context: context)
    }

    private func fail(_ error: Error, context: ChannelHandlerContext) {
        stage = .done
        promise.fail(error)
        context.close(promise: nil)
    }

    private func advance(context: ChannelHandlerContext) throws {
        switch stage {
        case .httpReply:
            let text = String(buffer: buffer)
            guard let end = text.range(of: "\r\n\r\n") else { return }
            let statusLine = text[..<(text.range(of: "\r\n")?.lowerBound ?? end.lowerBound)]
            let parts = statusLine.split(separator: " ")
            let code = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            switch code {
            case 200..<300:
                finish(context: context, consumed: text.utf8.distance(from: text.startIndex, to: end.upperBound))
            case 407:
                throw ExternalProxyError(kind: .authFailed, detail: String(statusLine))
            default:
                throw ExternalProxyError(kind: .refused, detail: String(statusLine))
            }
        case .socksGreeting:
            guard let reply = buffer.readBytes(length: 2) else { return }
            switch reply[1] {
            case 0x00:
                sendSocksRequest(context: context)
            case 0x02:
                let user = Array((proxy.username ?? "").utf8.prefix(255))
                let pass = Array((proxy.password ?? "").utf8.prefix(255))
                stage = .socksAuth
                context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: [0x01, UInt8(user.count)] + user + [UInt8(pass.count)] + pass)), promise: nil)
            default:
                throw ExternalProxyError(kind: .authFailed, detail: "SOCKS5 không chấp nhận phương thức xác thực")
            }
        case .socksAuth:
            guard let reply = buffer.readBytes(length: 2) else { return }
            guard reply[1] == 0x00 else {
                throw ExternalProxyError(kind: .authFailed, detail: "SOCKS5 từ chối username/password")
            }
            sendSocksRequest(context: context)
        case .socksReply:
            guard let header = buffer.getBytes(at: buffer.readerIndex, length: 5) else { return }
            guard header[1] == 0x00 else {
                throw ExternalProxyError(kind: .refused, detail: "SOCKS5 reply \(header[1])")
            }
            let addressLength: Int
            switch header[3] {
            case 0x01: addressLength = 4
            case 0x04: addressLength = 16
            case 0x03: addressLength = 1 + Int(header[4])
            default: throw ExternalProxyError(kind: .refused, detail: "SOCKS5 reply không hợp lệ")
            }
            let total = 4 + addressLength + 2
            guard buffer.readableBytes >= total else { return }
            finish(context: context, consumed: total)
        case .done:
            break
        }
    }

    private func sendSocksRequest(context: ChannelHandlerContext) {
        stage = .socksReply
        var request: [UInt8] = [0x05, 0x01, 0x00]
        if let v4 = IPv4Bytes(targetHost) {
            request += [0x01] + v4
        } else if let v6 = Self.ipv6Bytes(targetHost) {
            request += [0x04] + v6
        } else {
            let name = Array(targetHost.utf8.prefix(255))
            request += [0x03, UInt8(name.count)] + name
        }
        request += [UInt8(targetPort >> 8), UInt8(targetPort & 0xFF)]
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: request)), promise: nil)
    }

    private func finish(context: ChannelHandlerContext, consumed: Int) {
        stage = .done
        buffer.moveReaderIndex(forwardBy: min(consumed, buffer.readableBytes))
        let leftover = buffer
        context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
        if leftover.readableBytes > 0 {
            context.fireChannelRead(wrapInboundOut(leftover))
        }
        promise.succeed()
    }

    static func ipv6Bytes(_ host: String) -> [UInt8]? {
        var address = in6_addr()
        let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard inet_pton(AF_INET6, literal, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

    private func IPv4Bytes(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return nil }
        let bytes = parts.compactMap { UInt8($0) }
        return bytes.count == 4 ? bytes : nil
    }
}
