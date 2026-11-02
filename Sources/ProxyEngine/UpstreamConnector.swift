import Domain
import Foundation
import NIOCore
import NIOPosix

enum UpstreamConnector {
    struct Options {
        var connectTimeout: TimeAmount
        var halfClosure = false
        var autoRead = true
        var profile: NetworkProfile?
        var forwardPlainHTTP = false
    }

    struct PlainHTTPProxyRoute {
        let absolutePrefix: String
        let authorization: String?
    }

    static func plainHTTPProxyRoute(host: String, port: Int, policy: NetworkPolicy.Snapshot) -> PlainHTTPProxyRoute? {
        guard let proxy = policy.externalProxy(for: host), proxy.kind == .http else { return nil }
        let target = policy.address(for: host) ?? host
        let hostForURL = target.contains(":") ? "[\(target)]" : target
        let authorization = proxy.username.map { username in
            "Basic " + Data("\(username):\(proxy.password ?? "")".utf8).base64EncodedString()
        }
        return PlainHTTPProxyRoute(absolutePrefix: "http://\(hostForURL):\(port)", authorization: authorization)
    }

    static func connect(host: String, port: Int, policy: NetworkPolicy.Snapshot, options: Options, on eventLoop: EventLoop) -> EventLoopFuture<Channel> {
        let target = policy.address(for: host) ?? host
        let proxy = policy.externalProxy(for: host)
        let bootstrap = ClientBootstrap(group: eventLoop)
            .connectTimeout(options.connectTimeout)
            .channelOption(.allowRemoteHalfClosure, value: options.halfClosure || options.profile != nil)
            .channelOption(.autoRead, value: options.autoRead)
        let connected = proxy.map { bootstrap.connect(host: $0.host, port: $0.port) } ?? bootstrap.connect(host: target, port: port)
        return connected
            .flatMapErrorThrowing { error in
                guard let proxy else { throw error }
                let reason: String
                if case ChannelError.connectTimeout = error {
                    reason = "quá hạn kết nối"
                } else if let connection = error as? NIOConnectionError, let failure = connection.connectionErrors.first {
                    reason = FailureMessage.detail(of: failure.error)
                } else if error is NIOConnectionError {
                    reason = "không phân giải được tên"
                } else {
                    reason = FailureMessage.detail(of: error)
                }
                throw ExternalProxyError(kind: .unreachable, detail: "\(proxy.host):\(proxy.port) \(reason)")
            }
            .flatMap { channel in
                guard let proxy, !(proxy.kind == .http && options.forwardPlainHTTP) else {
                    return channel.eventLoop.makeSucceededFuture(channel)
                }
                let ready = channel.eventLoop.makePromise(of: Void.self)
                do {
                    try channel.pipeline.syncOperations.addHandler(
                        ExternalProxyHandshake(proxy: proxy, targetHost: target, targetPort: port, promise: ready)
                    )
                } catch {
                    ready.fail(error)
                }
                return ready.futureResult.map { channel }
            }
            .flatMapThrowing { channel in
                if let profile = options.profile {
                    try channel.pipeline.syncOperations.addHandler(ThrottleHandler(profile: profile, upload: false, bucket: policy.bucket(for: profile, upload: false), closeOnInputClosed: !options.halfClosure), position: .first)
                }
                return channel
            }
    }
}
