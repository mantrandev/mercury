import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
import NIOSSL
import NIOTLS
import os
import X509

final class SharedUpstream {
    typealias HTTP2Connection = (channel: Channel, multiplexer: NIOHTTP2Handler.StreamMultiplexer, reaper: HTTP2ConnectionReaper)
    typealias Completion = (Result<(connection: HTTPProxyHandler.UpstreamConnection, reused: Bool), Error>) -> Void

    private static let logger = Logger(subsystem: "proxy_woman", category: "SharedUpstream")

    let host: String
    let port: Int
    let serverName: String
    private let tls: NIOSSLContext
    private let customRoots: [Certificate]?
    private let readTimeout: TimeAmount
    private let eventLoop: EventLoop
    private let connect: () -> EventLoopFuture<Channel>
    private var http2: HTTP2Connection?
    private var idleHTTP1: [HTTPProxyHandler.UpstreamConnection] = []
    private var connecting: [Completion]?
    private var closed = false

    init(
        host: String,
        port: Int,
        serverName: String,
        tls: NIOSSLContext,
        customRoots: [Certificate]?,
        readTimeout: TimeAmount,
        eventLoop: EventLoop,
        connect: @escaping () -> EventLoopFuture<Channel>
    ) {
        self.connect = connect
        self.host = host
        self.port = port
        self.serverName = serverName
        self.tls = tls
        self.customRoots = customRoots
        self.readTimeout = readTimeout
        self.eventLoop = eventLoop
    }

    static func isRetryable(_ error: Error) -> Bool {
        if error is UpstreamResponseHandler.ClosedBeforeResponse || error is NIOHTTP2Errors.CreatedStreamAfterGoaway {
            return true
        }
        if let closed = error as? NIOHTTP2Errors.StreamClosed {
            return closed.errorCode == .refusedStream
        }
        return false
    }

    func seed(_ peer: Channel) {
        connecting = []
        setUp(peer)
    }

    func acquire(forceNew: Bool, then: @escaping Completion) {
        guard !closed else {
            then(.failure(ChannelError.ioOnClosedChannel))
            return
        }
        if forceNew {
            retireHTTP2()
            idleHTTP1.forEach { $0.channel.close(promise: nil) }
            idleHTTP1.removeAll()
        }
        if let http2, http2.channel.isActive {
            openStream(on: http2, reused: true, then: then)
            return
        }
        http2 = nil
        while let candidate = idleHTTP1.popLast() {
            if candidate.channel.isActive, candidate.handler.isReusable {
                then(.success((candidate, true)))
                return
            }
            candidate.channel.close(promise: nil)
        }
        if connecting != nil {
            connecting?.append(then)
            return
        }
        connecting = [then]
        connect()
            .assumeIsolated()
            .whenComplete { result in
                switch result {
                case .success(let channel):
                    self.setUp(channel)
                case .failure(let error):
                    self.finishConnecting(.failure(error))
                }
            }
    }

    func release(_ connection: HTTPProxyHandler.UpstreamConnection) {
        guard !connection.isHTTP2, !closed, connection.channel.isActive, connection.handler.isReusable else { return }
        idleHTTP1.append(connection)
    }

    func markBroken() {
        retireHTTP2()
    }

    private func retireHTTP2() {
        http2?.reaper.retire()
        http2 = nil
    }

    func closeAll() {
        closed = true
        http2?.channel.close(promise: nil)
        http2 = nil
        idleHTTP1.forEach { $0.channel.close(promise: nil) }
        idleHTTP1.removeAll()
        finishConnecting(.failure(ChannelError.ioOnClosedChannel))
    }

    private func setUp(_ channel: Channel) {
        let serverName = TLSInterceptor.isIPAddress(self.serverName) ? nil : self.serverName
        let readTimeout = readTimeout
        let customRoots = customRoots
        let tlsServerName = self.serverName
        do {
            let pipeline = channel.pipeline.syncOperations
            try pipeline.addHandler(NIOSSLClientHandler(context: tls, serverHostname: serverName))
            let watcher = UpstreamHandshakeWatcher(serverName: tlsServerName, customRoots: customRoots) { error in
                self.finishConnecting(.failure(error))
            }
            try pipeline.addHandler(ApplicationProtocolNegotiationHandler { alpn, channel in
                watcher.handshakeDone = true
                return channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    pipeline.removeHandler(watcher, promise: nil)
                    if case .negotiated("h2") = alpn {
                        let multiplexer = try pipeline.configureHTTP2Pipeline(
                            mode: .client,
                            connectionConfiguration: .init(),
                            streamConfiguration: .init()
                        ) { stream in
                            stream.close(promise: nil)
                            return stream.eventLoop.makeSucceededVoidFuture()
                        }
                        let reaper = HTTP2ConnectionReaper()
                        try pipeline.addHandler(reaper)
                        self.becameHTTP2((channel: channel, multiplexer: multiplexer, reaper: reaper))
                    } else {
                        try pipeline.addHandler(IdleStateHandler(allTimeout: readTimeout))
                        try pipeline.addHTTPClientHandlers()
                        let handler = UpstreamResponseHandler(keepAlive: true, tlsServerName: tlsServerName, customRoots: customRoots)
                        try pipeline.addHandler(handler)
                        self.finishConnecting(.success((HTTPProxyHandler.UpstreamConnection(channel: channel, handler: handler), false)))
                    }
                }
            })
            try pipeline.addHandler(watcher)
            try channel.syncOptions?.setOption(.autoRead, value: true)
            channel.read()
        } catch {
            channel.close(promise: nil)
            finishConnecting(.failure(error))
        }
    }

    private func becameHTTP2(_ connection: HTTP2Connection) {
        let channel = connection.channel
        http2 = connection
        channel.closeFuture.assumeIsolated().whenComplete { _ in
            if self.http2?.channel === channel {
                self.http2 = nil
            }
        }
        Self.logger.notice("upstream \(self.host, privacy: .public) negotiated h2")
        let waiters = connecting ?? []
        connecting = nil
        for waiter in waiters {
            openStream(on: connection, reused: false, then: waiter)
        }
    }

    private func openStream(on connection: HTTP2Connection, reused: Bool, then: @escaping Completion) {
        let readTimeout = readTimeout
        let serverName = self.serverName
        connection.multiplexer.createStreamChannel { stream in
            stream.eventLoop.makeCompletedFuture {
                let pipeline = stream.pipeline.syncOperations
                try pipeline.addHandler(IdleStateHandler(allTimeout: readTimeout))
                try pipeline.addHandler(HTTP2FramePayloadToHTTP1ClientCodec(httpProtocol: .https))
                try pipeline.addHandler(UpstreamResponseHandler(keepAlive: false, tlsServerName: serverName, customRoots: nil))
            }
        }.assumeIsolated().whenComplete { result in
            then(result.flatMap { stream in
                Result {
                    (HTTPProxyHandler.UpstreamConnection(
                        channel: stream,
                        handler: try stream.pipeline.syncOperations.handler(type: UpstreamResponseHandler.self),
                        isHTTP2: true
                    ), reused)
                }
            })
        }
    }

    private func finishConnecting(_ result: Result<(connection: HTTPProxyHandler.UpstreamConnection, reused: Bool), Error>) {
        guard let waiters = connecting else { return }
        connecting = nil
        guard let first = waiters.first else {
            if case .success(let value) = result {
                release(value.connection)
            }
            return
        }
        first(result)
        for waiter in waiters.dropFirst() {
            switch result {
            case .success:
                acquire(forceNew: false, then: waiter)
            case .failure(let error):
                waiter(.failure(error))
            }
        }
    }
}

final class UpstreamHandshakeWatcher: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = Any

    var handshakeDone = false
    private let serverName: String
    private let customRoots: [Certificate]?
    private let onFailure: (Error) -> Void

    init(serverName: String, customRoots: [Certificate]?, onFailure: @escaping (Error) -> Void) {
        self.serverName = serverName
        self.customRoots = customRoots
        self.onFailure = onFailure
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        guard !handshakeDone else {
            context.fireErrorCaught(error)
            return
        }
        var failure = error
        if TLSInterceptor.isTLSError(error) {
            let peer = try? context.pipeline.syncOperations.handler(type: NIOSSLClientHandler.self).peerCertificate
            failure = UpstreamTLSFailure(
                summary: TLSFailureDescription.upstream(error, peer: peer, serverName: serverName, customRoots: customRoots),
                underlying: error
            )
        }
        onFailure(failure)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !handshakeDone {
            onFailure(UpstreamResponseHandler.ClosedBeforeResponse())
        }
        context.fireChannelInactive()
    }
}
