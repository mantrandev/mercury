import Certificates
import Domain
import Foundation
import NIOCore
import NIOPosix
import NIOSSL
@testable import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ClientCertificateTests {
    private func run(clientCertificates: (TestPKI, URL) throws -> [ClientCertificate]) async throws -> (status: UInt?, flow: Flow) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "mercury-mtls-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let clientPKI = try TestPKI(name: "Mercury test client CA")
        let authority = try CertificateAuthority.makeInMemory()
        let upstream = try await startTLSUpstream(
            group: group,
            context: try pki.serverContext(host: "localhost", clientCA: try clientPKI.caNIOCertificate)
        )
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(
            sslProxying: SSLProxyingConfiguration(hostPatterns: ["localhost"], certificates: authority, upstreamTrustRootsDER: [try pki.caDER]),
            network: NetworkSettings(clientCertificates: try clientCertificates(clientPKI, directory))
        )
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let tunnel = try await openConnectTunnel(proxyPort: proxyPort, target: "localhost:\(upstreamPort)", group: group)
        let proxyCA = try NIOSSLCertificate(bytes: Array(try authority.certificateDER), format: .der)
        let responses = try? await sendHTTPSRequests(over: tunnel.channel, serverName: "localhost", paths: ["/mtls"], tls: try clientContext(trusting: [proxyCA]))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        try? await tunnel.channel.close().checkedGet()
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
        return (responses?.first?.head.status.code, flow)
    }

    @Test func matchingHostPresentsClientCertificate() async throws {
        let result = try await run { pki, directory in
            let files = try pki.clientIdentityFiles(in: directory)
            return [ClientCertificate(hostPattern: "localhost", certificatePath: files.certificate, keyPath: files.key)]
        }
        #expect(result.status == 201)
        #expect(result.flow.response?.statusCode == 201)
    }

    @Test func withoutClientCertificateUpstreamRejects() async throws {
        let result = try await run { _, _ in [] }
        #expect(result.status != 201)
        #expect(result.flow.response?.statusCode != 201)
    }

    @Test func otherHostPatternDoesNotPresentCertificate() async throws {
        let result = try await run { pki, directory in
            let files = try pki.clientIdentityFiles(in: directory)
            return [ClientCertificate(hostPattern: "api.example.com", certificatePath: files.certificate, keyPath: files.key)]
        }
        #expect(result.status != 201)
    }

    @Test func unreadableFilesAreReportedAndSkipped() {
        let identities = ClientIdentities(
            [ClientCertificate(hostPattern: "localhost", certificatePath: "/nonexistent/client.pem", keyPath: "/nonexistent/key.pem")],
            trustRootsDER: nil
        )
        #expect(identities.entries.isEmpty)
        #expect(identities.issues.count == 1)
        #expect(identities.context(for: "localhost", alpn: false) == nil)
    }
}
