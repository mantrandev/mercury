import Domain
import Foundation

extension WorkspaceModel {
    static let composeMatchWindow: TimeInterval = 60

    public func attach(_ compose: ComposeModel) {
        self.compose = compose
        compose.endpoint = { [weak self] in
            guard let self, case .running(let host, let port) = self.proxyState else { return nil }
            return ComposeEndpoint(host: host, port: port)
        }
        compose.anchors = { [weak self] in
            guard let file = self?.certificate?.fileURL, let pem = try? String(contentsOf: file, encoding: .utf8) else { return [] }
            return ComposeSender.certificatesDER(pem: pem)
        }
        compose.onSend = { [weak self] target in self?.expectComposed(target) }
    }

    public func expectComposed(_ target: ComposeTarget) {
        let now = Date()
        composeTargets.removeAll { now.timeIntervalSince($0.sentAt) > Self.composeMatchWindow }
        composeTargets.append(target)
    }

    func selectComposed(_ changes: [FlowStore.Change]) {
        for case .inserted(let id) in changes {
            guard let record = store.record(id: id),
                  let index = composeTargets.firstIndex(where: { $0.matches(record) })
            else { continue }
            composeTargets.remove(at: index)
            selectedIDs = [id]
            selection = id
        }
    }

    public func repeatFlows(_ ids: [UUID]) {
        guard let compose else { return }
        let flows = ids.compactMap { store.record(id: $0) }.filter { !$0.isConnect }.map(\.fullFlow)
        guard !flows.isEmpty else {
            flash("Không gửi lại được tunnel CONNECT. Bật giải mã để thấy request bên trong.")
            return
        }
        Task {
            for flow in flows {
                if let outcome = await compose.resend(flow), case .failed(let message) = outcome {
                    flash("Gửi lại thất bại: " + message)
                } else if let error = compose.error {
                    flash("Gửi lại thất bại: " + error)
                }
            }
        }
    }

    public var selectedTestURL: String? {
        guard let record = selectedRecord, !record.isConnect else { return nil }
        return record.flow.request.rawURL.flatMap { $0.hasPrefix("http") ? $0 : nil } ?? record.flow.request.url.absoluteString
    }

    public func composeFrom(_ id: UUID) {
        guard let compose, let record = store.record(id: id) else { return }
        compose.load(record.fullFlow)
    }
}
