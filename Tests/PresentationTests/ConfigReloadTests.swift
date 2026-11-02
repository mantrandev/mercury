import Domain
import Foundation
import Persistence
import Testing
@testable import Presentation

@MainActor
final class NoticeLog {
    var items: [String] = []
}

@MainActor
struct ConfigReloadTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func externalRuleEditsReloadButOwnWritesDoNot() async throws {
        let store = RuleSetStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-reload-\(UUID().uuidString)/rules.json"))
        var applied: [RuleSet] = []
        let notices = NoticeLog()
        let rules = RulesModel(ruleSet: RuleSet(), mapLocalDirectory: FileManager.default.temporaryDirectory, persist: { try store.save($0) }, apply: { applied.append($0) })
        let watcher = FileChangeWatcher(url: store.url, debounce: .milliseconds(30)) {
            Task { @MainActor in
                if let set = try? store.load(), rules.reloadFromDisk(set) { notices.items.append("Đã nạp lại rules từ file") }
            }
        }
        watcher.start()

        rules.save(Rule(name: "own", matcher: RuleMatcher(pattern: "*://a.dev/*"), action: .block(.dropConnection)))
        try await waitUntil { applied.count == 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(notices.items.isEmpty)
        #expect(applied.count == 1)

        var external = try store.load()
        external.rules.append(Rule(name: "from cli", matcher: RuleMatcher(pattern: "*://b.dev/*"), action: .block(.returnStatus(418))))
        try store.save(external)
        try await waitUntil { notices.items.count == 1 }
        #expect(notices.items == ["Đã nạp lại rules từ file"])
        #expect(rules.ruleSet.rules.map(\.name) == ["own", "from cli"])
        try await waitUntil { applied.count == 2 }
        #expect(applied.last?.rules.count == 2)
        try await Task.sleep(for: .milliseconds(200))
        #expect(notices.items.count == 1)
        #expect(applied.count == 2)
        watcher.stop()
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    @Test func networkReloadKeepsPasswordAndSkipsEqualSettings() async throws {
        var applied: [NetworkSettings] = []
        let secrets = SecretBox("s3cret")
        let network = NetworkModel(settings: NetworkSettings(externalProxy: ExternalProxy(kind: .http, host: "p", port: 1)), persist: { _ in }, apply: { applied.append($0) }, secrets: secrets.store)
        #expect(!network.reloadFromDisk(NetworkSettings(externalProxy: ExternalProxy(kind: .http, host: "p", port: 1))))
        #expect(network.reloadFromDisk(NetworkSettings(externalProxy: ExternalProxy(kind: .http, host: "p", port: 2), socks: SOCKSSettings(isEnabled: true))))
        #expect(network.settings.externalProxy?.password == "s3cret")
        #expect(network.settings.externalProxy?.port == 2)
        try await waitUntil { applied.count == 1 }
        #expect(applied.first?.socks.isEnabled == true)
        #expect(secrets.writes.isEmpty)
    }
}
