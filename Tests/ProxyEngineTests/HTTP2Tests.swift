import Certificates
import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
import NIOSSL
@testable import ProxyEngine
import Testing

final class H2BehaviorHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private var path = "/"
    private let goAwayAfterResponse: Bool

    init(goAwayAfterResponse: Bool) {
        self.goAwayAfterResponse = goAwayAfterResponse
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            path = head.uri
        case .body:
            break
        case .end:
            if path == "/reset" {
                context.close(promise: nil)
                return
            }
            let body = ByteBuffer(string: "path=\(path)")
            let head = HTTPResponseHead(version: .http2, status: .ok, headers: HTTPHeaders([("content-type", "text/plain")]))
            context.write(wrapOutboundOut(.head(head)), promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
            let trailers: HTTPHeaders? = path == "/grpc" ? HTTPHeaders([("grpc-status", "0"), ("grpc-message", "done")]) : nil
            context.writeAndFlush(wrapOutboundOut(.end(trailers))).assumeIsolated().whenComplete { _ in
                guard self.goAwayAfterResponse, let parent = context.channel.parent else { return }
                let goAway = HTTP2Frame(streamID: .rootStream, payload: .goAway(lastStreamID: .maxID, errorCode: .noError, opaqueData: nil))
                parent.writeAndFlush(goAway).whenComplete { _ in parent.close(promise: nil) }
            }
        }
    }
}

func startH2Upstream(group: EventLoopGroup, tls: NIOSSLContext, goAway: Bool = false, accepted: Counter) async throws -> Channel {
    try await ServerBootstrap(group: group)
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            accepted.increment()
            return channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls))
                _ = try channel.pipeline.syncOperations.configureHTTP2Pipeline(
                    mode: .server,
                    connectionConfiguration: .init(),
                    streamConfiguration: .init()
                ) { stream in
                    stream.eventLoop.makeCompletedFuture {
                        try stream.pipeline.syncOperations.addHandler(HTTP2FramePayloadToHTTP1ServerCodec())
                        try stream.pipeline.syncOperations.addHandler(H2BehaviorHandler(goAwayAfterResponse: goAway))
                    }
                }
            }
        }
        .bind(host: "127.0.0.1", port: 0)
        .checkedGet()
}

struct CurlResult {
    let lines: [String]
    let errorLines: [String]
    let status: Int32
}

func runCurl(_ arguments: [String]) async throws -> CurlResult {
    try await withCheckedThrowingContinuation { continuation in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = arguments
        process.environment = [:]
        let pipe = Pipe()
        let errors = Pipe()
        process.standardOutput = pipe
        process.standardError = errors
        process.terminationHandler = { finished in
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let errorOutput = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            continuation.resume(returning: CurlResult(
                lines: output.components(separatedBy: .newlines).filter { !$0.isEmpty },
                errorLines: errorOutput.components(separatedBy: .newlines).filter { !$0.isEmpty },
                status: finished.terminationStatus
            ))
        }
        do {
            try process.run()
        } catch {
            continuation.resume(throwing: error)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct HTTP2Tests {
    struct Setup {
        let group: MultiThreadedEventLoopGroup
        let proxy: NIOProxyServer
        let proxyPort: Int
        let upstream: Channel
        let upstreamPort: Int
        let accepted: Counter
        let caFile: URL

        func curl(_ paths: [String], parallel: Bool = false) async throws -> CurlResult {
            var arguments = ["-s", "-o", "/dev/null", "--http2", "--cacert", caFile.path, "-x", "http://127.0.0.1:\(proxyPort)",
                             "-w", "%{http_version} %{http_code} %{url_effective}\n"]
            if parallel {
                arguments += ["--parallel"]
            }
            for path in paths {
                arguments += ["https://localhost:\(upstreamPort)\(path)"]
                if paths.count > 1 { arguments += ["-o", "/dev/null"] }
            }
            return try await runCurl(arguments)
        }

        func shutdown() async throws {
            try? FileManager.default.removeItem(at: caFile)
            try await proxy.stop()
            try await upstream.close().checkedGet()
            try await group.shutdownGracefully()
        }
    }

    private func setUp(h2Upstream: Bool, goAway: Bool = false) async throws -> Setup {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let pki = try TestPKI()
        let authority = try CertificateAuthority.makeInMemory()
        let accepted = Counter()
        let upstream = h2Upstream
            ? try await startH2Upstream(group: group, tls: try pki.serverContext(host: "localhost", alpn: ["h2"]), goAway: goAway, accepted: accepted)
            : try await startTLSUpstream(group: group, context: try pki.serverContext(host: "localhost"), onAccept: { accepted.increment() })
        let proxy = NIOProxyServer(sslProxying: SSLProxyingConfiguration(
            hostPatterns: ["localhost"],
            certificates: authority,
            upstreamTrustRootsDER: [try pki.caDER]
        ))
        let proxyPort = try await proxy.start(host: "127.0.0.1", port: 0)
        let caFile = FileManager.default.temporaryDirectory.appending(path: "pw-ca-\(UUID().uuidString).pem")
        try authority.certificatePEM.write(to: caFile, atomically: true, encoding: .utf8)
        return Setup(
            group: group,
            proxy: proxy,
            proxyPort: proxyPort,
            upstream: upstream,
            upstreamPort: try #require(upstream.localAddress?.port),
            accepted: accepted,
            caFile: caFile
        )
    }

    private func flows(_ count: Int, from proxy: NIOProxyServer) async throws -> [Flow] {
        var result: [Flow] = []
        for _ in 0..<count {
            result.append(try #require(await nextFlow(of: proxy.events, within: .seconds(10)).completed))
        }
        return result
    }

    @Test func curlHTTP2ThroughMITMToHTTP2Upstream() async throws {
        let setup = try await setUp(h2Upstream: true)
        let result = try await setup.curl(["/hello"])
        #expect(result.lines == ["2 200 https://localhost:\(setup.upstreamPort)/hello"])
        let flow = try #require(try await flows(1, from: setup.proxy).first)
        #expect(flow.request.httpVersion == "HTTP/2")
        #expect(flow.reason == .decrypted)
        #expect(String(decoding: flow.responseBody, as: UTF8.self) == "path=/hello")
        try await setup.shutdown()
    }

    @Test func clientAndUpstreamSocketsAreClosedAfterTenHTTP2Requests() async throws {
        let setup = try await setUp(h2Upstream: true)
        let ports = [setup.proxyPort, setup.upstreamPort]
        #expect(try await liveTCPSockets(onPorts: ports).isEmpty)
        for index in 1...10 {
            let result = try await setup.curl(["/leak\(index)"])
            #expect(result.lines == ["2 200 https://localhost:\(setup.upstreamPort)/leak\(index)"])
        }
        _ = try await flows(10, from: setup.proxy)
        var remaining = try await liveTCPSockets(onPorts: ports)
        for _ in 0..<30 where !remaining.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            remaining = try await liveTCPSockets(onPorts: ports)
        }
        #expect(remaining.isEmpty, "\(remaining.joined(separator: "\n"))")
        #expect(setup.accepted.value == 10)
        try await setup.shutdown()
    }

    @Test func parallelStreamsShareOneConnectionEachWay() async throws {
        let setup = try await setUp(h2Upstream: true)
        let paths = (1...5).map { "/p\($0)" }
        let result = try await setup.curl(paths, parallel: true)
        #expect(result.lines.count == 5)
        #expect(result.lines.allSatisfy { $0.hasPrefix("2 200 ") })
        let recorded = try await flows(5, from: setup.proxy)
        #expect(Set(recorded.map(\.request.url.path)) == Set(paths))
        #expect(Set(recorded.map(\.connectionID)).count == 1)
        #expect(recorded.allSatisfy { $0.request.httpVersion == "HTTP/2" })
        #expect(setup.accepted.value == 1)
        try await setup.shutdown()
    }

    @Test func http2ClientWithHTTP1Upstream() async throws {
        let setup = try await setUp(h2Upstream: false)
        let result = try await setup.curl(["/legacy", "/legacy2"])
        #expect(result.lines.allSatisfy { $0.hasPrefix("2 201 ") })
        #expect(result.lines.count == 2)
        let recorded = try await flows(2, from: setup.proxy)
        #expect(recorded.allSatisfy { $0.request.httpVersion == "HTTP/2" })
        #expect(recorded.allSatisfy { String(decoding: $0.responseBody, as: UTF8.self).contains("uri=/legacy") })
        try await setup.shutdown()
    }

    @Test func trailersAreForwarded() async throws {
        let setup = try await setUp(h2Upstream: true)
        let result = try await runCurl([
            "-s", "--http2", "--cacert", setup.caFile.path, "-x", "http://127.0.0.1:\(setup.proxyPort)",
            "-v", "-o", "/dev/null", "-H", "TE: trailers", "https://localhost:\(setup.upstreamPort)/grpc",
        ])
        let lowered = result.errorLines.map { $0.lowercased() }
        #expect(lowered.contains { $0.hasPrefix("< grpc-status: 0") })
        #expect(lowered.contains { $0.hasPrefix("< grpc-message: done") })
        _ = try await flows(1, from: setup.proxy)
        try await setup.shutdown()
    }

    @Test func upstreamResetAffectsOnlyThatStream() async throws {
        let setup = try await setUp(h2Upstream: true)
        let result = try await setup.curl(["/ok", "/reset"], parallel: true)
        #expect(result.lines.contains("2 200 https://localhost:\(setup.upstreamPort)/ok"))
        #expect(!result.lines.contains { $0.hasSuffix("/reset") && $0.contains(" 200 ") })
        let recorded = try await flows(2, from: setup.proxy)
        let reset = try #require(recorded.first { $0.request.url.path == "/reset" })
        let ok = try #require(recorded.first { $0.request.url.path == "/ok" })
        #expect(reset.failure != nil)
        #expect(ok.failure == nil)
        try await setup.shutdown()
    }

    @Test func upstreamGoAwayIsRecoveredOnTheNextRequest() async throws {
        let setup = try await setUp(h2Upstream: true, goAway: true)
        let result = try await setup.curl(["/first", "/second"])
        #expect(result.lines.count == 2)
        #expect(result.lines.allSatisfy { $0.hasPrefix("2 200 ") })
        _ = try await flows(2, from: setup.proxy)
        #expect(setup.accepted.value == 2)
        try await setup.shutdown()
    }

    @Test func rulesAndBreakpointsApplyToHTTP2Streams() async throws {
        let setup = try await setUp(h2Upstream: true)
        let base = "https://localhost:\(setup.upstreamPort)"
        await setup.proxy.updateRules(RuleSet(
            rules: [
                Rule(name: "mock", matcher: RuleMatcher(pattern: "\(base)/mock"), action: .mapLocal(MapLocalResponse(statusCode: 202, body: Data("from-rule".utf8)))),
                Rule(name: "deny", matcher: RuleMatcher(pattern: "\(base)/deny"), action: .block(.returnStatus(451))),
            ],
            breakpoints: [BreakpointRule(name: "bp", matcher: RuleMatcher(pattern: "\(base)/bp"), onRequest: false, onResponse: true)]
        ))
        let codes = try await setup.curl(["/mock", "/deny"])
        #expect(codes.lines == ["2 202 \(base)/mock", "2 451 \(base)/deny"])
        _ = try await flows(2, from: setup.proxy)

        async let edited = runCurl(["-s", "--http2", "--cacert", setup.caFile.path, "-x", "http://127.0.0.1:\(setup.proxyPort)", "\(base)/bp"])
        let hit = try #require(await nextHit(of: setup.proxy.breakpointHits))
        #expect(hit.phase == .response)
        await setup.proxy.resolveBreakpoint(hit.id, .resume(BreakpointEdit(body: Data("patched-h2".utf8))))
        #expect(try await edited.lines == ["patched-h2"])
        let flow = try #require(try await flows(1, from: setup.proxy).first)
        #expect(flow.request.httpVersion == "HTTP/2")
        #expect(flow.appliedRules.first?.kind == .breakpoint)
        try await setup.shutdown()
    }
}
