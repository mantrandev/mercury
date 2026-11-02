import Domain
import Foundation
import Testing
@testable import Presentation
@testable import ProxyEngine

@MainActor
struct SemanticsTests {
    private func record(_ flow: Flow, number: Int = 1, completed: Bool = true) -> FlowRecord {
        FlowRecord(number: number, flow: flow, isCompleted: completed)
    }

    @Test func vietnameseFailuresAreShownAsIs() {
        let tls = record(makeFlow(method: "CONNECT", url: "https://pay.bank.com:443", status: nil, reason: .clientRejectedCertificate, failure: "client không tin CA (unknown_ca)", failureCode: "unknown_ca"))
        #expect(PWSemantic.pathReason(tls) == "client không tin CA (unknown_ca)")
        #expect(PWSemantic.failureText(tls.flow) == "client không tin CA (unknown_ca)")
        #expect(PWSemantic.status(tls).label == "TLS")

        let hello = record(makeFlow(method: "CONNECT", url: "https://a.dev:443", status: nil, reason: .clientCancelled, failure: "quá hạn chờ ClientHello (client_hello_timeout)", failureCode: "client_hello_timeout"))
        #expect(PWSemantic.status(hello).label == "Timeout")
        #expect(PWSemantic.pathReason(hello) == "quá hạn chờ ClientHello (client_hello_timeout)")

        let closed = record(makeFlow(method: "CONNECT", url: "https://a.dev:443", status: nil, reason: .clientCancelled, failure: "client đóng kết nối trước ClientHello (client_closed)", failureCode: "client_closed"))
        #expect(PWSemantic.status(closed).label == "Huỷ")
        #expect(PWSemantic.pathReason(closed) == "client đóng kết nối trước ClientHello (client_closed)")
        #expect(PWSemantic.reasonSummary(closed.flow) == "Client đóng kết nối trước khi flow xong.")

        let stopped = record(makeFlow(method: "CONNECT", url: "https://a.dev:443", status: nil, reason: .clientCancelled, failure: "proxy đã dừng (proxy_stopped)", failureCode: "proxy_stopped"))
        #expect(PWSemantic.status(stopped).label == "Đã dừng")
        #expect(PWSemantic.pathReason(stopped) == "proxy đã dừng (proxy_stopped)")

        let reworded = record(makeFlow(method: "CONNECT", url: "https://a.dev:443", status: nil, reason: .clientCancelled, failure: "proxy dừng vì người dùng tắt (proxy_stopped)", failureCode: "proxy_stopped"))
        #expect(PWSemantic.status(reworded).label == "Đã dừng")
        #expect(PWSemantic.pathReason(reworded) == "proxy dừng vì người dùng tắt (proxy_stopped)")

        let textOnly = record(makeFlow(url: "http://a.dev/", status: nil, reason: .clientCancelled, failure: "proxy đã dừng (proxy_stopped)"))
        #expect(PWSemantic.status(textOnly).label == "Huỷ")
        #expect(PWSemantic.reasonSummary(stopped.flow) == "Proxy đã dừng trước khi flow xong.")
    }

    @Test func everyHandledFailureCodeExistsInEngine() {
        let engineCodes = FailureMessage.allCodes
        for code in PWSemantic.FailureCode.handled {
            #expect(engineCodes.contains(code), "\(code) không có trong FailureMessage.allCodes")
        }
        #expect(PWSemantic.FailureCode.handled == ["proxy_stopped", "client_closed", "client_hello_timeout"])
    }

    @Test func connect502IsNotShownAsDecrypted() {
        let flow = record(makeFlow(method: "CONNECT", url: "https://dead.acme.dev:443", status: 502, reason: .upstreamUnreachable, failure: "không kết nối được upstream (connection_refused)", failureCode: "connection_refused"))
        #expect(PWSemantic.status(flow).label == "Refused")
        #expect(PWSemantic.tlsGlyph(flow)?.symbol == "lock.fill")
        #expect(flow.statusClass == nil)
    }

    @Test func tunnelWithoutReadSNIDrawsTunnelBranchAndDashedDecryptBranch() {
        var flow = makeFlow(method: "CONNECT", url: "https://maps.apple.com:443", status: 200, reason: .tunneledNotInSSLList)
        flow.stages = [
            PipelineStage(kind: .accept, outcome: .passed),
            PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
            PipelineStage(kind: .connect, outcome: .passed, detail: "maps.apple.com:443"),
            PipelineStage(kind: .sslDecision, outcome: .skipped, detail: "maps.apple.com not in SSL Proxying list"),
            PipelineStage(kind: .tunnel, outcome: .passed, detail: "100B up, 2048B down"),
            PipelineStage(kind: .record, outcome: .passed),
        ]
        let stages = PWSemantic.displayStages(flow)
        #expect(stages.map(\.kind) == [.accept, .detectProtocol, .connect, .sslDecision, .tlsIntercept, .tunnel, .record])
        let layouts = PipelineInspector.layouts(for: stages)
        #expect(layouts[3].outcome == .passed)
        #expect(PWSemantic.decisionChip(stages[3], flow: flow)?.text == "Không")
        #expect(layouts[4].outcome == .skipped)
        #expect(layouts[4].branch)
        #expect(layouts[3].bottom == .accent)
        #expect(layouts[4].bottom == .accent)
        #expect(layouts[5].chosen)
        #expect(PWSemantic.stageDetail(stages[3]) == "maps.apple.com không khớp mục nào trong SSL list")
        #expect(PWSemantic.stageDetail(stages[5]) == "↑ 100 B  ↓ 2,0 KB")
    }

    @Test func decryptedFlowShowsSkippedTunnelBranch() {
        var flow = makeFlow(url: "https://api.acme.dev/x", reason: .decrypted)
        flow.stages = [
            PipelineStage(kind: .accept, outcome: .passed),
            PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
            PipelineStage(kind: .sslDecision, outcome: .passed, detail: "matched *.acme.dev"),
            PipelineStage(kind: .tlsIntercept, outcome: .passed, detail: "leaf for api.acme.dev, ALPN h2"),
            PipelineStage(kind: .interceptors, outcome: .skipped, detail: "no rules"),
            PipelineStage(kind: .upstream, outcome: .passed),
            PipelineStage(kind: .record, outcome: .passed),
        ]
        let stages = PWSemantic.displayStages(flow)
        #expect(stages.map(\.kind) == [.accept, .detectProtocol, .sslDecision, .tlsIntercept, .tunnel, .interceptors, .upstream, .record])
        let layouts = PipelineInspector.layouts(for: stages)
        #expect(layouts[3].chosen)
        #expect(layouts[2].bottom == .accent)
        #expect(layouts[4].outcome == .skipped)
        #expect(layouts[3].bottom == .dashed)
        #expect(PWSemantic.decisionChip(stages[2], flow: flow)?.text == "Có")
        #expect(PWSemantic.stageDetail(stages[3]) == "Leaf giả cho api.acme.dev, ALPN h2")
        #expect(PWSemantic.stageDetail(stages[5]) == "Không có rule nào bật")
        #expect(PWSemantic.decisionChip(stages[5], flow: flow)?.text == "0 rule")
        #expect(layouts[5].outcome == .passed)
    }

    @Test func sharedConnectionSummary() {
        let model = WorkspaceModel()
        let connection = UUID()
        func flow(_ path: String, shared: Bool) -> Flow {
            Flow(
                connectionID: shared ? connection : UUID(),
                request: HTTPRequestHead(method: "GET", url: URL(string: "https://api.acme.dev" + path)!, headers: []),
                response: HTTPResponseHead(statusCode: 200, headers: []),
                startedAt: Date(),
                duration: .milliseconds(5),
                requestBodyBytes: 0,
                responseBodyBytes: 0,
                reason: .decrypted
            )
        }
        model.ingest([.completed(flow("/a", shared: true)), .completed(flow("/b", shared: false)), .completed(flow("/c", shared: true)), .completed(flow("/d", shared: true))])
        let records = model.store.records
        #expect(model.connectionSummary(for: records[0]) == ConnectionSummary(flowCount: 3, firstNumber: records[0].number))
        #expect(model.connectionSummary(for: records[3]) == ConnectionSummary(flowCount: 3, firstNumber: records[0].number, position: 3))
        #expect(model.connectionSummary(for: records[1]).flowCount == 1)
    }
}
