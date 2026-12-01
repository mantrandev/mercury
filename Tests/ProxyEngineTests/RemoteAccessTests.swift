import Certificates
import Domain
import Foundation
import NIOCore
import NIOPosix
@testable import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RemoteAccessTests {
    private func address(_ ip: String) throws -> SocketAddress {
        try SocketAddress(ipAddress: ip, port: 50000)
    }

    @Test func cidrAndExactEntriesMatch() throws {
        let gate = RemoteAccessGate(RemoteAccessSettings(isEnabled: true, allowedClients: ["192.168.1.0/24", "10.0.0.7", "fd00::/8", "bad"]))
        gate.treatAllAsRemote(true)
        #expect(gate.verdict(for: try address("192.168.1.42"))?.allowed == true)
        #expect(gate.verdict(for: try address("192.168.2.1"))?.allowed == false)
        #expect(gate.verdict(for: try address("10.0.0.7"))?.allowed == true)
        #expect(gate.verdict(for: try address("10.0.0.8"))?.allowed == false)
        #expect(gate.verdict(for: try address("fd12::1"))?.allowed == true)
        #expect(gate.verdict(for: try address("::ffff:192.168.1.9"))?.ip == "192.168.1.9")
    }

    @Test func loopbackIsLocalAndNeverGated() throws {
        let gate = RemoteAccessGate(RemoteAccessSettings(isEnabled: true))
        #expect(gate.verdict(for: try address("127.0.0.1")) == nil)
        #expect(gate.verdict(for: try address("::1")) == nil)
    }

    @Test func requestIsEmittedOnceAndDecisionsStick() async throws {
        let gate = RemoteAccessGate(RemoteAccessSettings(isEnabled: true))
        gate.treatAllAsRemote(true)
        var iterator = gate.requests.makeAsyncIterator()
        #expect(gate.verdict(for: try address("192.168.1.50"))?.allowed == false)
        #expect(gate.verdict(for: try address("192.168.1.50"))?.allowed == false)
        #expect(gate.verdict(for: try address("192.168.1.51"))?.allowed == false)
        #expect(await iterator.next()?.ip == "192.168.1.50")
        #expect(await iterator.next()?.ip == "192.168.1.51")
        gate.approve("192.168.1.50")
        gate.deny("192.168.1.51")
        #expect(gate.verdict(for: try address("192.168.1.50"))?.allowed == true)
        #expect(gate.verdict(for: try address("192.168.1.51"))?.allowed == false)
        gate.update(RemoteAccessSettings(isEnabled: true, requireApproval: false))
        #expect(gate.verdict(for: try address("192.168.1.52"))?.allowed == false)
        gate.approve("192.168.1.53")
        #expect(gate.verdict(for: try address("192.168.1.53"))?.allowed == true)
    }

    @Test func verdictStaysFlatAcrossManyConnections() throws {
        let gate = RemoteAccessGate(RemoteAccessSettings(isEnabled: false))
        let loopback = try address("127.0.0.1")
        var gated = 0
        for _ in 0..<200_000 where gate.verdict(for: loopback) != nil {
            gated += 1
        }
        #expect(gated == 0)
        gate.update(RemoteAccessSettings(isEnabled: true, allowedClients: ["10.1.0.0/16"]))
        gate.treatAllAsRemote(true)
        let remote = try address("10.1.2.3")
        var allowed = 0
        for _ in 0..<200_000 where gate.verdict(for: remote)?.allowed == true {
            allowed += 1
        }
        #expect(allowed == 200_000)
    }

    @Test func twentyThousandSequentialConnectionsDoNotCrash() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let bootstrap = ClientBootstrap(group: group)
        for _ in 0..<20_000 {
            let channel = try await bootstrap.connect(host: "127.0.0.1", port: proxyPort).checkedGet()
            let options = try #require(channel as? SocketOptionProvider)
            try await options.setSoLinger(linger(l_onoff: 1, l_linger: 0)).checkedGet()
            try await channel.close().checkedGet()
        }
        let raw = try await sendRaw("GET http://127.0.0.1:\(port)/alive HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func notAllowedDeviceIsRejectedThenApproved() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(remoteAccess: RemoteAccessSettings(isEnabled: true))
        proxy.remoteGate.treatAllAsRemote(true)
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        #expect(await proxy.remoteAccessListening)
        var requests = proxy.remoteAccessRequests.makeAsyncIterator()

        let rejected = try await sendRaw("GET http://127.0.0.1:\(port)/x HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(rejected.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.failureCode == "remote_not_allowed")
        #expect(flow.client?.name == "Thiết bị 127.0.0.1")
        let request = await requests.next()
        #expect(request?.ip == "127.0.0.1")

        await proxy.approveRemote(ip: "127.0.0.1")
        let allowed = try await sendRaw("GET http://127.0.0.1:\(port)/y HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(allowed.hasPrefix("HTTP/1.1 201 Created\r\n"))
        let allowedFlow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(allowedFlow.failureCode == nil)
        #expect(allowedFlow.client?.name == "Thiết bị 127.0.0.1")

        await proxy.updateRemoteAccess(RemoteAccessSettings(isEnabled: false))
        #expect(await proxy.remoteAccessListening == false)
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func wildcardListenerAcceptsLANAddress() async throws {
        let lan = RemoteAccessGate.localAddresses().filter { $0.contains(".") && !$0.hasPrefix("127.") && !$0.hasPrefix("169.254.") }.sorted().first
        guard let lan else { return }
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let port = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer(remoteAccess: RemoteAccessSettings(isEnabled: true))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let channel = try await ClientBootstrap(group: group).connect(host: lan, port: proxyPort).checkedGet()
        try await channel.close().checkedGet()
        let raw = try await sendRaw("GET http://127.0.0.1:\(port)/lan HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(raw.hasPrefix("HTTP/1.1 201 Created\r\n"))
        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }
}

@Suite(.timeLimit(.minutes(1)))
struct CertificatePageTests {
    @Test func pageAndDownloadsAreServed() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let authority = try CertificateAuthority.makeInMemory()
        let proxy = NIOProxyServer(sslProxying: SSLProxyingConfiguration(hostPatterns: [], certificates: authority))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let page = try await sendRaw("GET http://mercury.cert/ HTTP/1.1\r\nHost: mercury.cert\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(page.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(page.contains("text/html; charset=utf-8"))
        #expect(page.contains("href=\"/ca.crt\"") && page.contains("href=\"/ca.pem\"") && page.contains("href=\"/ca.mobileconfig\""))
        #expect(page.contains("Certificate Trust Settings") && page.contains("Android"))
        let flow = try #require(await nextFlow(of: proxy.events).completed)
        #expect(flow.appliedRules.map(\.ruleName) == ["Trang cert nội bộ"])
        #expect(flow.failure == nil)

        let crt = try await sendRaw("GET http://mercury.cert/ca.crt HTTP/1.1\r\nHost: mercury.cert\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(crt.lowercased().contains("content-type: application/x-x509-ca-cert"))
        let der = try authority.certificateDER
        #expect(crt.utf8.count > der.count)

        let pem = try await sendRaw("GET http://127.0.0.1:\(proxyPort)/mercury-cert/ca.pem HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(pem.filter { !$0.isWhitespace }.hasSuffix(try authority.certificatePEM.filter { !$0.isWhitespace }))

        let direct = try await sendRaw("GET /mercury-cert HTTP/1.1\r\nHost: 192.168.1.5:\(proxyPort)\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(direct.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(direct.contains("href=\"/mercury-cert/ca.crt\""))

        let profile = try await sendRaw("GET /mercury-cert/ca.mobileconfig HTTP/1.1\r\nHost: 192.168.1.5\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        let plistStart = try #require(profile.range(of: "<?xml"))
        let plist = try PropertyListSerialization.propertyList(from: Data(profile[plistStart.lowerBound...].utf8), format: nil) as? [String: Any]
        let content = try #require((plist?["PayloadContent"] as? [[String: Any]])?.first)
        #expect(content["PayloadType"] as? String == "com.apple.security.root")
        #expect(content["PayloadContent"] as? Data == der)

        try await proxy.stop()
        try await group.shutdownGracefully()
    }

    @Test func pageWithoutCAExplainsWhatToDo() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let page = try await sendRaw("GET http://mercury.cert/ HTTP/1.1\r\nHost: mercury.cert\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(page.contains("Proxy chưa có CA"))
        let crt = try await sendRaw("GET http://mercury.cert/ca.crt HTTP/1.1\r\nHost: mercury.cert\r\nConnection: close\r\n\r\n", toPort: proxyPort, group: group)
        #expect(crt.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        try await proxy.stop()
        try await group.shutdownGracefully()
    }
}
