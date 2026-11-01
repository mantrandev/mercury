import AppKit
import Domain
import Foundation
import Testing
@testable import Presentation

@MainActor
struct UserReportedBugTests {
    private func stoppedTunnel(host: String = "r.stripe.com") -> Flow {
        var flow = makeFlow(method: "CONNECT", url: "https://\(host):443", status: 200, reason: .clientCancelled, failure: "proxy đã dừng (proxy_stopped)", failureCode: "proxy_stopped")
        flow.client = ClientApp(pid: 1, name: "Claude", bundleIdentifier: "com.anthropic.claude")
        flow.stages = [
            PipelineStage(kind: .accept, outcome: .passed),
            PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "CONNECT"),
            PipelineStage(kind: .sslDecision, outcome: .skipped, detail: "\(host) not in SSL Proxying list"),
            PipelineStage(kind: .tunnel, outcome: .failed, detail: "4096B up, 5120B down"),
            PipelineStage(kind: .record, outcome: .passed),
        ]
        return flow
    }

    @Test func proxyStoppedIsNotCountedAsError() {
        let model = WorkspaceModel()
        model.ingest([.completed(stoppedTunnel()), .completed(makeFlow(url: "http://a.dev/", status: 503))])
        let stopped = model.store.records[0]
        #expect(!stopped.isError)
        #expect(model.errorCount == 1)
        #expect(model.appGroups.first { $0.key == "com.anthropic.claude" }?.errorCount == 0)
        #expect(model.domainGroups.first { $0.domain == "stripe.com" }?.errorCount == 0)
        #expect(!FilterState(tokens: [.status(.error)]).matches(stopped))
        #expect(!FilterState(tokens: [.scope(.errors)]).matches(stopped))
        let status = PWSemantic.status(stopped)
        #expect(status.plainInTable)
        #expect(status.tableLabel == "đã dừng")
    }

    @Test func proxyStoppedStagesAreNeutral() {
        let flow = stoppedTunnel()
        let stages = PWSemantic.displayStages(flow)
        let tunnel = stages.first { $0.kind == .tunnel }!
        #expect(tunnel.outcome == .passed)
        #expect(PWSemantic.decisionChip(tunnel, flow: flow)?.text == "Đã dừng")
        #expect(!PipelineInspector.layouts(for: stages).contains { $0.outcome == .failed })
    }

    @Test func selectionClearsWhenFilterHidesIt() {
        let model = WorkspaceModel()
        model.ingest([
            .completed(makeFlow(url: "https://r.stripe.com/", reason: .decrypted)),
            .completed(makeFlow(url: "https://yanhh3d.ee/", reason: .decrypted)),
        ])
        let stripe = model.store.records[0].id
        let yan = model.store.records[1].id
        model.selection = stripe
        model.filter.scope = .domain("yanhh3d.ee")
        #expect(model.visible.map(\.id) == [yan])
        #expect(model.selection == nil)
        #expect(model.selectedRecord == nil)
        model.selection = yan
        model.filter.toggle(.scheme(.https))
        #expect(model.selection == yan)
        model.filter.clear()
        #expect(model.selection == yan)
    }

    @Test func selectionClearsAfterDebouncedSearch() async throws {
        let model = WorkspaceModel(searchDebounce: .milliseconds(5))
        model.ingest([.completed(makeFlow(url: "https://r.stripe.com/")), .completed(makeFlow(url: "https://yanhh3d.ee/"))])
        model.selection = model.store.records[0].id
        model.filter.searchText = "yanhh3d"
        for _ in 0..<100 where model.selection != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.selection == nil)
        #expect(model.visible.count == 1)
    }

    @Test func everyStatusLabelFitsDefaultColumnWidth() {
        let column = FlowColumn.status.widths.ideal
        var flows: [(Flow, Bool)] = []
        for code in [101, 200, 204, 304, 404, 422, 503] {
            flows.append((makeFlow(status: code), true))
        }
        let reasons: [(FlowReason, String?, String?)] = [
            (.clientRejectedCertificate, "client không tin CA (unknown_ca)", "unknown_ca"),
            (.upstreamTLSFailed, "cert upstream hết hạn (upstream_cert_expired)", "upstream_cert_expired"),
            (.upstreamTimeout, "upstream không trả lời kịp (read_timeout)", "read_timeout"),
            (.upstreamUnreachable, "không kết nối được upstream (connection_refused)", "connection_refused"),
            (.clientCancelled, "client đóng kết nối trước ClientHello (client_closed)", "client_closed"),
            (.clientCancelled, "quá hạn chờ ClientHello (client_hello_timeout)", "client_hello_timeout"),
            (.clientCancelled, "proxy đã dừng (proxy_stopped)", "proxy_stopped"),
            (.badRequest, "request thiếu URL tuyệt đối (origin_form)", "origin_form"),
        ]
        for (reason, failure, code) in reasons {
            flows.append((makeFlow(method: "CONNECT", url: "https://a.dev:443", status: nil, reason: reason, failure: failure, failureCode: code), true))
        }
        flows.append((makeFlow(method: "CONNECT", url: "https://a.dev:443", status: 200, reason: .tunneledNotInSSLList), true))
        flows.append((makeFlow(method: "CONNECT", url: "https://a.dev:443", status: 200, reason: .tunneledNotInSSLList), false))
        flows.append((makeFlow(url: "https://a.dev/", status: nil, reason: .decrypted), false))
        for (number, (flow, completed)) in flows.enumerated() {
            let record = FlowRecord(number: number, flow: flow, isCompleted: completed)
            let status = PWSemantic.status(record)
            let width = status.plainInTable
                ? FlowCellRenderer.plainStatusWidth(status)
                : FlowCellRenderer.badgeWidth(text: status.label, symbol: status.symbol, minWidth: 44)
            #expect(width <= column, "nhãn \(status.label) rộng \(width)pt > cột \(column)pt")
        }
    }
}
