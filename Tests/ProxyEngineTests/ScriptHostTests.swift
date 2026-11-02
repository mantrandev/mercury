import Domain
import Foundation
import Scripting
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ScriptHostTests {
    private func rule(_ source: String, name: String = "s") -> ScriptRule {
        ScriptRule(name: name, matcher: RuleMatcher(pattern: "https://api.test/*"), source: source)
    }

    private func response(_ host: ScriptHost, _ rule: ScriptRule, _ message: ScriptMessage) async -> ScriptRunResult {
        await withCheckedContinuation { continuation in
            host.onResponse(rule, request: ScriptMessage(method: "GET", url: "https://api.test/", headers: []), response: message) {
                continuation.resume(returning: $0)
            }
        }
    }

    @Test func hangingScriptsDoNotBlockOtherScripts() async {
        let host = ScriptHost(timeout: 1, maxConcurrentScripts: 8)
        let request = ScriptMessage(method: "GET", url: "https://api.test/", headers: [])
        let loops = (0..<5).map { rule("function onRequest(c, r) { while (true) {} }", name: "loop\($0)") }
        let quick = rule("function onRequest(c, r) { r.headers['X-Quick'] = '1' }", name: "quick")
        let clock = ContinuousClock()
        let started = clock.now
        await withTaskGroup(of: Void.self) { group in
            for loop in loops {
                group.addTask {
                    _ = await withCheckedContinuation { continuation in
                        host.onRequest(loop, request: request) { continuation.resume(returning: $0) }
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
            let quickResult = await withCheckedContinuation { continuation in
                host.onRequest(quick, request: request) { continuation.resume(returning: $0) }
            }
            #expect(quickResult.error == nil)
            #expect(clock.now - started < .milliseconds(600), "\(clock.now - started)")
        }
    }

    @Test func repeatedHeadersStaySeparateAndOrdered() async {
        let host = ScriptHost()
        let message = ScriptMessage(status: 200, headers: [
            HTTPHeader(name: "Set-Cookie", value: "a=1"),
            HTTPHeader(name: "Content-Type", value: "text/plain"),
            HTTPHeader(name: "Set-Cookie", value: "b=2"),
        ], body: Data("x".utf8))
        let touched = await response(host, rule("function onResponse(c, q, r) { r.headers['X-New'] = String(r.headers['Set-Cookie'].length) }"), message)
        #expect(touched.message?.headers == message.headers + [HTTPHeader(name: "X-New", value: "2")])

        let pushed = await response(host, rule("function onResponse(c, q, r) { r.headers['Set-Cookie'].push('c=3') }"), message)
        #expect(pushed.message?.headers == [
            HTTPHeader(name: "Set-Cookie", value: "a=1"),
            HTTPHeader(name: "Set-Cookie", value: "b=2"),
            HTTPHeader(name: "Set-Cookie", value: "c=3"),
            HTTPHeader(name: "Content-Type", value: "text/plain"),
        ])

        let untouched = await response(host, rule("function onResponse(c, q, r) { r.status = 201 }"), message)
        #expect(untouched.message?.headers == message.headers)
        #expect(untouched.changed == ["status"])
    }
}
