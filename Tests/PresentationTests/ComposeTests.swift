import Certificates
import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import ProxyEngine
import Security
import Testing
@testable import Presentation

@MainActor
struct ComposeTests {
    private func startCapture(_ box: CaptureBox, group: EventLoopGroup) async throws -> Channel {
        try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.configureHTTPServerPipeline()
                    try pipeline.addHandler(CaptureHandler { box.set($0) })
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
    }

    private func runningPort(_ model: WorkspaceModel) async throws -> Int {
        for _ in 0..<400 {
            if case .running(_, let port) = model.proxyState { return port }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CancellationError()
    }

    private func waitForSelection(_ model: WorkspaceModel, completed: Bool = true) async throws -> FlowRecord? {
        for _ in 0..<500 {
            if let id = model.selection, let record = model.store.record(id: id), record.isCompleted || !completed { return record }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private func value(_ name: String, in request: CapturedRequest?) -> String? {
        request?.headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }

    @Test func editedHeaderReachesUpstreamAndNewFlowIsSelected() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let box = CaptureBox()
        let upstream = try await startCapture(box, group: group)
        let upstreamPort = try #require(upstream.localAddress?.port)
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        model.start(patterns: [], host: "127.0.0.1", port: 0) { _ in NIOProxyServer() }
        _ = try await runningPort(model)
        let compose = ComposeModel()
        model.attach(compose)

        let original = Flow(
            request: Domain.HTTPRequestHead(method: "POST", url: URL(string: "http://127.0.0.1:\(upstreamPort)/v1/items?q=1")!, headers: [
                HTTPHeader(name: "Host", value: "127.0.0.1:\(upstreamPort)"),
                HTTPHeader(name: "X-Token", value: "old"),
                HTTPHeader(name: "Content-Type", value: "application/json"),
                HTTPHeader(name: "Content-Length", value: "9"),
            ]),
            response: nil, startedAt: Date(), duration: .zero, requestBodyBytes: 9, responseBodyBytes: 0,
            requestBody: Data("{\"a\":1}".utf8), reason: .plainHTTP
        )
        compose.load(original.self)
        #expect(compose.draft.bodyMode == .json)
        #expect(!compose.draft.headers.contains { $0.name == "Host" || $0.name == "Content-Length" })
        let index = try #require(compose.draft.headers.firstIndex { $0.name == "X-Token" })
        compose.draft.headers[index].value = "new-value"
        compose.draft.headers.append(ComposeHeader(name: "X-Added", value: "yes"))
        compose.draft.headers.append(ComposeHeader(name: "X-Disabled", value: "no", isEnabled: false))

        let outcome = await compose.send()
        #expect(outcome == .response(status: 200, bytes: 2, milliseconds: { if case .response(_, _, let ms) = outcome { ms } else { -1 } }()))
        let captured = box.get()
        #expect(captured?.method == "POST")
        #expect(captured?.uri == "/v1/items?q=1")
        #expect(value("X-Token", in: captured) == "new-value")
        #expect(value("X-Added", in: captured) == "yes")
        #expect(value("X-Disabled", in: captured) == nil)
        #expect((try? JSONSerialization.jsonObject(with: captured?.body ?? Data()) as? [String: Int]) == ["a": 1])

        let selected = try await waitForSelection(model)
        #expect(HeaderLookup.value("X-Token", in: selected?.flow.request.headers ?? []) == "new-value")
        #expect(selected?.pathAndQuery == "/v1/items?q=1")
        #expect(selected?.host == "localhost.")
        #expect(compose.note == ComposeSender.loopbackNote)
        #expect(compose.history.count == 1)
        #expect(compose.history.first?.outcome == outcome)

        box.set(CapturedRequest(method: "", uri: "", headers: [], body: Data()))
        let previous = model.selection
        model.repeatFlows([try #require(previous)])
        for _ in 0..<500 where model.selection == previous { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.selection != previous)
        #expect(value("X-Token", in: box.get()) == "new-value")
        #expect(box.get()?.body == Data("{\"a\":1}".utf8) || (try? JSONSerialization.jsonObject(with: box.get()?.body ?? Data()) as? [String: Int]) == ["a": 1])
        #expect(compose.history.count == 2)

        await model.stop()
        try? await upstream.close()
        try? await group.shutdownGracefully()
    }

    @Test func httpsComposeGoesThroughProxyAndSelectsConnectFlow() async throws {
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        model.start(patterns: [], host: "127.0.0.1", port: 0) { _ in NIOProxyServer() }
        _ = try await runningPort(model)
        let compose = ComposeModel()
        model.attach(compose)
        compose.draft.url = "https://pw-nohost.invalid/x"
        if case .failed(let message) = await compose.send() {
            #expect(message == ComposeSender.proxyConnectFailure)
        } else {
            Issue.record("expected failure")
        }
        let selected = try await waitForSelection(model)
        #expect(selected?.isConnect == true)
        #expect(selected?.host == "pw-nohost.invalid")
        await model.stop()
    }

    @Test func sessionTrustAcceptsLeafFromAppCAOnlyWithAnchors() throws {
        let authority = try CertificateAuthority.makeInMemory()
        let leaf = try authority.leafCertificate(for: "api.example.test")
        func makeTrust() throws -> SecTrust {
            let chain = leaf.certificateChainDER.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            var trust: SecTrust?
            #expect(SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateSSL(true, "api.example.test" as CFString), &trust) == errSecSuccess)
            return try #require(trust)
        }
        #expect(ComposeSessionDelegate.trusts(try makeTrust(), anchors: [try authority.certificateDER]))
        #expect(!ComposeSessionDelegate.trusts(try makeTrust(), anchors: []))
        #expect(!ComposeSessionDelegate.trusts(try makeTrust(), anchors: [try CertificateAuthority.makeInMemory().certificateDER]))
    }

    @Test func draftValidationAndJSONFormatting() throws {
        var draft = ComposeDraft()
        draft.url = "not a url"
        #expect(throws: ComposeError.self) { try draft.makeRequest() }
        draft.url = "https://api.example.com/x"
        draft.bodyMode = .json
        draft.bodyText = "{\"a\":[1,2]}"
        try draft.formatJSON()
        #expect(draft.bodyText.contains("\n"))
        let request = try draft.makeRequest()
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        draft.bodyText = "{broken"
        #expect(throws: ComposeError.invalidJSON) { try draft.makeRequest() }
        draft.bodyMode = .file
        draft.bodyFile = nil
        #expect(throws: ComposeError.missingFile) { try draft.makeRequest() }
        draft.timeout = 0.2
        draft.bodyMode = .text
        #expect(try draft.makeRequest().timeoutInterval == 1)
        #expect(ComposeSender.certificatesDER(pem: "x\n-----BEGIN CERTIFICATE-----\nAAEC\n-----END CERTIFICATE-----\n-----BEGIN CERTIFICATE-----\nAwQ=\n-----END CERTIFICATE-----") == [Data([0, 1, 2]), Data([3, 4])])
    }

    @Test func binaryBodyLoadsAsFileAndTargetMatchesDefaultPort() throws {
        let flow = Flow(
            request: Domain.HTTPRequestHead(method: "PUT", url: URL(string: "https://example.com")!, headers: []),
            response: nil, startedAt: Date(), duration: .zero, requestBodyBytes: 3, responseBodyBytes: 0,
            requestBody: Data([0xFF, 0x00, 0xFE]), reason: .decrypted
        )
        let draft = ComposeDraft(flow: flow)
        #expect(draft.bodyMode == .file)
        let file = try #require(draft.bodyFile)
        #expect(try Data(contentsOf: file) == Data([0xFF, 0x00, 0xFE]))
        let target = try #require(ComposeTarget(request: try draft.makeRequest()))
        #expect(target.port == 443)
        #expect(target.pathAndQuery == "/")
        let record = FlowRecord(number: 1, flow: flow, isCompleted: true)
        #expect(target.matches(record))
        try? FileManager.default.removeItem(at: file)
    }
}
