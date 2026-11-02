import Domain
import Foundation
import NIOCore
import NIOPosix
import ProxyEngine
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RulesHardeningTests {
    @Test func noBodyStatusesKeepKeepAliveFramingIntact() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let base = "http://127.0.0.1:\(plain.upstreamPort)"
        await plain.proxy.updateRules(RuleSet(rules: [
            Rule(name: "empty", matcher: RuleMatcher(pattern: "\(base)/s204"), action: .mapLocal(MapLocalResponse(statusCode: 204, body: Data("should-not-have-body".utf8)))),
            Rule(name: "cached", matcher: RuleMatcher(pattern: "\(base)/s304"), action: .block(.returnStatus(304))),
        ]))
        let raw = try await sendRaw(
            "GET \(base)/s204 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
                + "GET \(base)/s304 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
                + "GET \(base)/ok HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n",
            toPort: plain.proxyPort,
            group: plain.group
        )
        let responses = raw.components(separatedBy: "HTTP/1.1 ").filter { !$0.isEmpty }
        #expect(responses.count == 3)
        #expect(responses[0].hasPrefix("204 No Content\r\n"))
        #expect(responses[0].hasSuffix("\r\n\r\n"))
        #expect(!responses[0].lowercased().contains("content-length"))
        #expect(responses[1].hasPrefix("304 Not Modified\r\n"))
        #expect(responses[1].hasSuffix("\r\n\r\n"))
        #expect(responses[2].hasPrefix("201 Created\r\n"))
        #expect(!raw.contains("should-not-have-body"))
        try await plain.shutdown()
    }

    @Test func largeMapLocalFileIsStreamedAndFlowKeepsOnlyTheLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pw-big-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let size = Flow.maxStoredBodyBytes + 3 * 1024 * 1024
        let file = root.appending(path: "big.bin")
        try Data(repeating: 0x5A, count: size).write(to: file)
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.deadPort)/big.bin"
        await plain.proxy.updateRules(RuleSet(rules: [
            Rule(name: "big", matcher: RuleMatcher(pattern: url), action: .mapLocal(MapLocalResponse(filePath: file.path))),
        ]))

        let raw = try await plain.send("GET", url)
        let header = try #require(raw.range(of: "\r\n\r\n"))
        #expect(raw.lowercased().contains("content-length: \(size)\r\n"))
        #expect(raw.utf8.distance(from: header.upperBound.samePosition(in: raw.utf8)!, to: raw.utf8.endIndex) == size)
        let flow = try #require(await nextFlow(of: plain.proxy.events, within: .seconds(20)).completed)
        #expect(flow.responseBodyBytes == size)
        #expect(flow.responseBody.count == Flow.maxStoredBodyBytes)
        #expect(flow.bodyTruncated)
        try await plain.shutdown()
    }

    @Test func symlinkLeavingMappedDirectoryIsRejectedAndPrefixIsCaseInsensitive() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pw-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appending(path: "site")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("SECRET".utf8).write(to: root.appending(path: "outside.txt"))
        try Data("inside".utf8).write(to: site.appending(path: "page.txt"))
        try FileManager.default.createSymbolicLink(at: site.appending(path: "link.txt"), withDestinationURL: root.appending(path: "outside.txt"))
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let base = "http://127.0.0.1:\(plain.deadPort)"
        await plain.proxy.updateRules(RuleSet(rules: [
            Rule(name: "site", matcher: RuleMatcher(pattern: "\(base)/site/*"), action: .mapLocal(MapLocalResponse(directoryPath: site.path))),
        ]))

        let link = try await plain.send("GET", "\(base)/site/link.txt")
        #expect(link.hasPrefix("HTTP/1.1 404 "))
        #expect(!link.contains("SECRET"))
        #expect(try #require(await nextFlow(of: plain.proxy.events).completed).failureCode == "map_local_outside_directory")
        #expect(try await plain.send("GET", "\(base)/SITE/page.txt").hasSuffix("inside"))
        try await plain.shutdown()
    }

    @Test func connectBlockRespectsPortAndRootOnlyRules() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet(rules: [
            Rule(name: "default-port", matcher: RuleMatcher(pattern: "https://blocked.invalid/*"), action: .block(.default)),
            Rule(name: "root-only", matcher: RuleMatcher(pattern: "https://root.invalid", includeSubpaths: false), action: .block(.default)),
        ]))
        let blocked = try await sendRaw("CONNECT blocked.invalid:443 HTTP/1.1\r\nHost: blocked.invalid:443\r\n\r\n", toPort: plain.proxyPort, group: plain.group)
        #expect(blocked.hasPrefix("HTTP/1.1 403 "))
        let otherPort = try await sendRaw("CONNECT blocked.invalid:8443 HTTP/1.1\r\nHost: blocked.invalid:8443\r\n\r\n", toPort: plain.proxyPort, group: plain.group)
        #expect(!otherPort.hasPrefix("HTTP/1.1 403 "))
        let rootOnly = try await sendRaw("CONNECT root.invalid:443 HTTP/1.1\r\nHost: root.invalid:443\r\n\r\n", toPort: plain.proxyPort, group: plain.group)
        #expect(!rootOnly.hasPrefix("HTTP/1.1 403 "))
        try await plain.shutdown()
    }

    @Test func mapRemoteBackToProxyIsDetected() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.deadPort)/loop"
        await plain.proxy.updateRules(RuleSet(rules: [
            Rule(name: "loop", matcher: RuleMatcher(pattern: url), action: .mapRemote(MapRemoteTarget(port: plain.proxyPort))),
        ]))
        #expect(try await plain.send("GET", url).hasPrefix("HTTP/1.1 508 Loop Detected\r\n"))
        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.failureCode == "map_remote_loop")
        try await plain.shutdown()
    }

    @Test func invalidRuleIsSkippedInsteadOfBreakingTheConnection() async throws {
        let plain = try await RulesTests.Plain.make(rules: RuleSet())
        let url = "http://127.0.0.1:\(plain.upstreamPort)/crlf"
        await plain.proxy.updateRules(RuleSet(rules: [
            Rule(name: "crlf", matcher: RuleMatcher(pattern: url), action: .mapLocal(MapLocalResponse(headers: [HTTPHeader(name: "a", value: "b\r\nInjected: yes")]))),
        ]))
        #expect(try await plain.send("GET", url).hasPrefix("HTTP/1.1 201 Created\r\n"))
        let flow = try #require(await nextFlow(of: plain.proxy.events).completed)
        #expect(flow.request.method == "GET")
        #expect(flow.appliedRules.isEmpty)
        try await plain.shutdown()
    }
}
