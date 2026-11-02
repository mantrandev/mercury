import Certificates
import Domain
import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import os
@testable import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct InterceptionTests {
    struct Fixture {
        let group: MultiThreadedEventLoopGroup
        let pki: TestPKI
        let authority: CertificateAuthority
        let upstream: Channel
        let upstreamPort: Int
        let proxy: NIOProxyServer
        let proxyPort: Int

        static func make(
            patterns: [String],
            upstreamTrust: [Data]? = nil,
            upstreamHost: String = "localhost",
            expiredUpstream: Bool = false,
            accepted: Counter = Counter()
        ) async throws -> Fixture {
            let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
            let pki = try TestPKI()
            let authority = try CertificateAuthority.makeInMemory()
            let upstream = try await startTLSUpstream(
                group: group,
                context: try pki.serverContext(host: upstreamHost, expired: expiredUpstream),
                onAccept: { accepted.increment() }
            )
            let proxy = NIOProxyServer(sslProxying: SSLProxyingConfiguration(
                hostPatterns: patterns,
                certificates: authority,
                upstreamTrustRootsDER: try upstreamTrust ?? [pki.caDER]
            ))
            let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
            return Fixture(
                group: group,
                pki: pki,
                authority: authority,
                upstream: upstream,
                upstreamPort: try #require(upstream.localAddress?.port),
                proxy: proxy,
                proxyPort: proxyPort
            )
        }

        var proxyCA: NIOSSLCertificate {
            get throws { try NIOSSLCertificate(bytes: Array(try authority.certificateDER), format: .der) }
        }

        func shutdown() async throws {
            try await proxy.stop()
            try await upstream.close().checkedGet()
            try await group.shutdownGracefully()
        }
    }

    @Test func decryptsMatchingHostAndRecordsBody() async throws {
        let accepted = Counter()
        let fixture = try await Fixture.make(patterns: ["localhost"], accepted: accepted)
        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(fixture.upstreamPort)", group: fixture.group)
        #expect(tunnel.reply.hasPrefix("HTTP/1.1 200 Connection Established\r\n"))

        let responses = try await sendHTTPSRequests(
            over: tunnel.channel,
            serverName: "localhost",
            paths: ["/secret", "/again"],
            tls: try clientContext(trusting: [try fixture.proxyCA])
        )
        #expect(responses.map(\.head.status.code) == [201, 201])
        #expect(responses[0].body.map { String(buffer: $0) }?.contains("uri=/secret host=localhost") == true)

        let first = await nextFlow(of: fixture.proxy.events)
        let second = try #require(await nextFlow(of: fixture.proxy.events).completed)
        let started = try #require(first.started)
        let flow = try #require(first.completed)
        #expect(started.id == flow.id)
        #expect(started.reason == .decrypted)
        #expect(flow.reason == .decrypted)
        #expect(flow.request.rawURL == "https://localhost/secret")
        #expect(flow.request.url.scheme == "https")
        #expect(flow.response?.statusCode == 201)
        #expect(String(decoding: flow.responseBody, as: UTF8.self).contains("uri=/secret"))
        #expect(flow.stages.map(\.kind) == [
            .accept, .detectProtocol, .connect, .readSNI, .sslDecision, .tlsIntercept, .interceptors, .upstream, .record,
        ])
        #expect(flow.stages.first { $0.kind == .readSNI }?.detail == "localhost")
        #expect(flow.stages.first { $0.kind == .sslDecision }?.outcome == .passed)
        #expect(flow.stages.first { $0.kind == .tlsIntercept }?.outcome == .passed)
        #expect(second.request.rawURL == "https://localhost/again")
        #expect(second.connectionID == flow.connectionID)
        #expect(accepted.value == 1)

        try await tunnel.channel.close().checkedGet()
        try await fixture.shutdown()
    }

    @Test func hostOutsideListStillTunnels() async throws {
        let fixture = try await Fixture.make(patterns: ["other.test", "*.example.com"])
        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(fixture.upstreamPort)", group: fixture.group)
        let response = try await sendHTTPSRequest(
            over: tunnel.channel,
            serverName: "localhost",
            path: "/plain",
            tls: try clientContext(trusting: [try fixture.pki.caNIOCertificate])
        )
        #expect(response.head.status.code == 201)
        try await tunnel.channel.close().checkedGet()

        let pair = await nextFlow(of: fixture.proxy.events)
        let flow = try #require(pair.completed)
        #expect(pair.started?.id == flow.id)
        #expect(flow.reason == .tunneledNotInSSLList)
        #expect(flow.stages.map(\.kind) == [.accept, .detectProtocol, .connect, .sslDecision, .tunnel, .record])
        #expect(flow.stages.first { $0.kind == .sslDecision }?.outcome == .skipped)
        #expect(flow.requestBodyBytes > 0 && flow.responseBodyBytes > 0)

        try await fixture.shutdown()
    }

    @Test func clientRejectingLeafIsRecorded() async throws {
        let fixture = try await Fixture.make(patterns: ["*"])
        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(fixture.upstreamPort)", group: fixture.group)
        await #expect(throws: (any Error).self) {
            _ = try await sendHTTPSRequest(
                over: tunnel.channel,
                serverName: "localhost",
                path: "/nope",
                tls: try clientContext(trusting: [try fixture.pki.caNIOCertificate])
            )
        }

        let flow = try #require(await nextFlow(of: fixture.proxy.events).completed)
        #expect(flow.reason == .clientRejectedCertificate)
        #expect(flow.failure == "client không tin CA (unknown_ca)")
        #expect(flow.request.method == "CONNECT")
        #expect(flow.stages.dropLast().last?.kind == .tlsIntercept)
        #expect(flow.stages.dropLast().last?.outcome == .failed)

        try await fixture.shutdown()
    }

    @Test func untrustedUpstreamGives502WithTLSReason() async throws {
        let otherCA = try TestPKI(name: "unrelated CA")
        let fixture = try await Fixture.make(patterns: ["localhost"], upstreamTrust: [try otherCA.caDER])
        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(fixture.upstreamPort)", group: fixture.group)
        let response = try await sendHTTPSRequest(
            over: tunnel.channel,
            serverName: "localhost",
            path: "/x",
            tls: try clientContext(trusting: [try fixture.proxyCA])
        )
        #expect(response.head.status.code == 502)

        let flow = try #require(await nextFlow(of: fixture.proxy.events).completed)
        #expect(flow.reason == .upstreamTLSFailed)
        #expect(flow.failure == "cert upstream không được tin, CA lạ (upstream_cert_unknown_ca)")
        #expect(response.body.map { String(buffer: $0) }?.contains("CA lạ") == true)
        #expect(flow.stages.first { $0.kind == .upstream }?.outcome == .failed)

        try? await tunnel.channel.close().checkedGet()
        try await fixture.shutdown()
    }

    @Test(arguments: [
        ("example.com", "example.com", true),
        ("Example.COM", "example.com", true),
        ("api.example.com", "example.com", false),
        ("api.example.com", "*.example.com", true),
        ("a.b.example.com", "*.example.com", true),
        ("example.com", "*.example.com", false),
        ("badexample.com", "*.example.com", false),
        ("anything.test", "*", true),
    ])
    func hostPatternMatching(host: String, pattern: String, matches: Bool) {
        #expect((HostPatternList([pattern]).match(host) != nil) == matches)
    }

    @Test(arguments: [
        (false, "other.test", "cert upstream sai host (upstream_cert_wrong_host)"),
        (true, "localhost", "cert upstream hết hạn (upstream_cert_expired)"),
    ])
    func upstreamCertificateProblemsAreExplained(expired: Bool, upstreamHost: String, expected: String) async throws {
        let fixture = try await Fixture.make(patterns: ["localhost"], upstreamHost: upstreamHost, expiredUpstream: expired)
        let tunnel = try await openConnectTunnel(proxyPort: fixture.proxyPort, target: "localhost:\(fixture.upstreamPort)", group: fixture.group)
        let response = try await sendHTTPSRequest(
            over: tunnel.channel,
            serverName: "localhost",
            path: "/x",
            tls: try clientContext(trusting: [try fixture.proxyCA])
        )
        #expect(response.head.status.code == 502)
        let flow = try #require(await nextFlow(of: fixture.proxy.events).completed)
        #expect(flow.failure == expected)

        try? await tunnel.channel.close().checkedGet()
        try await fixture.shutdown()
    }
}

final class Counter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    func increment() {
        count.withLock { $0 += 1 }
    }

    var value: Int {
        count.withLock { $0 }
    }
}
