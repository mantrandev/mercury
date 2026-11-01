import Domain
import Foundation
@testable import ProxyEngine
import Testing

struct FailureCodeTests {
    @Test(arguments: [
        FailureMessage.proxyStopped,
        FailureMessage.clientClosedBeforeResponse,
        FailureMessage.clientClosedBeforeTunnel,
        FailureMessage.clientClosedBeforeHello,
        FailureMessage.clientClosedDuringHandshake,
        FailureMessage.helloTimedOut,
        FailureMessage.handshakeTimedOut,
        FailureMessage.upstreamClosedBeforeHello,
        FailureMessage.notAbsoluteURI,
        FailureMessage.notOriginFormInsideTLS,
        FailureMessage.connectUserInfo,
        FailureMessage.invalidConnectTarget("a (b) c"),
        FailureMessage.upstream(UpstreamResponseHandler.ReadTimeout()),
        FailureMessage.upstream(UpstreamResponseHandler.ClosedBeforeResponse()),
        FailureMessage.upstream(CocoaError(.fileNoSuchFile)),
    ])
    func everyMessageEndsWithOneKnownCode(message: String) throws {
        let code = try #require(FailureMessage.code(from: message))
        #expect(FailureMessage.allCodes.contains(code), "\(message)")
        #expect(!code.contains("("))
    }

    @Test func codeIsTakenFromTrailingParenthesesOnly() {
        #expect(FailureMessage.code(from: "đích CONNECT không hợp lệ: x(y) (invalid_connect_target)") == "invalid_connect_target")
        #expect(FailureMessage.code(from: "no code here") == nil)
    }

    @Test func flowKeepsFailureCodeAndDefaultsToNil() {
        let request = HTTPRequestHead(method: "GET", url: URL(string: "http://x/")!, headers: [])
        let plain = Flow(request: request, response: nil, startedAt: Date(), duration: .zero, requestBodyBytes: 0, responseBodyBytes: 0, reason: .plainHTTP)
        #expect(plain.failureCode == nil)
        let failed = Flow(
            request: request, response: nil, startedAt: Date(), duration: .zero, requestBodyBytes: 0, responseBodyBytes: 0,
            reason: .clientCancelled, failure: FailureMessage.proxyStopped, failureCode: "proxy_stopped"
        )
        #expect(failed.failureCode == "proxy_stopped")
    }
}
