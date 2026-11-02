import Domain
import Foundation
import Observation

public struct RemoteAccessActions: Sendable {
    public var persist: @Sendable (RemoteAccessSettings) throws -> Void
    public var apply: @MainActor @Sendable (RemoteAccessSettings) async -> Void
    public var approve: @MainActor @Sendable (String) async -> Void
    public var deny: @MainActor @Sendable (String) async -> Void

    public init(
        persist: @escaping @Sendable (RemoteAccessSettings) throws -> Void,
        apply: @escaping @MainActor @Sendable (RemoteAccessSettings) async -> Void,
        approve: @escaping @MainActor @Sendable (String) async -> Void,
        deny: @escaping @MainActor @Sendable (String) async -> Void
    ) {
        self.persist = persist
        self.apply = apply
        self.approve = approve
        self.deny = deny
    }
}

@Observable
@MainActor
public final class RemoteAccessModel {
    public private(set) var settings: RemoteAccessSettings
    public private(set) var pending: [RemoteAccessRequest] = []
    public private(set) var lastError: String?
    @ObservationIgnored private let actions: RemoteAccessActions

    public init(settings: RemoteAccessSettings, actions: RemoteAccessActions) {
        self.settings = settings
        self.actions = actions
    }

    public func commit(_ change: (inout RemoteAccessSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        do {
            try actions.persist(next)
            lastError = nil
        } catch {
            lastError = "Không lưu được cấu hình thiết bị ngoài: " + error.localizedDescription
        }
        let apply = actions.apply
        Task { await apply(next) }
    }

    public func applyCurrent() async {
        await actions.apply(settings)
    }

    public func setEnabled(_ enabled: Bool) {
        commit { $0.isEnabled = enabled }
    }

    public func setRequireApproval(_ require: Bool) {
        commit { $0.requireApproval = require }
    }

    @discardableResult
    public func addClient(_ text: String) -> Bool {
        let entry = text.trimmingCharacters(in: .whitespaces)
        guard Self.isValidClient(entry) else { return false }
        commit { settings in
            if !settings.allowedClients.contains(entry) { settings.allowedClients.append(entry) }
        }
        return true
    }

    public func removeClient(_ entry: String) {
        commit { $0.allowedClients.removeAll { $0 == entry } }
    }

    public func receive(_ request: RemoteAccessRequest) {
        guard !settings.allowedClients.contains(request.ip), !pending.contains(where: { $0.ip == request.ip }) else { return }
        pending.append(request)
    }

    public func approve(_ request: RemoteAccessRequest) async {
        pending.removeAll { $0.ip == request.ip }
        commit { settings in
            if !settings.allowedClients.contains(request.ip) { settings.allowedClients.append(request.ip) }
        }
        await actions.approve(request.ip)
    }

    public func deny(_ request: RemoteAccessRequest) async {
        pending.removeAll { $0.ip == request.ip }
        await actions.deny(request.ip)
    }

    public static func isValidClient(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 2, let address = parts.first, !address.isEmpty else { return false }
        let isV4 = address.split(separator: ".", omittingEmptySubsequences: false).count == 4 && address.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
        let isV6 = !isV4 && address.contains(":") && address.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." } && address.split(separator: ":", omittingEmptySubsequences: false).count <= 8
        guard isV4 || isV6 else { return false }
        guard parts.count == 2 else { return true }
        guard let prefix = Int(parts[1]) else { return false }
        return (0...(isV4 ? 32 : 128)).contains(prefix)
    }
}

extension WorkspaceModel {
    public func updateRemoteAccess(_ settings: RemoteAccessSettings) async {
        currentRemoteAccess = settings
        await activeServer?.updateRemoteAccess(settings)
    }

    public func approveRemote(ip: String) async {
        await activeServer?.approveRemote(ip: ip)
    }

    public func denyRemote(ip: String) async {
        await activeServer?.denyRemote(ip: ip)
    }

    func consumeRemoteRequests(_ stream: AsyncStream<RemoteAccessRequest>) {
        remoteTask?.cancel()
        remoteTask = Task { [weak self] in
            for await request in stream {
                guard let self else { return }
                self.remoteAccess?.receive(request)
            }
        }
    }
}
