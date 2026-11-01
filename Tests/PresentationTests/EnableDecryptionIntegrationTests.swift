import Certificates
import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import Presentation
import ProxyEngine
import Testing

final class HelloUpstreamHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .end = unwrapInboundIn(data) else { return }
        let body = context.channel.allocator.buffer(string: "hello-upstream")
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: "text/plain")
        headers.add(name: "Content-Length", value: String(body.readableBytes))
        context.write(wrapOutboundOut(.head(NIOHTTP1.HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))), promise: nil)
        context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }
}

@MainActor
struct EnableDecryptionIntegrationTests {
    private func startUpstream(authority: CertificateAuthority, group: EventLoopGroup) async throws -> Channel {
        let leaf = try authority.leafCertificate(for: "localhost")
        let configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: try leaf.certificateChainDER.map { .certificate(try NIOSSLCertificate(bytes: Array($0), format: .der)) },
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(leaf.privateKeyDER), format: .der))
        )
        let context = try NIOSSLContext(configuration: configuration)
        return try await ServerBootstrap(group: group)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandler(NIOSSLServerHandler(context: context))
                    try pipeline.configureHTTPServerPipeline()
                    try pipeline.addHandler(HelloUpstreamHandler())
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
    }

    private func curl(proxyPort: Int, url: String, caFile: URL) async throws -> String {
        let arguments = ["-s", "--max-time", "10", "--proxy", "http://127.0.0.1:" + String(proxyPort), "--cacert", caFile.path, url]
        return try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }.value
    }

    private func runningPort(_ model: WorkspaceModel, other: Int? = nil) async throws -> Int {
        for _ in 0..<400 {
            if case .running(_, let port) = model.proxyState, port != other { return port }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CancellationError()
    }

    private func waitForFlow(_ model: WorkspaceModel, where predicate: (FlowRecord) -> Bool) async throws -> FlowRecord? {
        for _ in 0..<500 {
            if let match = model.store.records.last(where: { predicate($0) && $0.isCompleted }) { return match }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    @Test func enablingDecryptionKeepsServerRunningAndNextRequestIsDecrypted() async throws {
        let proxyCA = try CertificateAuthority.makeInMemory()
        let upstreamCA = try CertificateAuthority.makeInMemory()
        let upstreamRoot = try upstreamCA.certificateDER
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(authority: upstreamCA, group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let caFile = FileManager.default.temporaryDirectory.appending(path: "pw-test-ca-\(UUID().uuidString).pem")
        try (try proxyCA.certificatePEM + "\n" + upstreamCA.certificatePEM).write(to: caFile, atomically: true, encoding: .utf8)

        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        var saved: [String] = []
        model.onPatternsChanged = { saved = $0 }
        model.start(patterns: [], host: "127.0.0.1", port: 0) { patterns in
            NIOProxyServer(sslProxying: SSLProxyingConfiguration(hostPatterns: patterns, certificates: proxyCA, upstreamTrustRootsDER: [upstreamRoot]))
        }
        let firstPort = try await runningPort(model)
        let url = "https://localhost:" + String(upstreamPort) + "/hello"

        let tunneledBody = try await curl(proxyPort: firstPort, url: url, caFile: caFile)
        #expect(tunneledBody == "hello-upstream")
        let tunneled = try await waitForFlow(model) { $0.host == "localhost" && $0.isTunnel }
        #expect(tunneled != nil)

        await model.enableDecryption(for: "localhost")
        #expect(model.sslPatterns == ["localhost"])
        #expect(saved == ["localhost"])
        #expect(model.notice == "Đã bật giải mã cho localhost. Áp dụng cho kết nối mới.")
        #expect(model.proxyState == .running(host: "127.0.0.1", port: firstPort))

        let decryptedBody = try await curl(proxyPort: firstPort, url: url, caFile: caFile)
        #expect(decryptedBody == "hello-upstream")
        let decrypted = try await waitForFlow(model) { $0.host == "localhost" && $0.isDecrypted }
        #expect(decrypted?.flow.response?.statusCode == 200)
        #expect(decrypted?.pathAndQuery == "/hello")
        #expect(decrypted?.flow.stages.contains { $0.kind == .tlsIntercept && $0.outcome == .passed } == true)

        await model.stop()
        try? await upstream.close()
        try? await group.shutdownGracefully()
        try? FileManager.default.removeItem(at: caFile)
    }
}
