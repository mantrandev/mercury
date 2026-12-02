import Domain
import Foundation
import Presentation
import Testing

struct FilterStateTests {
    private func record(_ flow: Flow, number: Int = 1) -> FlowRecord {
        FlowRecord(number: number, flow: flow, isCompleted: true)
    }

    private let json = [HTTPHeader(name: "Content-Type", value: "application/json")]

    @Test func emptyFilterMatchesEverything() {
        #expect(FilterState().matches(record(makeFlow())))
        #expect(!FilterState().isActive)
    }

    @Test func tokensInSameGroupAreOrAcrossGroupsAreAnd() {
        let ok = record(makeFlow(url: "https://api.acme.dev/v1", status: 200, responseHeaders: json, reason: .decrypted))
        let notFound = record(makeFlow(url: "https://api.acme.dev/v2", status: 404, responseHeaders: json, reason: .decrypted))
        let plain = record(makeFlow(url: "http://example.com/", status: 404))
        var filter = FilterState(tokens: [.status(.s2xx), .status(.s4xx)])
        #expect(filter.matches(ok) && filter.matches(notFound) && filter.matches(plain))
        filter.toggle(.content(.json))
        #expect(filter.matches(ok) && filter.matches(notFound) && !filter.matches(plain))
        filter.scheme = .http
        #expect(!filter.matches(ok))
        filter.scheme = .https
        #expect(filter.matches(ok) && !filter.matches(plain))
        filter.toggle(.content(.json))
        #expect(!filter.contains(.content(.json)))
    }

    @Test func errorTunnelAndScopeTokens() {
        let tunnel = record(makeFlow(method: "CONNECT", url: "https://maps.apple.com:443", status: nil, reason: .tunneledNotInSSLList))
        let tlsError = record(makeFlow(method: "CONNECT", url: "https://pay.bank.com:443", status: nil, reason: .clientRejectedCertificate, failure: "client không tin CA (unknown_ca)", failureCode: "unknown_ca"))
        let fine = record(makeFlow(url: "http://cdn.apple.com/a.png"))
        #expect(FilterState(tokens: [.pipeline(.tunnel)]).matches(tunnel))
        #expect(!FilterState(tokens: [.pipeline(.tunnel)]).matches(fine))
        #expect(FilterState(tokens: [.status(.error)]).matches(tlsError))
        #expect(!FilterState(tokens: [.status(.error)]).matches(tunnel))
        var scoped = FilterState()
        scoped.scope = .domain("apple.com")
        #expect(scoped.matches(tunnel) && scoped.matches(fine) && !scoped.matches(tlsError))
        scoped.scope = .host("cdn.apple.com")
        #expect(scoped.tokens.count == 1)
        #expect(!scoped.matches(tunnel) && scoped.matches(fine))
        scoped.scope = .all
        #expect(scoped.tokens.isEmpty)
    }

    @Test func searchTextSupportsPrefixes() {
        let post = record(makeFlow(method: "POST", url: "https://api.acme.dev/v1/orders?id=7", status: 201, reason: .decrypted))
        #expect(FilterState(searchText: "orders").matches(post))
        #expect(FilterState(searchText: "ORDERS").matches(post))
        #expect(FilterState(searchText: "method:post host:acme").matches(post))
        #expect(!FilterState(searchText: "method:get").matches(post))
        #expect(FilterState(searchText: "status:2xx").matches(post))
        #expect(FilterState(searchText: "status:201").matches(post))
        #expect(!FilterState(searchText: "status:4xx").matches(post))
        #expect(!FilterState(searchText: "orders missing").matches(post))
    }
}

struct BodyDecoderTests {
    private let expectedRepeat = String(repeating: "abcabc", count: 40)

    @Test func gunzip() throws {
        let small = Data(base64Encoded: "H4sIAJG45moAA6tWykjNyclXslJKr8osUKoFAPZPBW8QAAAA")!
        #expect(String(decoding: try BodyDecoder.decode(small, encoding: "gzip"), as: UTF8.self) == "{\"hello\":\"gzip\"}")
        let repeated = Data(base64Encoded: "H4sIAJW45moAA0tMSk4cSQgAoGgkz/AAAAA=")!
        #expect(String(decoding: try BodyDecoder.decode(repeated, encoding: "gzip"), as: UTF8.self) == expectedRepeat)
    }

    @Test func zlibDeflate() throws {
        let data = Data(base64Encoded: "eJyrVspIzcnJV7JSSklNy0ksSVWqBQBBvAak")!
        let headers = [HTTPHeader(name: "content-encoding", value: "deflate")]
        #expect(String(decoding: try BodyDecoder.decode(data, headers: headers), as: UTF8.self) == "{\"hello\":\"deflate\"}")
    }

    @Test func rawDeflate() throws {
        let zlib = Data(base64Encoded: "eJyrVspIzcnJV7JSSklNy0ksSVWqBQBBvAak")!
        let raw = zlib.dropFirst(2)
        #expect(String(decoding: try BodyDecoder.decode(Data(raw), encoding: "deflate"), as: UTF8.self) == "{\"hello\":\"deflate\"}")
    }

    @Test func brotli() throws {
        let small = Data(base64Encoded: "jw6AeyJoZWxsbyI6ImJyb3RsaSIsIm4iOlsxLDIsM119Aw==")!
        #expect(String(decoding: try BodyDecoder.decode(small, encoding: "br"), as: UTF8.self) == "{\"hello\":\"brotli\",\"n\":[1,2,3]}")
        let repeated = Data(base64Encoded: "H+8A+CXDxMZisyDgpAE=")!
        let headers = [HTTPHeader(name: "Content-Encoding", value: "br")]
        #expect(String(decoding: try BodyDecoder.decode(repeated, headers: headers), as: UTF8.self) == expectedRepeat)
    }

    @Test func identityAndMissingHeaderPassThrough() throws {
        let data = Data("plain".utf8)
        #expect(try BodyDecoder.decode(data, headers: []) == data)
        #expect(try BodyDecoder.decode(data, encoding: "identity") == data)
    }

    @Test func malformedAndUnknownThrow() {
        #expect(throws: BodyDecodingError.self) { try BodyDecoder.decode(Data("nope".utf8), encoding: "gzip") }
        #expect(throws: BodyDecodingError.unsupportedEncoding("zstd")) { try BodyDecoder.decode(Data("x".utf8), encoding: "zstd") }
        let truncated = Data(base64Encoded: "H4sIAJW45moAA0tMSk4cSQgAoGgkz/AAAAA=")!.prefix(14)
        #expect(throws: BodyDecodingError.self) { try BodyDecoder.decode(Data(truncated), encoding: "gzip") }
    }
}

struct MessageParsingTests {
    @Test func queryItemsArePercentDecoded() {
        let items = MessageParsing.queryItems(of: URL(string: "https://a.dev/s?q=hello%20world&page=2&flag")!)
        #expect(items.map(\.key) == ["q", "page", "flag"])
        #expect(items.map(\.value) == ["hello world", "2", ""])
        #expect(MessageParsing.queryItems(of: URL(string: "https://a.dev/")!).isEmpty)
    }

    @Test func requestCookiesSplitAcrossHeaders() {
        let headers = [
            HTTPHeader(name: "Cookie", value: "sid=abc; theme=dark"),
            HTTPHeader(name: "cookie", value: "token=x=y"),
        ]
        let cookies = MessageParsing.requestCookies(headers)
        #expect(cookies.map(\.key) == ["sid", "theme", "token"])
        #expect(cookies.map(\.value) == ["abc", "dark", "x=y"])
    }

    @Test func responseCookiesKeepAttributes() {
        let headers = [
            HTTPHeader(name: "Set-Cookie", value: "sid=abc; Path=/; HttpOnly"),
            HTTPHeader(name: "Set-Cookie", value: "lang=vi"),
        ]
        let cookies = MessageParsing.responseCookies(headers)
        #expect(cookies.count == 2)
        #expect(cookies[0].name == "sid" && cookies[0].value == "abc")
        #expect(cookies[0].attributes == ["Path=/", "HttpOnly"])
        #expect(cookies[1].attributes.isEmpty)
    }

    @Test func rawRequestAndResponse() {
        let flow = makeFlow(
            method: "POST",
            url: "http://example.com/a?b=1",
            status: 404,
            requestHeaders: [HTTPHeader(name: "Host", value: "example.com")],
            responseHeaders: [HTTPHeader(name: "Content-Length", value: "0")]
        )
        #expect(MessageParsing.rawRequest(flow).hasPrefix("POST /a?b=1 HTTP/1.1\nHost: example.com\n\n"))
        #expect(MessageParsing.rawResponse(flow)?.hasPrefix("HTTP/1.1 404 Not Found\nContent-Length: 0") == true)
    }

    @Test func bodyKindAndJSONTree() throws {
        let data = Data("{\"b\":[1,true,null],\"a\":\"x\"}".utf8)
        #expect(BodyInspector.kind(of: data, contentType: nil) == .json)
        #expect(BodyInspector.kind(of: Data([0x89, 0x50, 0x4E, 0x47]), contentType: "image/png") == .image)
        #expect(BodyInspector.kind(of: Data([0, 1, 2, 0xFF]), contentType: nil) == .binary)
        let root = try #require(JSONNode.parse(data))
        #expect(root.children?.map(\.key) == ["a", "b"])
        #expect(root.children?[1].children?.map(\.summary) == ["1", "true", "null"])
        #expect(BodyInspector.hexDump(Data("AB".utf8)) == ["00000000  41 42" + String(repeating: " ", count: 42) + "  |AB|"])
    }
}

@MainActor
struct WorkspaceModelTests {
    @Test func ingestMergesStartedAndCompleted() {
        let model = WorkspaceModel()
        let id = UUID()
        model.ingest([.started(makeFlow(id: id, status: nil))])
        #expect(model.visible.count == 1)
        #expect(model.visible[0].isCompleted == false)
        model.ingest([.completed(makeFlow(id: id, status: 200))])
        #expect(model.visible.count == 1)
        #expect(model.visible[0].isCompleted)
        #expect(model.newFlowCount == 1)
    }

    @Test func pauseBlocksNewFlowsButKeepsUpdates() {
        let model = WorkspaceModel()
        let id = UUID()
        model.ingest([.started(makeFlow(id: id, status: nil))])
        model.toggleRecording()
        model.ingest([.completed(makeFlow(id: id, status: 200)), .completed(makeFlow()), .completed(makeFlow())])
        #expect(model.totalCount == 1)
        #expect(model.store.record(id: id)?.isCompleted == true)
        #expect(model.skippedWhilePaused == 2)
        model.toggleRecording()
        model.ingest([.completed(makeFlow())])
        #expect(model.totalCount == 2)
    }

    @Test func clearSessionAndFilterAndSidebar() {
        let model = WorkspaceModel()
        model.ingest([
            .completed(makeFlow(url: "https://api.acme.dev/a", status: 500, reason: .decrypted)),
            .completed(makeFlow(url: "https://cdn.acme.dev/b", status: 200, reason: .decrypted)),
            .completed(makeFlow(method: "CONNECT", url: "https://maps.apple.com:443", status: nil, reason: .tunneledNotInSSLList)),
        ])
        #expect(model.domainGroups.map(\.domain) == ["acme.dev", "apple.com"])
        #expect(model.domainGroups[0].count == 2 && model.domainGroups[0].errorCount == 1)
        #expect(model.errorCount == 1 && model.tunnelCount == 1)
        model.filter.scope = .tunnels
        #expect(model.visible.count == 1)
        model.filter.scope = .domain("acme.dev")
        model.filter.toggle(.status(.s5xx))
        #expect(model.visible.count == 1)
        model.selection = model.visible[0].id
        model.clearSession()
        #expect(model.totalCount == 0 && model.visible.isEmpty && model.selection == nil)
    }

    @Test func streamIsBatchedIntoModel() async throws {
        let model = WorkspaceModel(batchInterval: .milliseconds(20))
        let (stream, continuation) = AsyncStream.makeStream(of: FlowEvent.self)
        model.consume(stream)
        let id = UUID()
        continuation.yield(.started(makeFlow(id: id, status: nil)))
        continuation.yield(.completed(makeFlow(id: id, status: 204)))
        continuation.yield(.completed(makeFlow()))
        for _ in 0..<100 where model.totalCount < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.totalCount == 2)
        #expect(model.store.record(id: id)?.flow.response?.statusCode == 204)
        continuation.finish()
    }
}

@MainActor
struct IncrementalFilterTests {
    @Test func incrementalVisibleMatchesFullRecompute() {
        var generator = SystemRandomNumberGenerator()
        let model = WorkspaceModel(store: FlowStore(maxFlows: 300))
        model.filter.tokens = [.status(.s2xx), .status(.s5xx)]
        var pending: [UUID] = []
        for _ in 0..<60 {
            var batch: [FlowEvent] = []
            for _ in 0..<15 {
                if !pending.isEmpty && Bool.random(using: &generator) {
                    let id = pending.removeFirst()
                    let status = [200, 404, 500, 302].randomElement(using: &generator)!
                    batch.append(.completed(makeFlow(id: id, status: status)))
                } else {
                    let id = UUID()
                    pending.append(id)
                    batch.append(.started(makeFlow(id: id, status: nil)))
                }
            }
            model.ingest(batch)
            let expected = model.store.records.filter(model.filter.matches)
            #expect(model.visible.map(\.id) == expected.map(\.id))
            #expect(model.visible.map(\.revision) == expected.map(\.revision))
        }
    }
}

struct MenuBarContentTests {
    @Test func statusTextNamesTheAddressAndRecordingState() {
        #expect(MenuBarContent.statusText(.running(host: "127.0.0.1", port: 9090), isRecording: true) == "Đang ghi · 127.0.0.1:9090")
        #expect(MenuBarContent.statusText(.running(host: "127.0.0.1", port: 9090), isRecording: false) == "Tạm dừng ghi · 127.0.0.1:9090")
        #expect(MenuBarContent.statusText(.stopped, isRecording: true) == "Proxy đã dừng")
    }
}
