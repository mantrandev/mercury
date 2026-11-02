import Darwin
import Domain
import Foundation
import NIOCore
import NIOPosix
@testable import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ClientAttributionTests {
    @Test func inProcessClientIsAttributedOnStartedAndCompleted() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        _ = try await sendRaw(
            "GET http://127.0.0.1:\(upstreamPort)/self HTTP/1.1\r\nHost: 127.0.0.1:\(upstreamPort)\r\nConnection: close\r\n\r\n",
            toPort: proxyPort,
            group: group
        )

        let pair = await nextFlow(of: proxy.events)
        let flow = try #require(pair.completed)
        #expect(flow.client?.pid == getpid())
        #expect(pair.started?.client == flow.client)
        let accept = try #require(flow.stages.first { $0.kind == .accept }?.detail)
        #expect(accept.hasPrefix("127.0.0.1:"))
        #expect(Int(accept.dropFirst("127.0.0.1:".count)) != nil)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func curlChildProcessIsAttributed() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let upstream = try await startUpstream(group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let proxy = NIOProxyServer()
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)

        let curl = Process()
        curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        curl.arguments = ["-s", "-o", "/dev/null", "-x", "http://127.0.0.1:\(proxyPort)", "http://127.0.0.1:\(upstreamPort)/from-curl"]
        curl.environment = [:]
        try curl.run()
        let curlPid = curl.processIdentifier

        let flow = try #require(await nextFlow(of: proxy.events).completed)
        curl.waitUntilExit()
        #expect(curl.terminationStatus == 0)
        #expect(flow.client?.pid == curlPid)
        #expect(flow.client?.name == "curl")
        #expect(flow.client?.executablePath == "/usr/bin/curl")
        #expect(flow.client?.bundlePath == nil)

        try await proxy.stop()
        try await upstream.close().checkedGet()
        try await group.shutdownGracefully()
    }

    @Test func helperInsideAppUsesOuterBundleAndHelperName() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pw-bundle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let outer = root.appending(path: "Brave Browser.app")
        let helperBinary = outer.appending(path: "Contents/Frameworks/Brave Browser Helper.app/Contents/MacOS/Brave Browser Helper")
        try FileManager.default.createDirectory(at: helperBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.brave.Browser"],
            format: .xml,
            options: 0
        )
        try plist.write(to: outer.appending(path: "Contents/Info.plist"))

        let info = ClientAppResolver.bundleInfo(forExecutable: helperBinary.path)
        #expect(info.name == "Brave Browser Helper")
        #expect(info.bundleIdentifier == "com.brave.Browser")
        #expect(info.bundlePath == outer.path)
    }

    @Test func cachedLookupsAvoidRescanningProcesses() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let server = try await startUpstream(group: group)
        let serverPort = try #require(server.localAddress?.port)
        let resolver = ClientAppResolver()

        let first = try await ClientBootstrap(group: group).connect(host: "127.0.0.1", port: serverPort).checkedGet()
        let firstPort = UInt16(try #require(first.localAddress?.port))
        #expect(resolver.lookup(clientPort: firstPort, proxyPort: UInt16(serverPort))?.pid == getpid())
        let afterCold = resolver.scanStats
        #expect(afterCold.fullScans == 1)

        #expect(resolver.lookup(clientPort: firstPort, proxyPort: UInt16(serverPort))?.pid == getpid())
        #expect(resolver.scanStats == afterCold)

        let second = try await ClientBootstrap(group: group).connect(host: "127.0.0.1", port: serverPort).checkedGet()
        let secondPort = UInt16(try #require(second.localAddress?.port))
        #expect(resolver.lookup(clientPort: secondPort, proxyPort: UInt16(serverPort))?.pid == getpid())
        let afterRecent = resolver.scanStats
        #expect(afterRecent.fullScans == 1)
        #expect(afterRecent.processInspections == afterCold.processInspections + 1)

        try await first.close().checkedGet()
        try await second.close().checkedGet()
        try await server.close().checkedGet()
        try await group.shutdownGracefully()
    }
}
