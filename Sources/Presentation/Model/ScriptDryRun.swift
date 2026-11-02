import Domain
import Foundation

public struct ScriptDryRunTarget: Equatable, Sendable {
    public var label: String
    public var flow: Flow

    public init(label: String, flow: Flow) {
        self.label = label
        self.flow = flow
    }
}

public struct ScriptDryRunner: Sendable {
    public var target: @MainActor @Sendable () -> ScriptDryRunTarget?
    public var run: @Sendable (ScriptRule, Flow) async -> ScriptDryRunResult

    public init(target: @escaping @MainActor @Sendable () -> ScriptDryRunTarget?, run: @escaping @Sendable (ScriptRule, Flow) async -> ScriptDryRunResult) {
        self.target = target
        self.run = run
    }
}

public struct ScriptDryRunSection: Identifiable, Equatable, Sendable {
    public var id: String { title }
    public var title: String
    public var rows: [DiffRow]
}

public struct ScriptDryRunReport: Equatable, Sendable {
    public var sections: [ScriptDryRunSection]
    public var changes: [String]
    public var logs: [String]
    public var error: String?

    public var hasChanges: Bool { sections.contains { !$0.rows.isEmpty } }

    public init(original: Flow, result: ScriptDryRunResult) {
        let after = Flow(
            id: original.id,
            connectionID: original.connectionID,
            request: result.request,
            response: result.response,
            startedAt: original.startedAt,
            duration: original.duration,
            requestBodyBytes: result.requestBody.count,
            responseBodyBytes: result.responseBody?.count ?? original.responseBodyBytes,
            requestBody: result.requestBody,
            responseBody: result.responseBody ?? original.responseBody,
            reason: original.reason
        )
        let comparison = FlowComparison(
            left: FlowRecord(number: 0, flow: original, isCompleted: true),
            right: FlowRecord(number: 1, flow: after, isCompleted: true)
        )
        func changed(_ rows: [DiffRow]) -> [DiffRow] {
            rows.filter { $0.kind != .same }.enumerated().map { index, row in
                var copy = row
                copy.id = index
                return copy
            }
        }
        var sections: [ScriptDryRunSection] = []
        for side in DiffSide.allCases {
            if side == .response && original.response == nil && result.response == nil { continue }
            let prefix = side == .request ? "Request" : "Response"
            sections.append(ScriptDryRunSection(title: prefix + (side == .request ? " line" : " status"), rows: changed([comparison.startLine(side)])))
            sections.append(ScriptDryRunSection(title: prefix + " header", rows: changed(comparison.headers(side, ignoreVolatile: false).rows)))
            sections.append(ScriptDryRunSection(title: prefix + " body", rows: changed(comparison.body(side))))
        }
        self.sections = sections.filter { !$0.rows.isEmpty }
        changes = [
            result.requestChanges.isEmpty ? nil : "Request: " + result.requestChanges.joined(separator: ", "),
            result.responseChanges.isEmpty ? nil : "Response: " + result.responseChanges.joined(separator: ", "),
        ].compactMap { $0 }
        logs = result.logs
        error = result.error
    }
}

extension WorkspaceModel {
    public var scriptDryRunTarget: ScriptDryRunTarget? {
        guard let record = selectedRecord, !record.isConnect else { return nil }
        return ScriptDryRunTarget(label: "#" + String(record.number) + " " + record.flow.request.method.uppercased() + " " + record.displayURL, flow: record.fullFlow)
    }

    public func runScript(_ rule: ScriptRule, on flow: Flow) async -> ScriptDryRunResult {
        guard let server = activeServer else {
            return ScriptDryRunResult(request: flow.request, requestBody: flow.requestBody, response: flow.response, responseBody: flow.response == nil ? nil : flow.responseBody, error: "Proxy chưa chạy")
        }
        return await server.runScript(rule, on: flow)
    }

    public var scriptDryRunner: ScriptDryRunner {
        ScriptDryRunner(
            target: { [weak self] in self?.scriptDryRunTarget },
            run: { [weak self] rule, flow in
                guard let self else {
                    return ScriptDryRunResult(request: flow.request, requestBody: flow.requestBody, response: flow.response, responseBody: nil, error: "Không có phiên")
                }
                return await self.runScript(rule, on: flow)
            }
        )
    }
}
