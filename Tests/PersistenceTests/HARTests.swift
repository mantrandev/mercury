import Domain
import Foundation
import Persistence
import Testing

struct HARTests {
    private func sampleFlow() -> Flow {
        Flow(
            id: UUID(),
            connectionID: UUID(),
            request: HTTPRequestHead(
                method: "POST",
                url: URL(string: "https://api.acme.dev/v1/orders?source=web&x=1")!,
                headers: [
                    HTTPHeader(name: "Host", value: "api.acme.dev"),
                    HTTPHeader(name: "Content-Type", value: "application/json"),
                    HTTPHeader(name: "Cookie", value: "sid=8f2c; theme=dark"),
                ],
                rawURL: "/v1/orders?source=web&x=1"
            ),
            response: HTTPResponseHead(statusCode: 201, headers: [
                HTTPHeader(name: "Content-Type", value: "application/json"),
                HTTPHeader(name: "Set-Cookie", value: "sid=8f2c; Path=/; HttpOnly; Secure"),
            ]),
            startedAt: Date(timeIntervalSince1970: 1_793_520_000.25),
            duration: .milliseconds(240),
            requestBodyBytes: 17,
            responseBodyBytes: 12,
            requestBody: Data("{\"qty\":2,\"a\":\"é\"}".utf8),
            responseBody: Data("{\"id\":2340}\n".utf8),
            stages: [
                PipelineStage(kind: .accept, outcome: .passed, detail: "127.0.0.1:52160"),
                PipelineStage(kind: .upstream, outcome: .passed, detail: "api.acme.dev:443", duration: .milliseconds(236)),
            ],
            reason: .decrypted,
            client: ClientApp(pid: 4012, name: "Brave Browser Helper", bundleIdentifier: "com.brave.Browser", bundlePath: "/Applications/Brave Browser.app")
        )
    }

    @Test func roundTripKeepsFlowFieldsAndAnnotations() throws {
        let flow = sampleFlow()
        let data = try HARCodec.encode([HARItem(flow: flow, pinned: true, color: "purple", comment: "đơn hàng lỗi giá")])
        let items = try HARCodec.decode(data)
        #expect(items.count == 1)
        let back = items[0]
        #expect(back.pinned && back.color == "purple" && back.comment == "đơn hàng lỗi giá")
        #expect(back.flow.id == flow.id)
        #expect(back.flow.connectionID == flow.connectionID)
        #expect(back.flow.request == flow.request)
        #expect(back.flow.response == flow.response)
        #expect(back.flow.requestBody == flow.requestBody)
        #expect(back.flow.responseBody == flow.responseBody)
        #expect(back.flow.startedAt == flow.startedAt)
        #expect(back.flow.durationMilliseconds == 240)
        #expect(back.flow.reason == .decrypted)
        #expect(back.flow.stages == flow.stages)
        #expect(back.flow.client == flow.client)
    }

    @Test func exportedJSONHasHAR12Shape() throws {
        let data = try HARCodec.encode([HARItem(flow: sampleFlow())])
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let log = try #require(json["log"] as? [String: Any])
        #expect(log["version"] as? String == "1.2")
        let entry = try #require((log["entries"] as? [[String: Any]])?.first)
        let request = try #require(entry["request"] as? [String: Any])
        #expect((request["queryString"] as? [[String: String]])?.map { $0["name"]! } == ["source", "x"])
        #expect((request["cookies"] as? [[String: Any]])?.count == 2)
        #expect((request["postData"] as? [String: Any])?["text"] as? String == "{\"qty\":2,\"a\":\"é\"}")
        let response = try #require(entry["response"] as? [String: Any])
        let cookie = try #require((response["cookies"] as? [[String: Any]])?.first)
        #expect(cookie["path"] as? String == "/" && cookie["httpOnly"] as? Bool == true && cookie["secure"] as? Bool == true)
        let timings = try #require(entry["timings"] as? [String: Any])
        #expect(timings["wait"] as? Double == 240 && timings["send"] as? Double == 0)
        #expect(entry["_proxyWoman"] != nil)
    }

    @Test func binaryBodiesUseBase64() throws {
        var flow = sampleFlow()
        flow = Flow(id: flow.id, request: flow.request, response: flow.response, startedAt: flow.startedAt, duration: flow.duration, requestBodyBytes: 4, responseBodyBytes: 4, requestBody: Data([0, 1, 2, 255]), responseBody: Data([0x89, 0x50, 0x4E, 0x47]), reason: .decrypted)
        let data = try HARCodec.encode([HARItem(flow: flow)])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"encoding\" : \"base64\""))
        #expect(text.contains("\"_encoding\" : \"base64\""))
        let back = try HARCodec.decode(data)[0]
        #expect(back.flow.requestBody == Data([0, 1, 2, 255]))
        #expect(back.flow.responseBody == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func decodedContentReplacesCompressedBodyAndDropsContentEncoding() throws {
        let gzipped = Data(base64Encoded: "H4sIAJG45moAA6tWykjNyclXslJKr8osUKoFAPZPBW8QAAAA")!
        let flow = Flow(request: HTTPRequestHead(method: "GET", url: URL(string: "http://httpbin.org/gzip")!, headers: []), response: HTTPResponseHead(statusCode: 200, headers: [HTTPHeader(name: "Content-Encoding", value: "gzip"), HTTPHeader(name: "Content-Type", value: "application/json")]), startedAt: Date(), duration: .milliseconds(5), requestBodyBytes: 0, responseBodyBytes: gzipped.count, responseBody: gzipped, reason: .plainHTTP)
        let data = try HARCodec.encode([HARItem(flow: flow, responseContent: Data("{\"hello\":\"gzip\"}".utf8))])
        let back = try HARCodec.decode(data)[0]
        #expect(String(decoding: back.flow.responseBody, as: UTF8.self) == "{\"hello\":\"gzip\"}")
        #expect(!back.flow.response!.headers.contains { $0.name == "Content-Encoding" })
    }

    @Test func importsChromeDevToolsStyleHAR() throws {
        let chrome = """
        {"log":{"version":"1.2","creator":{"name":"WebInspector","version":"537.36"},"pages":[{"startedDateTime":"2026-11-01T09:00:00.000Z","id":"page_1","title":"x","pageTimings":{}}],
        "entries":[
          {"_initiator":{"type":"other"},"_priority":"VeryHigh","_resourceType":"document","cache":{},"connection":"443","pageref":"page_1",
           "request":{"method":"GET","url":"https://example.com/?q=1","httpVersion":"http/2.0","headers":[{"name":":authority","value":"example.com"},{"name":"accept","value":"text/html"}],"queryString":[{"name":"q","value":"1"}],"cookies":[],"headersSize":-1,"bodySize":0},
           "response":{"status":200,"statusText":"","httpVersion":"http/2.0","headers":[{"name":"content-type","value":"text/html; charset=UTF-8"},{"name":"content-encoding","value":"gzip"}],"cookies":[],"content":{"size":1256,"mimeType":"text/html","compression":648,"text":"<!doctype html><title>Example Domain</title>"},"redirectURL":"","headersSize":-1,"bodySize":608,"_transferSize":908,"_error":null},
           "serverIPAddress":"93.184.215.14","startedDateTime":"2026-11-01T09:00:00.123Z","time":182.5,
           "timings":{"blocked":3.1,"dns":-1,"ssl":-1,"connect":-1,"send":0.2,"wait":170.3,"receive":8.9,"_blocked_queueing":1.2}},
          {"cache":{},"request":{"method":"POST","url":"https://api.example.com/upload","httpVersion":"","headers":[],"queryString":[],"cookies":[],"headersSize":-1,"bodySize":5,"postData":{"mimeType":"text/plain","text":"hello"}},
           "response":{"status":0,"statusText":"","httpVersion":"","headers":[],"cookies":[],"content":{"size":0,"mimeType":"x-unknown"},"redirectURL":"","headersSize":-1,"bodySize":-1,"_error":"net::ERR_CONNECTION_REFUSED"},
           "startedDateTime":"2026-11-01T09:00:01.000Z","time":12,"timings":{"blocked":-1,"dns":-1,"ssl":-1,"connect":-1,"send":0,"wait":0,"receive":0}}
        ]}}
        """
        let items = try HARCodec.decode(Data(chrome.utf8))
        #expect(items.count == 2)
        let page = items[0].flow
        #expect(page.request.method == "GET")
        #expect(page.request.url.absoluteString == "https://example.com/?q=1")
        #expect(page.reason == .decrypted)
        #expect(page.response?.statusCode == 200)
        #expect(String(decoding: page.responseBody, as: UTF8.self).contains("Example Domain"))
        #expect(page.response?.headers.contains { $0.name.lowercased() == "content-encoding" } == false)
        #expect(page.durationMilliseconds == 182)
        let failed = items[1].flow
        #expect(failed.response == nil)
        #expect(failed.reason == .upstreamUnreachable)
        #expect(failed.failure == "net::ERR_CONNECTION_REFUSED")
        #expect(String(decoding: failed.requestBody, as: UTF8.self) == "hello")
    }

    @Test func rejectsNonHAR() {
        #expect(throws: HARError.self) { try HARCodec.decode(Data("{\"nope\":1}".utf8)) }
    }
}

struct RuleSetStoreTests {
    @Test func savesAndLoadsEveryRuleKind() throws {
        let store = RuleSetStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-rules-\(UUID().uuidString)/rules.json"))
        #expect(try store.load() == RuleSet())
        let ruleSet = RuleSet(
            rules: [
                Rule(name: "orders mock", matcher: RuleMatcher(pattern: "https://api.acme.dev/v1/orders", methods: ["GET"]), action: .mapLocal(MapLocalResponse(statusCode: 201, headers: [HTTPHeader(name: "Content-Type", value: "application/json")], body: Data("{}".utf8)))),
                Rule(name: "staging", isEnabled: false, matcher: RuleMatcher(mode: .regex, pattern: "^https://api\\\\.acme\\\\.dev/.*"), action: .mapRemote(MapRemoteTarget(host: "staging.acme.dev", preserveHostHeader: true))),
                Rule(name: "ads", matcher: RuleMatcher(pattern: "*://ads.example.com/*"), action: .block(.dropConnection)),
            ],
            allowList: [RuleMatcher(pattern: "*://*.acme.dev/*")],
            allowListEnabled: true
        )
        try store.save(ruleSet)
        #expect(try store.load() == ruleSet)
    }
}

struct HARWebSocketTests {
    @Test func webSocketMessagesUseChromeShapeAndRoundTrip() throws {
        let start = Date(timeIntervalSince1970: 1_793_520_000.5)
        let messages = [
            WebSocketMessage(direction: .clientToServer, opcode: .text, payload: Data("{\"op\":\"sub\"}".utf8), timestamp: start),
            WebSocketMessage(direction: .serverToClient, opcode: .binary, payload: Data([0, 1, 254]), timestamp: start.addingTimeInterval(0.25)),
            WebSocketMessage(direction: .serverToClient, opcode: .ping, payload: Data(), timestamp: start.addingTimeInterval(1)),
        ]
        var flow = Flow(request: HTTPRequestHead(method: "GET", url: URL(string: "wss://ws.acme.dev/live")!, headers: [HTTPHeader(name: "Upgrade", value: "websocket")]), response: HTTPResponseHead(statusCode: 101, headers: []), startedAt: start, duration: .seconds(2), requestBodyBytes: 0, responseBodyBytes: 0, reason: .decrypted)
        flow.webSocketMessages = messages
        flow.appliedRules = [AppliedRule(ruleID: UUID(), ruleName: "remote", kind: .mapRemote, summary: "→ staging")]
        let data = try HARCodec.encode([HARItem(flow: flow)])
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try #require(((json["log"] as? [String: Any])?["entries"] as? [[String: Any]])?.first)
        let ws = try #require(entry["_webSocketMessages"] as? [[String: Any]])
        #expect(ws.map { $0["type"] as? String } == ["send", "receive", "receive"])
        #expect(ws.map { $0["opcode"] as? Int } == [1, 2, 9])
        #expect(ws[0]["data"] as? String == "{\"op\":\"sub\"}")
        #expect(ws[1]["data"] as? String == Data([0, 1, 254]).base64EncodedString())
        let back = try HARCodec.decode(data)[0].flow
        #expect(back.webSocketMessages.map(\.direction) == messages.map(\.direction))
        #expect(back.webSocketMessages.map(\.opcode) == messages.map(\.opcode))
        #expect(back.webSocketMessages.map(\.payload) == messages.map(\.payload))
        #expect(back.webSocketMessages.map(\.timestamp) == messages.map(\.timestamp))
        #expect(back.appliedRules == flow.appliedRules)
    }
}
