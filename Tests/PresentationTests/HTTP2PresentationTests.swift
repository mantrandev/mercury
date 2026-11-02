import Domain
import Foundation
import Persistence
import Testing
@testable import Presentation

struct HTTP2PresentationTests {
    private func h2Flow(connection: UUID = UUID(), path: String = "/v1/items?page=2", status: Int = 200) -> Flow {
        Flow(
            connectionID: connection,
            request: Domain.HTTPRequestHead(method: "GET", url: URL(string: "https://api.acme.dev:8443" + path)!, headers: [HTTPHeader(name: "accept", value: "application/json"), HTTPHeader(name: "user-agent", value: "x")], httpVersion: "HTTP/2"),
            response: HTTPResponseHead(statusCode: status, headers: [HTTPHeader(name: "content-type", value: "application/json")]),
            startedAt: Date(timeIntervalSince1970: 0), duration: .milliseconds(5), requestBodyBytes: 0, responseBodyBytes: 2,
            responseBody: Data("{}".utf8), reason: .decrypted
        )
    }

    @Test func protocolIsDerivedAndFilterable() {
        let h2 = FlowRecord(number: 1, flow: h2Flow(), isCompleted: true)
        let h1 = FlowRecord(number: 2, flow: makeFlow(), isCompleted: true)
        let h10 = FlowRecord(number: 3, flow: Flow(request: Domain.HTTPRequestHead(method: "GET", url: URL(string: "http://a/")!, headers: [], httpVersion: "HTTP/1.0"), response: nil, startedAt: Date(), duration: .zero, requestBodyBytes: 0, responseBodyBytes: 0, reason: .plainHTTP), isCompleted: false)
        #expect(h2.httpProtocol == .h2)
        #expect(h1.httpProtocol == .h1)
        #expect(h10.httpProtocol == .h1)
        let onlyH2 = FilterState(tokens: [.httpProtocol(.h2)])
        #expect(onlyH2.matches(h2) && !onlyH2.matches(h1))
        let both = FilterState(tokens: [.httpProtocol(.h1), .httpProtocol(.h2)])
        #expect(both.matches(h1) && both.matches(h2))
        let combined = FilterState(tokens: [.httpProtocol(.h2), .scheme(.http)])
        #expect(!combined.matches(h2))
        #expect(FilterToken.httpProtocol(.h2).label == "h2")
    }

    @Test func rawH2ShowsPseudoHeadersInOrder() {
        let flow = h2Flow()
        let request = MessageParsing.rawRequest(flow).components(separatedBy: "\n")
        #expect(Array(request.prefix(6)) == [":method: GET", ":path: /v1/items?page=2", ":authority: api.acme.dev:8443", ":scheme: https", "accept: application/json", "user-agent: x"])
        let response = MessageParsing.rawResponse(flow)?.components(separatedBy: "\n")
        #expect(response?.prefix(2) == [":status: 200", "content-type: application/json"])
        let h10 = Flow(request: Domain.HTTPRequestHead(method: "GET", url: URL(string: "http://a/x")!, headers: [], httpVersion: "HTTP/1.0"), response: HTTPResponseHead(statusCode: 204, headers: []), startedAt: Date(), duration: .zero, requestBodyBytes: 0, responseBodyBytes: 0, reason: .plainHTTP)
        #expect(MessageParsing.rawRequest(h10).hasPrefix("GET /x HTTP/1.0\n"))
        #expect(MessageParsing.rawResponse(h10)?.hasPrefix("HTTP/1.0 204 No Content") == true)
    }

    @Test func harWritesAndReadsHTTPVersion() throws {
        let data = try HARCodec.encode([HARItem(flow: h2Flow()), HARItem(flow: makeFlow())])
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try #require((json["log"] as? [String: Any])?["entries"] as? [[String: Any]])
        #expect((entries[0]["request"] as? [String: Any])?["httpVersion"] as? String == "HTTP/2")
        #expect((entries[0]["response"] as? [String: Any])?["httpVersion"] as? String == "HTTP/2")
        #expect((entries[1]["request"] as? [String: Any])?["httpVersion"] as? String == "HTTP/1.1")
        let decoded = try HARCodec.decode(data)
        #expect(decoded.map(\.flow.request.httpVersion) == ["HTTP/2", "HTTP/1.1"])
        let chrome = Data(#"{"log":{"version":"1.2","creator":{"name":"x","version":"1"},"entries":[{"startedDateTime":"2024-01-01T00:00:00.000Z","time":1,"request":{"method":"GET","url":"https://a.dev/","httpVersion":"h2","headers":[],"queryString":[],"cookies":[],"headersSize":-1,"bodySize":0},"response":{"status":200,"statusText":"OK","httpVersion":"h2","headers":[],"cookies":[],"content":{"size":0,"mimeType":""},"redirectURL":"","headersSize":-1,"bodySize":0},"cache":{},"timings":{"send":0,"wait":1,"receive":0}}]}}"#.utf8)
        #expect(try HARCodec.decode(chrome).first?.flow.request.httpVersion == "HTTP/2")
    }

    @Test @MainActor func streamsOnSameConnectionAreNumbered() {
        let model = WorkspaceModel()
        let connection = UUID()
        let flows = [h2Flow(connection: connection, path: "/a"), h2Flow(path: "/other"), h2Flow(connection: connection, path: "/b"), h2Flow(connection: connection, path: "/c")]
        model.ingest(flows.map { .completed($0) })
        let third = try! #require(model.store.record(id: flows[3].id))
        let summary = model.connectionSummary(for: third)
        #expect(summary.flowCount == 3)
        #expect(summary.position == 3)
        #expect(summary.firstNumber == 1)
        #expect(PWSemantic.streamText(position: 3, connection: "c-ab12", firstNumber: 1) == "Stream 3 trên kết nối c-ab12, dùng lại bắt tay của flow #1.")
        #expect(PWSemantic.streamText(position: 1, connection: "c-ab12", firstNumber: nil) == "Stream 1 trên kết nối c-ab12.")
    }
}
