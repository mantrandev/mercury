import Domain
import Foundation
import Observation
import os

public struct PreviousProxyStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/proxy_woman/previous-proxy.json")
    }

    public func load() -> SystemProxyState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SystemProxyState.self, from: data)
    }

    public func save(_ state: SystemProxyState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

public struct CATrustActions: Sendable {
    public var isTrusted: @Sendable () async -> Bool
    public var trust: @Sendable () async throws -> Void
    public var untrust: @Sendable () async throws -> Void

    public init(isTrusted: @escaping @Sendable () async -> Bool, trust: @escaping @Sendable () async throws -> Void, untrust: @escaping @Sendable () async throws -> Void) {
        self.isTrusted = isTrusted
        self.trust = trust
        self.untrust = untrust
    }
}

public enum SystemProxyStatus: Equatable, Sendable {
    case unknown
    case off
    case working
    case on
    case overridden(String)
}

public enum CATrustStatus: Equatable, Sendable {
    case unknown
    case trusted
    case notTrusted
    case unavailable
}

@Observable
@MainActor
public final class SystemProxyModel {
    private static let logger = Logger(subsystem: "proxy_woman", category: "SystemProxy")
    public static let bypassDefaultsKey = "pw.bypassDomains"
    public static let defaultBypass = ["*.local", "169.254/16", "localhost", "127.0.0.1"]

    public private(set) var status: SystemProxyStatus = .unknown
    public private(set) var leftover: SystemProxyState?
    public private(set) var trustStatus: CATrustStatus = .unknown
    public private(set) var message: String?
    public let host: String
    public let port: Int

    @ObservationIgnored private let controller: any SystemProxyController
    @ObservationIgnored private let store: PreviousProxyStore
    @ObservationIgnored private let bypass: () -> [String]
    @ObservationIgnored private let trustActions: CATrustActions?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let probe: @Sendable (String, Int) async -> Bool

    public init(
        controller: any SystemProxyController,
        store: PreviousProxyStore,
        host: String,
        port: Int,
        bypass: @escaping () -> [String] = { SystemProxyModel.defaultBypass },
        trust: CATrustActions? = nil,
        pollInterval: Duration = .seconds(5),
        probe: @escaping @Sendable (String, Int) async -> Bool = { _, _ in true }
    ) {
        self.controller = controller
        self.store = store
        self.host = host
        self.port = port
        self.bypass = bypass
        self.trustActions = trust
        self.pollInterval = pollInterval
        self.probe = probe
    }

    public var isHolding: Bool {
        switch status {
        case .on, .overridden: true
        default: false
        }
    }

    public var address: String { host + ":" + String(port) }

    public var isOverridden: Bool {
        if case .overridden = status { return true }
        return false
    }

    public func onLaunch() async {
        leftover = store.load()
        await refreshTrust()
        guard let current = try? await controller.currentState() else {
            status = .off
            return
        }
        if leftover != nil && current.points(toHost: host, port: port) {
            status = .on
            startPolling()
        } else {
            status = .off
        }
    }

    public func enable() async {
        status = .working
        do {
            let current = try await controller.currentState()
            if store.load() == nil {
                try store.save(current.withoutEndpoints(pointingToHost: host, port: port))
            }
            try await controller.enable(host: host, port: port, bypass: bypass())
            leftover = nil
            status = .on
            message = nil
            startPolling()
            Self.logger.notice("system proxy enabled at \(self.address, privacy: .public)")
        } catch {
            report(error, action: "bật system proxy")
            status = (try? await controller.currentState()).map { $0.points(toHost: host, port: port) ? .on : .off } ?? .off
        }
    }

    public func reclaim() async {
        await enable()
    }

    @discardableResult
    public func disable() async -> Bool {
        let previous = store.load() ?? SystemProxyState(services: [])
        status = .working
        do {
            let base = previous.services.isEmpty ? try await fallbackOff() : previous.withoutEndpoints(pointingToHost: host, port: port)
            let (target, dead) = await withoutDeadEndpoints(base)
            try await controller.restore(target)
            store.remove()
            leftover = nil
            stopPolling()
            status = .off
            message = dead.isEmpty ? nil : "Proxy cũ " + dead.joined(separator: ", ") + " không còn chạy nên đã tắt system proxy."
            Self.logger.notice("system proxy restored")
            return true
        } catch {
            report(error, action: "khôi phục system proxy")
            status = store.load() == nil ? .off : .on
            return false
        }
    }

    public func restoreLeftover() async {
        guard store.load() != nil else {
            leftover = nil
            return
        }
        await disable()
    }

    public func prepareForQuit() async {
        guard isHolding, store.load() != nil else { return }
        stopPolling()
        let restored = await disable()
        if !restored {
            Self.logger.error("system proxy not restored on quit, keeping \(self.store.url.path, privacy: .public)")
        }
    }

    public func checkOverride() async {
        guard isHolding, let current = try? await controller.currentState() else { return }
        if current.points(toHost: host, port: port) {
            if status != .on { status = .on }
        } else {
            let other = current.services.compactMap { service -> String? in
                let endpoint = service.https.enabled ? service.https : service.http
                return endpoint.enabled ? endpoint.host + ":" + String(endpoint.port) : nil
            }.first ?? "proxy tắt"
            let next = SystemProxyStatus.overridden(other)
            if status != next { status = next }
        }
    }

    public func refreshTrust() async {
        guard let trustActions else {
            trustStatus = .unavailable
            return
        }
        trustStatus = await trustActions.isTrusted() ? .trusted : .notTrusted
    }

    public func trustCA() async {
        guard let trustActions else { return }
        do {
            try await trustActions.trust()
            message = nil
        } catch {
            report(error, action: "tin CA")
        }
        await refreshTrust()
    }

    public func untrustCA() async {
        guard let trustActions else { return }
        do {
            try await trustActions.untrust()
            message = nil
        } catch {
            report(error, action: "gỡ tin CA")
        }
        await refreshTrust()
    }

    public func dismissMessage() {
        message = nil
    }

    func withoutDeadEndpoints(_ state: SystemProxyState) async -> (SystemProxyState, [String]) {
        var endpoints: [String: (String, Int)] = [:]
        for service in state.services {
            for endpoint in [service.http, service.https] where endpoint.enabled && !endpoint.host.isEmpty {
                endpoints[endpoint.host + ":" + String(endpoint.port)] = (endpoint.host, endpoint.port)
            }
        }
        let probe = probe
        let alive = await withTaskGroup(of: (String, Bool).self) { group in
            for (key, endpoint) in endpoints {
                group.addTask { (key, await probe(endpoint.0, endpoint.1)) }
            }
            var result: [String: Bool] = [:]
            for await (key, value) in group { result[key] = value }
            return result
        }
        let dead = alive.filter { !$0.value }.map(\.key).sorted()
        func check(_ endpoint: ProxyEndpoint) -> ProxyEndpoint {
            guard endpoint.enabled, alive[endpoint.host + ":" + String(endpoint.port)] == false else { return endpoint }
            return .disabled
        }
        let services = state.services.map { service in
            ServiceProxyState(service: service.service, http: check(service.http), https: check(service.https), bypass: service.bypass)
        }
        return (SystemProxyState(services: services), dead)
    }

    private func fallbackOff() async throws -> SystemProxyState {
        try await controller.currentState().withoutEndpoints(pointingToHost: host, port: port)
    }

    private func report(_ error: Error, action: String) {
        let text = String(describing: error)
        message = text.contains("cancelled") ? "Đã huỷ " + action + "." : "Không " + action + " được: " + text
        Self.logger.error("\(action, privacy: .public) failed: \(text, privacy: .public)")
    }

    private func startPolling() {
        guard pollTask == nil else { return }
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                await self.checkOverride()
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }
}
