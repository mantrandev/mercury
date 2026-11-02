import Foundation

extension WorkspaceModel {
    static let bodyTextQueue = DispatchQueue(label: "proxy_woman.body-text", qos: .utility, attributes: .concurrent)

    func scheduleBodyTexts(_ changes: [FlowStore.Change]) {
        var jobs: [BodyTextJob] = []
        for change in changes {
            switch change {
            case .inserted(let id), .updated(let id):
                if let job = store.record(id: id)?.bodyTextJob { jobs.append(job) }
            case .ignored:
                continue
            }
        }
        guard !jobs.isEmpty else { return }
        let batch = jobs
        Self.bodyTextQueue.async { [weak self] in
            let results = batch.map { $0.run() }
            Task { @MainActor [weak self] in
                self?.enqueueBodyTexts(results)
            }
        }
    }

    func enqueueBodyTexts(_ results: [BodyTextResult]) {
        pendingBodyTexts.append(contentsOf: results)
        guard bodyTextFlush == nil else { return }
        bodyTextFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.applyBodyTexts()
        }
    }

    public func applyBodyTexts() {
        bodyTextFlush?.cancel()
        bodyTextFlush = nil
        let results = pendingBodyTexts
        pendingBodyTexts.removeAll()
        let applied = results.filter { store.attachBodyText($0) }.map(\.id)
        guard !applied.isEmpty else { return }
        replaceVisible(applied)
    }
}
