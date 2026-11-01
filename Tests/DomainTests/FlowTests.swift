import Domain
import Foundation
import Testing

struct FlowTests {
    private func makeFlow(
        duration: Duration = .zero,
        requestBody: Data = Data(),
        responseBody: Data = Data(),
        bodyTruncated: Bool = false
    ) -> Flow {
        Flow(
            request: HTTPRequestHead(method: "GET", url: URL(string: "http://example.com/")!, headers: []),
            response: HTTPResponseHead(statusCode: 200, headers: []),
            startedAt: Date(),
            duration: duration,
            requestBodyBytes: requestBody.count,
            responseBodyBytes: responseBody.count,
            requestBody: requestBody,
            responseBody: responseBody,
            bodyTruncated: bodyTruncated,
            reason: .plainHTTP
        )
    }

    @Test func durationMillisecondsTruncatesSubMillisecond() {
        #expect(makeFlow(duration: .microseconds(123_900)).durationMilliseconds == 123)
    }

    @Test func durationMillisecondsIncludesWholeSeconds() {
        #expect(makeFlow(duration: .milliseconds(2_045)).durationMilliseconds == 2045)
    }

    @Test func bodiesWithinLimitAreKeptWhole() {
        let flow = makeFlow(requestBody: Data("ping".utf8), responseBody: Data("pong".utf8))
        #expect(flow.requestBody == Data("ping".utf8))
        #expect(flow.responseBody == Data("pong".utf8))
        #expect(!flow.bodyTruncated)
    }

    @Test func oversizedBodyIsCutToLimitAndFlagged() {
        let big = Data(repeating: 0x61, count: Flow.maxStoredBodyBytes + 5)
        let flow = makeFlow(responseBody: big)
        #expect(flow.responseBody.count == Flow.maxStoredBodyBytes)
        #expect(flow.responseBodyBytes == Flow.maxStoredBodyBytes + 5)
        #expect(flow.bodyTruncated)
    }

    @Test func truncationFlagFromCallerIsKept() {
        #expect(makeFlow(bodyTruncated: true).bodyTruncated)
    }
}
