import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Persistence
import Testing
@testable import Presentation

struct CapturedRequest: Sendable {
    var method: String
    var uri: String
    var headers: [(String, String)]
    var body: Data
}

final class CaptureHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart
    private var head: NIOHTTP1.HTTPRequestHead?
    private var body = Data()
    private let onRequest: @Sendable (CapturedRequest) -> Void

    init(onRequest: @escaping @Sendable (CapturedRequest) -> Void) {
        self.onRequest = onRequest
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            self.head = head
            body = Data()
        case .body(var buffer):
            body.append(contentsOf: buffer.readBytes(length: buffer.readableBytes) ?? [])
        case .end:
            guard let head else { return }
            onRequest(CapturedRequest(method: head.method.rawValue, uri: head.uri, headers: head.headers.map { ($0.name, $0.value) }, body: body))
            var headers = HTTPHeaders()
            headers.add(name: "Content-Length", value: "2")
            context.write(wrapOutboundOut(.head(NIOHTTP1.HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))), promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(string: "ok")))), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        }
    }
}

final class CaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: CapturedRequest?
    func set(_ request: CapturedRequest) { lock.withLock { value = request } }
    func get() -> CapturedRequest? { lock.withLock { value } }
}

struct CurlTests {
    private func startCapture(_ box: CaptureBox, group: EventLoopGroup) async throws -> Channel {
        try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(CaptureHandler { box.set($0) })
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
    }

    private func run(_ command: String) async throws -> Int32 {
        let script = FileManager.default.temporaryDirectory.appending(path: "pw-curl-\(UUID().uuidString).sh")
        try Data((command + " -s -o /dev/null --max-time 10\n").utf8).write(to: script)
        defer { try? FileManager.default.removeItem(at: script) }
        return try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script.path]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }.value
    }

    private func flow(port: Int, method: String, headers: [HTTPHeader], body: Data) -> Flow {
        Flow(
            request: Domain.HTTPRequestHead(method: method, url: URL(string: "http://127.0.0.1:\(port)/v1/items?q=a%20b&x=1")!, headers: headers),
            response: nil,
            startedAt: Date(),
            duration: .zero,
            requestBodyBytes: body.count,
            responseBodyBytes: 0,
            requestBody: body,
            reason: .plainHTTP
        )
    }

    @Test func copiedCurlReplaysMethodHeadersAndTrickyBody() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let box = CaptureBox()
        let server = try await startCapture(box, group: group)
        let port = try #require(server.localAddress?.port)
        let body = Data("{\"a\":\"it's\",\"b\":\"line\nnext\\ttab\",\"c\":\"C:\\\\path\",\"d\":\"$HOME `id`\",\"e\":\"Tiếng Việt ✓\"}".utf8)
        let headers = [
            HTTPHeader(name: "Host", value: "127.0.0.1:\(port)"),
            HTTPHeader(name: "Content-Type", value: "application/json"),
            HTTPHeader(name: "X-Note", value: "it's \"quoted\" $PATH \\ ok"),
            HTTPHeader(name: "Connection", value: "keep-alive"),
            HTTPHeader(name: "Proxy-Connection", value: "keep-alive"),
            HTTPHeader(name: "Content-Length", value: "999"),
        ]
        let curl = CurlBuilder.make(flow(port: port, method: "PUT", headers: headers, body: body))
        #expect(curl.warning == nil)
        #expect(!curl.command.contains("Proxy-Connection"))
        #expect(try await run(curl.command) == 0)
        let request = try #require(box.get())
        #expect(request.method == "PUT")
        #expect(request.uri == "/v1/items?q=a%20b&x=1")
        #expect(request.body == body)
        #expect(request.headers.contains { $0.0 == "X-Note" && $0.1 == "it's \"quoted\" $PATH \\ ok" })
        #expect(request.headers.contains { $0.0 == "Content-Type" && $0.1 == "application/json" })
        #expect(!request.headers.contains { $0.0.lowercased() == "proxy-connection" })
        #expect(request.headers.first { $0.0.lowercased() == "content-length" }?.1 == String(body.count))
        try? await server.close()
        try? await group.shutdownGracefully()
    }

    @Test func binaryBodyGoesThroughTempFile() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let box = CaptureBox()
        let server = try await startCapture(box, group: group)
        let port = try #require(server.localAddress?.port)
        let body = Data([0, 1, 2, 0xFF, 0x27, 0x0A, 0x00, 0x80])
        let directory = FileManager.default.temporaryDirectory.appending(path: "pw-curl-\(UUID().uuidString)")
        let curl = CurlBuilder.make(flow(port: port, method: "POST", headers: [HTTPHeader(name: "Content-Type", value: "application/octet-stream")], body: body), bodyDirectory: directory)
        let file = try #require(curl.bodyFile)
        #expect(curl.command.contains("--data-binary '@" + file.path + "'"))
        #expect(try await run(curl.command) == 0)
        #expect(box.get()?.body == body)
        #expect(box.get()?.method == "POST")
        #expect(CurlBuilder.make(flow(port: port, method: "POST", headers: [], body: body), bodyDirectory: nil).warning != nil)
        try? await server.close()
        try? await group.shutdownGracefully()
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func getWithoutBodyHasNoMethodFlagAndHeadUsesHeadFlag() {
        let get = CurlBuilder.make(flow(port: 80, method: "GET", headers: [], body: Data()))
        #expect(!get.command.contains("-X"))
        let head = CurlBuilder.make(flow(port: 80, method: "HEAD", headers: [], body: Data()))
        #expect(head.command.contains("--head"))
        #expect(CurlBuilder.quote("a'b") == "$'a\\'b'")
        #expect(CurlBuilder.quote("plain text") == "'plain text'")
    }
}

@MainActor
struct SessionModelTests {
    private func populatedModel() -> WorkspaceModel {
        let model = WorkspaceModel()
        model.archiver = SessionArchiver(
            encode: { items in try HARCodec.encode(items.map { HARItem(flow: $0.flow, responseContent: $0.decodedResponse, pinned: $0.annotation.pinned, color: $0.annotation.mark?.rawValue, comment: $0.annotation.comment) }) },
            decode: { data in try HARCodec.decode(data).map { SessionItem(flow: $0.flow, annotation: FlowAnnotation(pinned: $0.pinned, mark: $0.color.flatMap(FlowMark.init(rawValue:)), comment: $0.comment)) } }
        )
        model.ingest(SampleFlows.events())
        return model
    }

    @Test func pinMarkAndCommentUpdateRecordsSidebarAndFilter() {
        let model = populatedModel()
        let ids = Array(model.store.records.prefix(3).map(\.id))
        model.togglePin(ids)
        model.setMark([ids[0]], .red)
        model.setComment(ids[1], "  kiểm lại giá  ")
        #expect(model.pinnedCount == 3)
        #expect(model.store.record(id: ids[0])?.annotation.mark == .red)
        #expect(model.store.record(id: ids[1])?.annotation.comment == "kiểm lại giá")
        model.filter.scope = .pinned
        #expect(model.visible.map(\.id) == ids)
        model.togglePin([ids[0]])
        #expect(model.pinnedCount == 2)
        model.setComment(ids[1], "   ")
        #expect(model.store.record(id: ids[1])?.annotation.comment == nil)
    }

    @Test func exportScopesAndRoundTripThroughHAR() throws {
        let model = populatedModel()
        let all = model.store.records
        model.selectedIDs = [all[1].id, all[4].id]
        model.selection = all[4].id
        model.setMark([all[1].id], .purple)
        model.setComment(all[4].id, "lỗi TLS")
        model.togglePin([all[4].id])
        #expect(model.records(for: .selected).map(\.id) == [all[1].id, all[4].id])
        model.filter.toggle(.status(.s4xx))
        let filteredCount = model.visible.count
        #expect(model.records(for: .filtered).count == filteredCount)
        #expect(model.records(for: .all).count == all.count)
        model.filter.clear()

        let data = try model.exportData(.all)
        let reopened = WorkspaceModel()
        reopened.archiver = model.archiver
        try reopened.openSession(data, name: "phien.har")
        #expect(reopened.isReadOnly)
        #expect(!reopened.isRecording)
        #expect(reopened.documentName == "phien.har")
        #expect(reopened.totalCount == all.count)
        for original in all {
            let back = try #require(reopened.store.record(id: original.id))
            #expect(back.flow.request.method == original.flow.request.method)
            #expect(back.flow.request.url == original.flow.request.url)
            #expect(back.flow.response?.statusCode == original.flow.response?.statusCode)
            #expect(back.flow.reason == original.flow.reason)
            #expect(back.flow.failureCode == original.flow.failureCode)
            #expect(back.flow.client == original.flow.client)
            #expect(back.annotation == model.store.record(id: original.id)?.annotation)
        }
        let gzipFlow = try #require(reopened.store.records.first { $0.flow.request.url.path == "/gzip" })
        #expect(String(decoding: gzipFlow.flow.responseBody, as: UTF8.self) == "{\"hello\":\"gzip\"}")
    }

    @Test func clipboardTextsAreUsable() {
        let model = populatedModel()
        let order = model.store.records.first { $0.flow.request.url.path == "/v1/orders" }!
        #expect(CurlBuilder.requestHeadersText(order.flow).contains("Content-Type: application/json"))
        #expect(FlowClipboard.responseBodyText(order).text.contains("\"id\":2340"))
        let gzip = model.store.records.first { $0.flow.request.url.path == "/gzip" }!
        #expect(FlowClipboard.responseBodyText(gzip).text == "{\"hello\":\"gzip\"}")
        let image = model.store.records.first { $0.flow.request.url.path == "/img/hero.png" }!
        #expect(FlowClipboard.responseBodyText(image).warning != nil)
        let tunnel = model.store.records.first { $0.isConnect }!
        #expect(FlowClipboard.curlText([tunnel]).warning != nil)
    }

    @Test func recentSessionsDedupeAndLimit() throws {
        let defaults = try #require(UserDefaults(suiteName: "pw-recent-\(UUID().uuidString)"))
        for index in 0..<10 { RecentSessions.add(URL(fileURLWithPath: "/tmp/\(index).har"), defaults) }
        RecentSessions.add(URL(fileURLWithPath: "/tmp/3.har"), defaults)
        let list = RecentSessions.list(defaults)
        #expect(list.count == RecentSessions.limit)
        #expect(list.first?.path == "/tmp/3.har")
        #expect(list.filter { $0.path == "/tmp/3.har" }.count == 1)
    }
}
