import Domain
import Foundation
import os
import Persistence
import Testing
@testable import Presentation

final class SecretBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    private(set) var writes: [String?] = []

    init(_ value: String? = nil) {
        self.value = value
    }

    var store: SecretStore {
        SecretStore(read: { self.lock.withLock { self.value } }, write: { new in self.lock.withLock { self.value = new; self.writes.append(new) } })
    }

    var current: String? { lock.withLock { value } }
}

@MainActor
struct NetworkSettingsTests {
    private func tempStore() -> NetworkSettingsStore {
        NetworkSettingsStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-network-\(UUID().uuidString)/network.json"))
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func storeRoundTripsWithoutPassword() throws {
        let store = tempStore()
        #expect(try store.load() == NetworkSettings())
        let settings = NetworkSettings(
            networkConditions: [NetworkConditionRule(name: "3G api", matcher: RuleMatcher(pattern: "*://api.acme.dev/*"), profile: .threeG)],
            dnsOverrides: [DNSOverride(hostPattern: "api.acme.dev", address: "10.0.0.12")],
            externalProxy: ExternalProxy(kind: .socks5, host: "proxy.corp", port: 1080, username: "lan", password: "s3cret-PW", bypassHosts: ["*.local"]),
            socks: SOCKSSettings(isEnabled: true, port: 9093),
            reverseProxies: [ReverseProxyRule(listenPort: 8081, target: "https://api.acme.dev", preserveHostHeader: true)]
        )
        try store.save(settings)
        let text = try String(contentsOf: store.url, encoding: .utf8)
        #expect(!text.contains("s3cret-PW"))
        #expect(!text.contains("\"password\""))
        var expected = settings
        expected.externalProxy?.password = nil
        #expect(try store.load() == expected)
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    @Test func commitPersistsAppliesAndKeepsPasswordInSecretStore() async throws {
        let store = tempStore()
        let secrets = SecretBox()
        var applied: [NetworkSettings] = []
        let model = NetworkModel(settings: NetworkSettings(), persist: { try store.save($0) }, apply: { applied.append($0) }, secrets: secrets.store)
        model.setExternalProxy(ExternalProxy(kind: .http, host: "proxy.corp", port: 3128, username: "lan", password: "hunter2"))
        try await waitUntil { applied.count == 1 }
        #expect(applied.last?.externalProxy?.password == "hunter2")
        #expect(secrets.current == "hunter2")
        #expect(!(try String(contentsOf: store.url, encoding: .utf8)).contains("hunter2"))

        model.saveCondition(NetworkConditionRule(name: "3G", profile: .threeG))
        try await waitUntil { applied.count == 2 }
        #expect(secrets.writes.count == 1)
        model.saveCondition(model.settings.networkConditions[0])
        try await Task.sleep(for: .milliseconds(20))
        #expect(applied.count == 2)

        let reloaded = NetworkModel(settings: try store.load(), persist: { _ in }, apply: { _ in }, secrets: secrets.store)
        #expect(reloaded.settings.externalProxy?.password == "hunter2")
        #expect(reloaded.settings.networkConditions.map(\.name) == ["3G"])

        model.setExternalProxy(ExternalProxy(kind: .http, host: "proxy.corp", port: 3128))
        #expect(secrets.current == nil)
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    @Test func socksAddressDefaultsToProxyPortPlusOne() {
        let model = NetworkModel(settings: NetworkSettings(socks: SOCKSSettings(isEnabled: true)), persist: { _ in }, apply: { _ in }, secrets: SecretBox().store)
        #expect(model.socksAddress(proxyHost: "127.0.0.1", proxyPort: 9091) == "127.0.0.1:9092")
        let fixed = NetworkModel(settings: NetworkSettings(socks: SOCKSSettings(isEnabled: true, port: 1080)), persist: { _ in }, apply: { _ in }, secrets: SecretBox().store)
        #expect(fixed.socksAddress(proxyHost: "127.0.0.1", proxyPort: 9091) == "127.0.0.1:1080")
    }

    @Test func liveSOCKSPortFromEngineWins() async {
        let model = NetworkModel(settings: NetworkSettings(socks: SOCKSSettings(isEnabled: true)), persist: { _ in }, apply: { _ in }, secrets: SecretBox().store)
        model.resolveSOCKSPort = { 52_001 }
        await model.applyCurrent()
        #expect(model.liveSOCKSPort == 52_001)
        #expect(model.socksAddress(proxyHost: "127.0.0.1", proxyPort: 9091) == "127.0.0.1:52001")
        model.setSOCKSEnabled(false)
        for _ in 0..<100 where model.liveSOCKSPort != nil { await Task.yield() }
        #expect(model.liveSOCKSPort == nil)
        #expect(model.socksAddress(proxyHost: "127.0.0.1", proxyPort: 9091) == "127.0.0.1:9092")
    }

    @Test func badgesReflectThrottleAndExternalProxy() {
        let model = NetworkModel(settings: NetworkSettings(), persist: { _ in }, apply: { _ in }, secrets: SecretBox().store)
        #expect(model.badges.isEmpty)
        model.saveCondition(NetworkConditionRule(name: "chậm", profile: .threeG))
        #expect(model.badges.map(\.text) == ["3G"])
        model.saveCondition(NetworkConditionRule(name: "edge", isEnabled: true, matcher: RuleMatcher(pattern: "*://cdn/*"), profile: .edge))
        #expect(model.badges.map(\.text) == ["3G +1"])
        model.setConditionEnabled(model.settings.networkConditions[0].id, false)
        #expect(model.badges.map(\.text) == ["Edge"])
        model.setExternalProxy(ExternalProxy(isEnabled: false, kind: .http, host: "p", port: 8080))
        #expect(model.badges.map(\.text) == ["Edge"])
        model.setExternalProxyEnabled(true)
        #expect(model.badges.map(\.text) == ["Edge", "Qua proxy"])
        #expect(model.badges.last?.tab == .externalProxy)
        model.deleteCondition(model.settings.networkConditions[1].id)
        model.setExternalProxy(nil)
        #expect(model.badges.isEmpty)
        #expect(NetworkText.profile(.threeG) == "↓ 780 Kbps · ↑ 330 Kbps · +100 ms")
        #expect(NetworkText.profile(.lte).hasPrefix("↓ 10 Mbps"))
    }

    @Test func workspaceForwardsSettingsAndAppliesSavedOnLaunch() async throws {
        let model = WorkspaceModel(batchInterval: .milliseconds(5))
        let saved = NetworkSettings(networkConditions: [NetworkConditionRule(name: "3G", profile: .threeG)])
        await model.updateNetworkSettings(saved)
        let servers = FactoryLog()
        model.start(patterns: [], host: "127.0.0.1", port: 0) { patterns in
            let server = FakeProxyServer()
            servers.calls.append((patterns, server))
            return server
        }
        try await waitUntil { model.proxyState == .running(host: "127.0.0.1", port: 50_000) }
        let network = NetworkModel(settings: NetworkSettings(), persist: { _ in }, apply: { [weak model] in await model?.updateNetworkSettings($0) }, secrets: SecretBox().store)
        model.network = network
        network.saveDNS(DNSOverride(hostPattern: "api.acme.dev", address: "10.0.0.1"))
        let first = try #require(servers.calls.first?.server)
        try await waitUntil { await first.networkUpdates.count == 2 }
        #expect(await first.networkUpdates.first == saved)
        #expect(await first.networkUpdates.last?.dnsOverrides.map(\.address) == ["10.0.0.1"])
        network.setSOCKSEnabled(true)
        try await waitUntil { await first.networkUpdates.count == 3 }
        #expect(await first.networkUpdates.last?.socks.isEnabled == true)
        #expect(model.currentNetwork.socks.isEnabled)
        await model.stop()
    }

    @Test func clientCertificatePasswordStaysOutOfFileAndComesBackFromSecrets() async throws {
        let store = tempStore()
        let boxes = OSAllocatedUnfairLock(initialState: [UUID: SecretBox]())
        let secrets: @Sendable (UUID) -> SecretStore = { id in
            boxes.withLock { all in
                if all[id] == nil { all[id] = SecretBox() }
                return all[id]!.store
            }
        }
        let model = NetworkModel(settings: NetworkSettings(), persist: { try store.save($0) }, apply: { _ in }, secrets: SecretBox().store, certificateSecrets: secrets)
        let certificate = ClientCertificate(hostPattern: "api.acme.dev", certificatePath: "/tmp/client.p12", password: "p12-PW")
        model.saveClientCertificate(certificate)

        let text = try String(contentsOf: store.url, encoding: .utf8)
        #expect(!text.contains("p12-PW"))
        #expect(text.contains("/tmp/client.p12"))
        #expect(boxes.withLock { $0[certificate.id]?.current } == "p12-PW")

        let reopened = NetworkModel(settings: try store.load(), persist: { try store.save($0) }, apply: { _ in }, secrets: SecretBox().store, certificateSecrets: secrets)
        #expect(reopened.settings.clientCertificates == [certificate])

        reopened.deleteClientCertificate(certificate.id)
        #expect(boxes.withLock { $0[certificate.id]?.current } == nil)
        #expect(try store.load().clientCertificates.isEmpty)
    }
}
