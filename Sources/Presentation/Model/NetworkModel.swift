import Domain
import Foundation
import Observation
import os

public struct SecretStore: Sendable {
    public var read: @Sendable () -> String?
    public var write: @Sendable (String?) throws -> Void

    public init(read: @escaping @Sendable () -> String?, write: @escaping @Sendable (String?) throws -> Void) {
        self.read = read
        self.write = write
    }
}

public enum NetworkTab: String, CaseIterable, Identifiable, Sendable {
    case conditions
    case dns
    case externalProxy
    case reverseProxy

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .conditions: "Network Conditions"
        case .dns: "DNS Spoofing"
        case .externalProxy: "External Proxy"
        case .reverseProxy: "Reverse Proxy"
        }
    }

    public var symbol: String {
        switch self {
        case .conditions: "tortoise"
        case .dns: "signpost.right"
        case .externalProxy: "arrow.triangle.turn.up.right.circle"
        case .reverseProxy: "arrow.uturn.left.circle"
        }
    }
}

public struct NetworkBadge: Identifiable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var symbol: String
    public var detail: String
    public var tab: NetworkTab
}

@Observable
@MainActor
public final class NetworkModel {
    private static let logger = Logger(subsystem: "proxy_woman", category: "Network")

    public private(set) var settings: NetworkSettings
    public var tab = NetworkTab.conditions
    public private(set) var lastError: String?
    public private(set) var liveSOCKSPort: Int?
    @ObservationIgnored public var resolveSOCKSPort: (@MainActor () async -> Int?)?
    @ObservationIgnored public var openWindow: (() -> Void)?
    @ObservationIgnored private let persist: (NetworkSettings) throws -> Void
    @ObservationIgnored private let apply: (NetworkSettings) async -> Void
    @ObservationIgnored private let secrets: SecretStore

    public init(settings: NetworkSettings, persist: @escaping (NetworkSettings) throws -> Void, apply: @escaping (NetworkSettings) async -> Void, secrets: SecretStore) {
        var loaded = settings
        if loaded.externalProxy != nil { loaded.externalProxy?.password = secrets.read() }
        self.settings = loaded
        self.persist = persist
        self.apply = apply
        self.secrets = secrets
    }

    public func open(_ tab: NetworkTab) {
        self.tab = tab
        openWindow?()
    }

    public func commit(_ change: (inout NetworkSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        let previousPassword = settings.externalProxy?.password
        settings = next
        lastError = nil
        do {
            try persist(next)
        } catch {
            lastError = "Không lưu được network.json: " + error.localizedDescription
            Self.logger.error("save network failed: \(String(describing: error), privacy: .public)")
        }
        let password = next.externalProxy?.password
        if password != previousPassword {
            do {
                try secrets.write(password)
            } catch {
                lastError = "Không lưu được mật khẩu vào Keychain: " + error.localizedDescription
            }
        }
        let apply = apply
        Task { [weak self] in
            await apply(next)
            await self?.refreshLivePorts()
        }
    }

    public func applyCurrent() async {
        await apply(settings)
        await refreshLivePorts()
    }

    @discardableResult
    public func reloadFromDisk(_ next: NetworkSettings) -> Bool {
        var merged = next
        if merged.externalProxy != nil {
            merged.externalProxy?.password = settings.externalProxy?.password ?? secrets.read()
        }
        guard merged != settings else { return false }
        settings = merged
        lastError = nil
        let apply = apply
        Task { [weak self] in
            await apply(merged)
            await self?.refreshLivePorts()
        }
        return true
    }

    public func refreshLivePorts() async {
        guard let resolveSOCKSPort else { return }
        let port = settings.socks.isEnabled ? await resolveSOCKSPort() : nil
        if port != liveSOCKSPort { liveSOCKSPort = port }
    }

    public func saveCondition(_ rule: NetworkConditionRule) {
        commit { settings in
            if let index = settings.networkConditions.firstIndex(where: { $0.id == rule.id }) {
                settings.networkConditions[index] = rule
            } else {
                settings.networkConditions.append(rule)
            }
        }
    }

    public func setConditionEnabled(_ id: UUID, _ enabled: Bool) {
        commit { settings in
            for index in settings.networkConditions.indices where settings.networkConditions[index].id == id {
                settings.networkConditions[index].isEnabled = enabled
            }
        }
    }

    public func deleteCondition(_ id: UUID) {
        commit { $0.networkConditions.removeAll { $0.id == id } }
    }

    public func saveDNS(_ entry: DNSOverride) {
        commit { settings in
            if let index = settings.dnsOverrides.firstIndex(where: { $0.id == entry.id }) {
                settings.dnsOverrides[index] = entry
            } else {
                settings.dnsOverrides.append(entry)
            }
        }
    }

    public func setDNSEnabled(_ id: UUID, _ enabled: Bool) {
        commit { settings in
            for index in settings.dnsOverrides.indices where settings.dnsOverrides[index].id == id {
                settings.dnsOverrides[index].isEnabled = enabled
            }
        }
    }

    public func deleteDNS(_ id: UUID) {
        commit { $0.dnsOverrides.removeAll { $0.id == id } }
    }

    public func setExternalProxy(_ proxy: ExternalProxy?) {
        commit { $0.externalProxy = proxy }
    }

    public func setExternalProxyEnabled(_ enabled: Bool) {
        commit { $0.externalProxy?.isEnabled = enabled }
    }

    public func saveReverse(_ rule: ReverseProxyRule) {
        commit { settings in
            if let index = settings.reverseProxies.firstIndex(where: { $0.id == rule.id }) {
                settings.reverseProxies[index] = rule
            } else {
                settings.reverseProxies.append(rule)
            }
        }
    }

    public func setReverseEnabled(_ id: UUID, _ enabled: Bool) {
        commit { settings in
            for index in settings.reverseProxies.indices where settings.reverseProxies[index].id == id {
                settings.reverseProxies[index].isEnabled = enabled
            }
        }
    }

    public func deleteReverse(_ id: UUID) {
        commit { $0.reverseProxies.removeAll { $0.id == id } }
    }

    public func setSOCKSEnabled(_ enabled: Bool) {
        commit { $0.socks.isEnabled = enabled }
    }

    public func socksAddress(proxyHost: String, proxyPort: Int) -> String {
        proxyHost + ":" + String(liveSOCKSPort ?? settings.socks.port ?? proxyPort + 1)
    }

    public var badges: [NetworkBadge] {
        var result: [NetworkBadge] = []
        let throttles = settings.networkConditions.filter(\.isEnabled)
        if let first = throttles.first {
            let text = first.profile.name + (throttles.count > 1 ? " +" + String(throttles.count - 1) : "")
            let detail = throttles.map { rule in
                rule.profile.name + " · " + NetworkText.profile(rule.profile) + " · " + (rule.matcher?.pattern ?? "mọi request")
            }.joined(separator: "\n")
            result.append(NetworkBadge(id: "throttle", text: text, symbol: "tortoise.fill", detail: "Đang giả lập mạng chậm\n" + detail, tab: .conditions))
        }
        if let proxy = settings.externalProxy, proxy.isEnabled {
            result.append(NetworkBadge(id: "external", text: "Qua proxy", symbol: "arrow.triangle.turn.up.right.circle.fill", detail: "Traffic đi tiếp qua " + NetworkText.proxy(proxy), tab: .externalProxy))
        }
        return result
    }
}

public enum NetworkText {
    public static func speed(_ kbps: Int?) -> String {
        guard let kbps else { return "không giới hạn" }
        if kbps >= 1000 { return NumberText.decimal(Double(kbps) / 1000, digits: kbps % 1000 == 0 ? 0 : 1) + " Mbps" }
        return String(kbps) + " Kbps"
    }

    public static func profile(_ profile: NetworkProfile) -> String {
        var parts = ["↓ " + speed(profile.downloadKbps), "↑ " + speed(profile.uploadKbps)]
        if profile.latencyMs > 0 { parts.append("+" + String(profile.latencyMs) + " ms") }
        if profile.packetLossPercent > 0 { parts.append("mất " + NumberText.decimal(profile.packetLossPercent, digits: 0) + "% gói") }
        return parts.joined(separator: " · ")
    }

    public static func proxy(_ proxy: ExternalProxy) -> String {
        (proxy.kind == .http ? "HTTP " : "SOCKS5 ") + proxy.host + ":" + String(proxy.port) + (proxy.username.map { " · " + $0 } ?? "")
    }
}

extension WorkspaceModel {
    public func updateNetworkSettings(_ settings: NetworkSettings) async {
        currentNetwork = settings
        await activeServer?.updateNetworkSettings(settings)
    }
}
