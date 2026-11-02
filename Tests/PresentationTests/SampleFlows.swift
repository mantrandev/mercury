import AppKit
import Domain
import Foundation

enum SampleFlows {
    static let selectedDecryptedID = UUID(uuidString: "00000000-0000-0000-0000-000000000008")!
    static let selectedTunnelID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    static let mappedID = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
    static let webSocketID = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!

    private static func id(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
    }

    static func client(for host: String) -> ClientApp? {
        if host.hasPrefix("telemetry.") || host.hasPrefix("dead.") { return nil }
        if host.hasSuffix("acme.dev") {
            return ClientApp(pid: 4012, name: "Brave Browser Helper", bundleIdentifier: "com.brave.Browser", bundlePath: "/Applications/Brave Browser.app")
        }
        if host.hasSuffix("apple.com") {
            return ClientApp(pid: 812, name: "Maps", bundleIdentifier: "com.apple.Maps", bundlePath: "/System/Applications/Maps.app")
        }
        if host.hasSuffix("slack.com") {
            return ClientApp(pid: 977, name: "Slack Helper", bundleIdentifier: "com.tinyspeck.slackmacgap", bundlePath: "/Applications/Slack.app")
        }
        if host.hasSuffix("icloud.com") {
            return ClientApp(pid: 640, name: "Mail", bundleIdentifier: "com.apple.mail", bundlePath: "/System/Applications/Mail.app")
        }
        if host.hasSuffix("bank.com") || host.hasSuffix("badtls.dev") {
            return ClientApp(pid: 701, name: "Safari", bundleIdentifier: "com.apple.Safari", bundlePath: "/Applications/Safari.app")
        }
        if host == "localhost" || host.hasPrefix("10.") {
            return ClientApp(pid: 2201, name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", bundlePath: "/Applications/Xcode.app")
        }
        return ClientApp(pid: 5123, name: "curl", executablePath: "/usr/bin/curl")
    }

    private static let jsonType = HTTPHeader(name: "Content-Type", value: "application/json; charset=utf-8")

    private static func stages(_ reason: FlowReason, host: String, ms: Int, failure: String? = nil) -> [PipelineStage] {
        let accept = PipelineStage(kind: .accept, outcome: .passed, detail: "127.0.0.1:\(52_100 + ms % 90)", duration: .microseconds(100))
        switch reason {
        case .plainHTTP:
            return [
                accept,
                PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "HTTP/1.1"),
                PipelineStage(kind: .interceptors, outcome: .skipped, detail: "no rules"),
                PipelineStage(kind: .upstream, outcome: .passed, detail: "\(host):80", duration: .milliseconds(ms)),
                PipelineStage(kind: .record, outcome: .passed),
            ]
        case .decrypted:
            return [
                accept,
                PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
                PipelineStage(kind: .connect, outcome: .passed, detail: "\(host):443 · 200 Connection Established"),
                PipelineStage(kind: .readSNI, outcome: .passed, detail: "\(host) · ALPN h2, http/1.1"),
                PipelineStage(kind: .sslDecision, outcome: .passed, detail: "matched *.acme.dev"),
                PipelineStage(kind: .tlsIntercept, outcome: .passed, detail: "leaf for \(host), ALPN http/1.1", duration: .milliseconds(4)),
                PipelineStage(kind: .interceptors, outcome: .skipped, detail: "no rules"),
                PipelineStage(kind: .upstream, outcome: .passed, detail: "\(host):443", duration: .milliseconds(ms - 4)),
                PipelineStage(kind: .record, outcome: .passed),
            ]
        case .tunneledNotInSSLList:
            return [
                accept,
                PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
                PipelineStage(kind: .connect, outcome: .passed, detail: "\(host):443"),
                PipelineStage(kind: .sslDecision, outcome: .skipped, detail: "\(host) not in SSL Proxying list"),
                PipelineStage(kind: .tunnel, outcome: .passed, detail: "12700B up, 90200B down", duration: .milliseconds(ms)),
                PipelineStage(kind: .record, outcome: .passed),
            ]
        case .clientRejectedCertificate:
            return [
                accept,
                PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
                PipelineStage(kind: .connect, outcome: .passed, detail: "\(host):443"),
                PipelineStage(kind: .readSNI, outcome: .passed, detail: host),
                PipelineStage(kind: .sslDecision, outcome: .passed, detail: "Khớp mục \(host)"),
                PipelineStage(kind: .tlsIntercept, outcome: .failed, detail: failure, duration: .milliseconds(ms)),
            ]
        default:
            return [
                accept,
                PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "HTTP/1.1"),
                PipelineStage(kind: .interceptors, outcome: .skipped, detail: "no rules"),
                PipelineStage(kind: .upstream, outcome: .failed, detail: failure, duration: .milliseconds(ms)),
            ]
        }
    }

    private static func flow(
        _ n: Int,
        _ method: String,
        _ url: String,
        status: Int?,
        reason: FlowReason,
        ms: Int,
        requestHeaders: [HTTPHeader] = [],
        responseHeaders: [HTTPHeader] = [],
        requestBody: Data = Data(),
        responseBody: Data = Data(),
        failure: String? = nil,
        failureCode: String? = nil,
        rawURL: String? = nil,
        customStages: [PipelineStage]? = nil,
        connection: Int? = nil
    ) -> Flow {
        let host = URL(string: url)?.host ?? url
        return Flow(
            id: id(n),
            connectionID: id(1000 + (connection ?? n)),
            request: HTTPRequestHead(
                method: method,
                url: URL(string: url)!,
                headers: [HTTPHeader(name: "Host", value: host), HTTPHeader(name: "User-Agent", value: "curl/8.7.1"), HTTPHeader(name: "Accept", value: "*/*")] + requestHeaders,
                rawURL: rawURL,
                httpVersion: reason == .decrypted && host == "api.acme.dev" ? "HTTP/2" : "HTTP/1.1"
            ),
            response: status.map { HTTPResponseHead(statusCode: $0, headers: [HTTPHeader(name: "Date", value: "Sat, 01 Nov 2026 09:12:44 GMT")] + responseHeaders) },
            startedAt: Date(timeIntervalSince1970: 1_793_520_000 + Double(n)),
            duration: .milliseconds(ms),
            requestBodyBytes: requestBody.count,
            responseBodyBytes: responseBody.count,
            requestBody: requestBody,
            responseBody: responseBody,
            stages: customStages ?? stages(reason, host: host, ms: ms, failure: failure),
            reason: reason,
            failure: failure,
            failureCode: failureCode,
            client: client(for: host)
        )
    }

    private static func json(_ text: String) -> Data { Data(text.utf8) }

    static func png() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<48 {
            for y in 0..<48 {
                rep.setColor(NSColor(srgbRed: 0.36, green: 0.25, blue: 0.85, alpha: (x + y) % 12 < 6 ? 1 : 0.4), atX: x, y: y)
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    static func events() -> [FlowEvent] {
        let orderRequest = json("{\"items\":[{\"sku\":\"A-17\",\"qty\":2}],\"coupon\":\"FALL26\"}")
        let orderResponse = json("{\"id\":2340,\"status\":\"created\",\"total\":{\"amount\":129000,\"currency\":\"VND\"},\"items\":[{\"sku\":\"A-17\",\"qty\":2,\"price\":64500}],\"customer\":{\"id\":\"u_81\",\"email\":\"lan@acme.dev\"},\"paid\":false,\"tags\":[\"web\",\"fall\"]}")
        let gzipped = Data(base64Encoded: "H4sIAJG45moAA6tWykjNyclXslJKr8osUKoFAPZPBW8QAAAA")!
        let completed: [Flow] = [
            flow(1, "GET", "http://example.com/", status: 200, reason: .plainHTTP, ms: 182, responseHeaders: [HTTPHeader(name: "Content-Type", value: "text/html")], responseBody: json("<!doctype html><title>Example Domain</title>")),
            flow(2, "GET", "https://api.acme.dev/v1/users?page=2&limit=20", status: 200, reason: .decrypted, ms: 141, responseHeaders: [jsonType], responseBody: json("{\"users\":[{\"id\":1,\"name\":\"Lan\"},{\"id\":2,\"name\":\"Minh\"}],\"page\":2}")),
            flow(3, "CONNECT", "https://maps.apple.com:443", status: nil, reason: .tunneledNotInSSLList, ms: 3200),
            flow(4, "CONNECT", "https://pay.bank.com:443", status: nil, reason: .clientRejectedCertificate, ms: 31, failure: "client không tin CA (unknown_ca)", failureCode: "unknown_ca", rawURL: "pay.bank.com:443"),
            flow(40, "CONNECT", "https://chat.slack.com:443", status: nil, reason: .clientCancelled, ms: 4, failure: "client đóng kết nối trước ClientHello (client_closed)", failureCode: "client_closed", rawURL: "chat.slack.com:443", customStages: [
                PipelineStage(kind: .accept, outcome: .passed, detail: "127.0.0.1:52190"),
                PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
                PipelineStage(kind: .connect, outcome: .passed, detail: "chat.slack.com:443"),
                PipelineStage(kind: .readSNI, outcome: .failed, detail: "client đóng kết nối trước ClientHello (client_closed)", duration: .milliseconds(4)),
                PipelineStage(kind: .record, outcome: .passed),
            ]),
            flow(41, "CONNECT", "https://telemetry.acme.dev:443", status: nil, reason: .clientCancelled, ms: 10_000, failure: "quá hạn chờ ClientHello (client_hello_timeout)", failureCode: "client_hello_timeout", rawURL: "telemetry.acme.dev:443", customStages: [
                PipelineStage(kind: .accept, outcome: .passed, detail: "127.0.0.1:52191"),
                PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
                PipelineStage(kind: .connect, outcome: .passed, detail: "telemetry.acme.dev:443"),
                PipelineStage(kind: .readSNI, outcome: .failed, detail: "quá hạn chờ ClientHello (client_hello_timeout)", duration: .seconds(10)),
                PipelineStage(kind: .record, outcome: .passed),
            ]),
            flow(42, "CONNECT", "https://dead.acme.dev:443", status: 502, reason: .upstreamUnreachable, ms: 12, responseHeaders: [HTTPHeader(name: "Content-Type", value: "text/plain")], responseBody: json("proxy_woman: không kết nối được tới dead.acme.dev:443 (connection refused)"), failure: "không kết nối được upstream (connection_refused)", failureCode: "connection_refused", rawURL: "dead.acme.dev:443", customStages: [
                PipelineStage(kind: .accept, outcome: .passed, detail: "127.0.0.1:52192"),
                PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
                PipelineStage(kind: .connect, outcome: .failed, detail: "connection refused", duration: .milliseconds(12)),
                PipelineStage(kind: .record, outcome: .passed),
            ]),
            flow(43, "GET", "http://localhost:4000/api", status: 502, reason: .upstreamUnreachable, ms: 3, responseHeaders: [HTTPHeader(name: "Content-Type", value: "text/plain")], responseBody: json("proxy_woman: không kết nối được tới localhost:4000 (connection refused)"), failure: "không kết nối được upstream (connection_refused)", failureCode: "connection_refused"),
            flow(5, "GET", "https://cdn.acme.dev/img/logo.png", status: 304, reason: .decrypted, ms: 12),
            flow(6, "DELETE", "https://api.acme.dev/v1/cart/9", status: 404, reason: .decrypted, ms: 88, responseHeaders: [jsonType], responseBody: json("{\"error\":\"not_found\"}")),
            flow(7, "GET", "https://api.acme.dev/v1/health", status: 503, reason: .decrypted, ms: 1240, responseHeaders: [jsonType], responseBody: json("{\"ok\":false,\"db\":\"down\"}")),
            flow(
                8, "POST", "https://api.acme.dev/v1/orders?source=web", status: 201, reason: .decrypted, ms: 240,
                requestHeaders: [jsonType, HTTPHeader(name: "Authorization", value: "Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1XzgxIn0.c2lnbmF0dXJl"), HTTPHeader(name: "Cookie", value: "sid=8f2c1a; theme=dark"), HTTPHeader(name: "Content-Length", value: "\(orderRequest.count)")],
                responseHeaders: [jsonType, HTTPHeader(name: "Content-Length", value: "\(orderResponse.count)"), HTTPHeader(name: "Set-Cookie", value: "sid=8f2c1a; Path=/; HttpOnly; Secure"), HTTPHeader(name: "X-Request-Id", value: "req_7HsK2")],
                requestBody: orderRequest,
                responseBody: orderResponse,
                connection: 2
            ),
            flow(9, "GET", "http://httpbin.org/gzip", status: 200, reason: .plainHTTP, ms: 310, responseHeaders: [jsonType, HTTPHeader(name: "Content-Encoding", value: "gzip")], responseBody: gzipped),
            flow(10, "PUT", "https://api.acme.dev/v1/profile", status: 200, reason: .decrypted, ms: 96, requestHeaders: [jsonType], responseHeaders: [jsonType], requestBody: json("{\"name\":\"Lan\"}"), responseBody: json("{\"ok\":true}")),
            flow(11, "GET", "http://neverssl.com/online", status: 200, reason: .plainHTTP, ms: 74, responseHeaders: [HTTPHeader(name: "Content-Type", value: "text/html")], responseBody: json("<html>online</html>")),
            flow(12, "CONNECT", "https://gateway.icloud.com:443", status: nil, reason: .tunneledNotInSSLList, ms: 920),
            flow(13, "PATCH", "https://api.acme.dev/v1/orders/2340", status: 422, reason: .decrypted, ms: 63, requestHeaders: [jsonType], responseHeaders: [jsonType], requestBody: json("{\"qty\":-1}"), responseBody: json("{\"error\":\"qty must be positive\"}")),
            flow(14, "GET", "https://cdn.acme.dev/img/hero.png", status: 200, reason: .decrypted, ms: 45, responseHeaders: [HTTPHeader(name: "Content-Type", value: "image/png")], responseBody: png()),
            flow(15, "GET", "http://10.0.0.7:8080/metrics", status: nil, reason: .upstreamTimeout, ms: 30_000, failure: "upstream không trả lời kịp (read_timeout)", failureCode: "read_timeout"),
            flow(16, "OPTIONS", "https://api.acme.dev/v1/orders", status: 204, reason: .decrypted, ms: 9),
            flow(17, "GET", "http://localhost:3000/api/todos", status: nil, reason: .upstreamUnreachable, ms: 2, failure: "không kết nối được upstream (connection_refused)", failureCode: "connection_refused"),
            flow(18, "CONNECT", "https://slack.com:443", status: nil, reason: .tunneledNotInSSLList, ms: 15_400),
            flow(19, "GET", "http://example.com/favicon.ico", status: 404, reason: .plainHTTP, ms: 51),
            flow(20, "POST", "https://api.acme.dev/v1/login", status: 401, reason: .decrypted, ms: 133, requestHeaders: [HTTPHeader(name: "Content-Type", value: "application/x-www-form-urlencoded")], responseHeaders: [jsonType], requestBody: json("user=lan&pass=secret"), responseBody: json("{\"error\":\"bad_credentials\"}")),
            flow(21, "GET", "https://api.acme.dev/v1/feed?cursor=abc123", status: 200, reason: .decrypted, ms: 205, responseHeaders: [jsonType], responseBody: json("{\"items\":[],\"next\":null}")),
            flow(22, "CONNECT", "https://upstream.badtls.dev:443", status: nil, reason: .upstreamTLSFailed, ms: 140, failure: "cert upstream hết hạn (upstream_cert_expired)", failureCode: "upstream_cert_expired"),
            flow(23, "GET", "http://httpbin.org/status/500", status: 500, reason: .plainHTTP, ms: 402),
            flow(24, "GET", "http://httpbin.org/redirect/1", status: 302, reason: .plainHTTP, ms: 230),
            flow(25, "POST", "http://httpbin.org/post", status: nil, reason: .clientCancelled, ms: 1800, failure: "client đóng kết nối trước khi có response (client_closed)", failureCode: "client_closed"),
        ]
        var adjusted = completed.map { flow -> Flow in
            guard flow.id == mappedID else { return flow }
            var mapped = flow
            mapped.appliedRules = [AppliedRule(ruleID: UUID(), ruleName: "profile mock", kind: .mapLocal, summary: "200 · file profile.json")]
            mapped.stages = mapped.stages.map { stage in
                stage.kind == .interceptors ? PipelineStage(kind: .interceptors, outcome: .passed, detail: "Map Local: profile mock") : stage
            }.filter { $0.kind != .upstream }
            return mapped
        }
        var socket = flow(44, "GET", "https://ws.acme.dev/live", status: 101, reason: .decrypted, ms: 64_000, requestHeaders: [HTTPHeader(name: "Upgrade", value: "websocket"), HTTPHeader(name: "Connection", value: "Upgrade")], responseHeaders: [HTTPHeader(name: "Upgrade", value: "websocket")])
        let base = Date(timeIntervalSince1970: 1_793_520_100)
        socket.webSocketMessages = [
            WebSocketMessage(direction: .clientToServer, opcode: .text, payload: json("{\"op\":\"subscribe\",\"channel\":\"orders\"}"), timestamp: base),
            WebSocketMessage(direction: .serverToClient, opcode: .text, payload: json("{\"type\":\"ack\",\"channel\":\"orders\"}"), timestamp: base.addingTimeInterval(0.042)),
            WebSocketMessage(direction: .serverToClient, opcode: .text, payload: json("{\"type\":\"order\",\"id\":2341,\"total\":129000}"), timestamp: base.addingTimeInterval(1.5)),
            WebSocketMessage(direction: .serverToClient, opcode: .binary, payload: Data([0x0a, 0x04, 0x08, 0x96, 0x01]), timestamp: base.addingTimeInterval(2.1)),
            WebSocketMessage(direction: .clientToServer, opcode: .ping, payload: Data(), timestamp: base.addingTimeInterval(30)),
        ]
        adjusted.insert(socket, at: 6)
        var events = adjusted.map { FlowEvent.completed($0) }
        events.append(.started(flow(26, "CONNECT", "https://push.apple.com:443", status: nil, reason: .tunneledNotInSSLList, ms: 0)))
        events.append(.started(flow(27, "GET", "https://api.acme.dev/v1/stream", status: nil, reason: .decrypted, ms: 0)))
        events += (28...30).map { .completed(flow($0, "GET", "https://api.acme.dev/v1/items/\($0)", status: 200, reason: .decrypted, ms: 40 + $0, responseHeaders: [jsonType], responseBody: json("{\"id\":\($0)}"))) }
        return events
    }

    static func lateEvents() -> [FlowEvent] {
        (31...33).map { .completed(flow($0, "GET", "https://api.acme.dev/v1/items/\($0)", status: 200, reason: .decrypted, ms: 30 + $0)) }
    }
}
