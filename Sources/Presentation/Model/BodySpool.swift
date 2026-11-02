import Domain
import Foundation

public struct SpoolJob: Sendable {
    public var id: UUID
    public var revision: Int
    public var request: Data?
    public var response: Data?
    public var webSocket: [(UUID, Data)]
}

public struct SpoolResult: Sendable {
    public var id: UUID
    public var revision: Int
    public var request: Data?
    public var response: Data?
    public var webSocket: [UUID: Data]
    public var bytes: Int
}

public final class BodySpool: @unchecked Sendable {
    public static let threshold = 64 * 1024
    public static let defaultMaxDiskBytes = 2 * 1024 * 1024 * 1024

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches/proxy_woman/bodies", directoryHint: .isDirectory)
    }

    public let directory: URL
    private let queue = DispatchQueue(label: "proxy_woman.body-spool", qos: .utility)
    private var files: [UUID: [URL]] = [:]

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func cleanRoot(_ root: URL = defaultRoot) {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public static func session(root: URL = defaultRoot) -> BodySpool {
        BodySpool(directory: root.appending(path: UUID().uuidString, directoryHint: .isDirectory))
    }

    public static func job(for record: FlowRecord) -> SpoolJob? {
        guard record.isCompleted, !record.isSpooled else { return nil }
        let flow = record.flow
        let request = flow.requestBody.count > threshold ? flow.requestBody : nil
        let response = flow.responseBody.count > threshold ? flow.responseBody : nil
        let webSocket = flow.webSocketMessages.filter { $0.payload.count > threshold }.map { ($0.id, $0.payload) }
        guard request != nil || response != nil || !webSocket.isEmpty else { return nil }
        return SpoolJob(id: record.id, revision: record.revision, request: request, response: response, webSocket: webSocket)
    }

    public func write(_ job: SpoolJob, completion: @escaping @Sendable (SpoolResult?) -> Void) {
        queue.async {
            var written: [URL] = []
            func store(_ data: Data, suffix: String) -> Data? {
                let url = self.directory.appending(path: job.id.uuidString + "-" + suffix)
                do {
                    try data.write(to: url)
                    written.append(url)
                    return try Data(contentsOf: url, options: .alwaysMapped)
                } catch {
                    return nil
                }
            }
            let request = job.request.flatMap { store($0, suffix: "req") }
            let response = job.response.flatMap { store($0, suffix: "res") }
            var webSocket: [UUID: Data] = [:]
            for (messageID, payload) in job.webSocket {
                webSocket[messageID] = store(payload, suffix: "ws-" + messageID.uuidString)
            }
            self.files[job.id, default: []].append(contentsOf: written)
            guard request != nil || response != nil || !webSocket.isEmpty else {
                completion(nil)
                return
            }
            let bytes = (request?.count ?? 0) + (response?.count ?? 0) + webSocket.values.reduce(0) { $0 + $1.count }
            completion(SpoolResult(id: job.id, revision: job.revision, request: request, response: response, webSocket: webSocket, bytes: bytes))
        }
    }

    public func remove(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        queue.async {
            for id in ids {
                for url in self.files.removeValue(forKey: id) ?? [] {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    public func removeAll() {
        queue.async {
            self.files.removeAll()
            try? FileManager.default.removeItem(at: self.directory)
            try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        }
    }

    public func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    public func fileCount() -> Int {
        queue.sync { files.values.reduce(0) { $0 + $1.count } }
    }
}

extension WorkspaceModel {
    func releaseSpools() {
        let released = store.takeReleasedSpools()
        if !released.isEmpty { spool?.remove(released) }
    }

    func spoolCompleted(_ changes: [FlowStore.Change]) {
        guard let spool else { return }
        for change in changes {
            let id: UUID
            switch change {
            case .inserted(let value), .updated(let value): id = value
            case .ignored: continue
            }
            guard let record = store.record(id: id), let job = BodySpool.job(for: record) else { continue }
            spool.write(job) { [weak self] result in
                guard let result else { return }
                Task { @MainActor [weak self] in
                    guard let self else {
                        spool.remove([result.id])
                        return
                    }
                    self.enqueueSpoolResult(result)
                }
            }
        }
    }

    func enqueueSpoolResult(_ result: SpoolResult) {
        pendingSpoolResults.append(result)
        guard spoolFlush == nil else { return }
        spoolFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.applySpoolResults()
        }
    }

    public func applySpoolResults() {
        spoolFlush?.cancel()
        spoolFlush = nil
        let results = pendingSpoolResults
        pendingSpoolResults.removeAll()
        guard !results.isEmpty else { return }
        var orphaned: [UUID] = []
        for result in results where !store.attachSpool(result) {
            if store.record(id: result.id)?.isSpooled != true { orphaned.append(result.id) }
        }
        if !orphaned.isEmpty { spool?.remove(orphaned) }
        if store.lastEvictedCount > 0 { noteEviction() }
        releaseSpools()
        replaceVisible(results.map(\.id))
    }
}
