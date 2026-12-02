import Certificates
import Crypto
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import SwiftASN1
import X509

struct TestPKI {
    let caCertificate: Certificate
    let caKey: P256.Signing.PrivateKey

    init(name commonName: String = "Mercury test upstream CA") throws {
        let key = P256.Signing.PrivateKey()
        let certificateKey = Certificate.PrivateKey(key)
        let name = try DistinguishedName { CommonName(commonName) }
        let now = Date()
        caCertificate = try Certificate(
            version: .v3,
            serialNumber: CertificateAuthority.randomSerialNumber(),
            publicKey: certificateKey.publicKey,
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(86_400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(keyCertSign: true, cRLSign: true))
                SubjectKeyIdentifier(hash: certificateKey.publicKey)
            },
            issuerPrivateKey: certificateKey
        )
        caKey = key
    }

    var caNIOCertificate: NIOSSLCertificate {
        get throws { try NIOSSLCertificate(bytes: Self.der(caCertificate), format: .der) }
    }

    var caDER: Data {
        get throws { Data(try Self.der(caCertificate)) }
    }

    func clientIdentityFiles(in directory: URL) throws -> (certificate: String, key: String) {
        let key = P256.Signing.PrivateKey()
        let now = Date()
        let leaf = try Certificate(
            version: .v3,
            serialNumber: CertificateAuthority.randomSerialNumber(),
            publicKey: Certificate.PublicKey(key.publicKey),
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(86_400),
            issuer: caCertificate.subject,
            subject: try DistinguishedName { CommonName("mercury test client") },
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.clientAuth])
            },
            issuerPrivateKey: Certificate.PrivateKey(caKey)
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let certificateURL = directory.appending(path: "client.pem")
        let keyURL = directory.appending(path: "client-key.pem")
        try leaf.serializeAsPEM().pemString.write(to: certificateURL, atomically: true, encoding: .utf8)
        try key.pemRepresentation.write(to: keyURL, atomically: true, encoding: .utf8)
        return (certificateURL.path, keyURL.path)
    }

    func serverContext(host: String, expired: Bool = false, alpn: [String] = ["http/1.1"], clientCA: NIOSSLCertificate? = nil) throws -> NIOSSLContext {
        let key = P256.Signing.PrivateKey()
        let publicKey = Certificate.PublicKey(key.publicKey)
        let now = expired ? Date().addingTimeInterval(-7 * 86_400) : Date()
        let leaf = try Certificate(
            version: .v3,
            serialNumber: CertificateAuthority.randomSerialNumber(),
            publicKey: publicKey,
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(86_400),
            issuer: caCertificate.subject,
            subject: try DistinguishedName { CommonName(host) },
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames([.dnsName(host)])
            },
            issuerPrivateKey: Certificate.PrivateKey(caKey)
        )
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(try NIOSSLCertificate(bytes: Self.der(leaf), format: .der))],
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(key.derRepresentation), format: .der))
        )
        configuration.applicationProtocols = alpn
        if let clientCA {
            configuration.certificateVerification = .noHostnameVerification
            configuration.trustRoots = .certificates([clientCA])
        }
        return try NIOSSLContext(configuration: configuration)
    }

    static func der(_ certificate: Certificate) throws -> [UInt8] {
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return serializer.serializedBytes
    }
}

func clientContext(trusting roots: [NIOSSLCertificate]) throws -> NIOSSLContext {
    var configuration = TLSConfiguration.makeClientConfiguration()
    configuration.trustRoots = .certificates(roots)
    configuration.applicationProtocols = ["http/1.1"]
    return try NIOSSLContext(configuration: configuration)
}

func startTLSUpstream(
    group: EventLoopGroup,
    context: NIOSSLContext,
    onAccept: @escaping @Sendable () -> Void = {}
) async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            onAccept()
            return channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                try channel.pipeline.syncOperations.addHandler(EchoUpstreamHandler())
            }
        }
        .bind(host: "127.0.0.1", port: 0)
        .checkedGet()
}

final class HalfCloseEchoHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private var received = 0

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        received += unwrapInboundIn(data).readableBytes
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard let channelEvent = event as? ChannelEvent, case .inputClosed = channelEvent else {
            context.fireUserInboundEventTriggered(event)
            return
        }
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "got \(received) bytes")), promise: nil)
        context.close(promise: nil)
    }
}

func startHalfCloseUpstream(group: EventLoopGroup) async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelOption(.allowRemoteHalfClosure, value: true)
        .childChannelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(HalfCloseEchoHandler())
            }
        }
        .bind(host: "127.0.0.1", port: 0)
        .checkedGet()
}

final class ConnectReplyHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    private var buffer = ByteBuffer()
    private let promise: EventLoopPromise<String>

    init(promise: EventLoopPromise<String>) {
        self.promise = promise
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        let text = String(buffer: buffer)
        if text.contains("\r\n\r\n") {
            context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
            promise.succeed(text)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        promise.succeed(String(buffer: buffer))
        context.fireChannelInactive()
    }
}

final class ResponseCaptureHandler: ChannelInboundHandler {
    typealias InboundIn = NIOHTTPClientResponseFull

    private var responses: [NIOHTTPClientResponseFull] = []
    private let expected: Int
    private let promise: EventLoopPromise<[NIOHTTPClientResponseFull]>

    init(expected: Int, promise: EventLoopPromise<[NIOHTTPClientResponseFull]>) {
        self.expected = expected
        self.promise = promise
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        responses.append(unwrapInboundIn(data))
        if responses.count == expected {
            promise.succeed(responses)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        promise.fail(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        promise.fail(ChannelError.eof)
        context.fireChannelInactive()
    }
}

struct ConnectedTunnel {
    let channel: Channel
    let reply: String
}

func openConnectTunnel(proxyPort: Int, target: String, group: EventLoopGroup) async throws -> ConnectedTunnel {
    let replyPromise = group.next().makePromise(of: String.self)
    let channel = try await ClientBootstrap(group: group)
        .channelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(ConnectReplyHandler(promise: replyPromise))
            }
        }
        .connect(host: "127.0.0.1", port: proxyPort)
        .checkedGet()
    try await channel.writeAndFlush(ByteBuffer(string: "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n")).checkedGet()
    let reply = try await value(of: replyPromise.futureResult, within: .seconds(5))
    return ConnectedTunnel(channel: channel, reply: reply)
}

func sendHTTPSRequests(
    over channel: Channel,
    serverName: String,
    paths: [String],
    tls: NIOSSLContext
) async throws -> [NIOHTTPClientResponseFull] {
    let promise = channel.eventLoop.makePromise(of: [NIOHTTPClientResponseFull].self)
    try await channel.eventLoop.submit {
        let pipeline = channel.pipeline.syncOperations
        try pipeline.addHandler(NIOSSLClientHandler(context: tls, serverHostname: serverName))
        try pipeline.addHTTPClientHandlers()
        try pipeline.addHandler(NIOHTTPClientResponseAggregator(maxContentLength: 1 << 20))
        try pipeline.addHandler(ResponseCaptureHandler(expected: paths.count, promise: promise))
    }.checkedGet()
    for path in paths {
        let head = NIOHTTP1.HTTPRequestHead(
            version: .http1_1,
            method: .GET,
            uri: path,
            headers: HTTPHeaders([("host", serverName)])
        )
        channel.write(HTTPClientRequestPart.head(head), promise: nil)
        try await channel.writeAndFlush(HTTPClientRequestPart.end(nil)).checkedGet()
    }
    return try await value(of: promise.futureResult, within: .seconds(5))
}

func sendHTTPSRequest(
    over channel: Channel,
    serverName: String,
    path: String,
    tls: NIOSSLContext
) async throws -> NIOHTTPClientResponseFull {
    try await sendHTTPSRequests(over: channel, serverName: serverName, paths: [path], tls: tls)[0]
}
