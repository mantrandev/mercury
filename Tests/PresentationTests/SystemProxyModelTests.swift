import Domain
import Foundation
import Presentation
import Testing

struct FakeCancelled: Error, CustomStringConvertible {
    var description: String { "cancelled" }
}

actor FakeSystemProxy: SystemProxyController {
    var state: SystemProxyState
    var cancelWrites = false
    private(set) var enableCalls: [(String, Int, [String])] = []
    private(set) var restoreCalls: [SystemProxyState] = []

    init(state: SystemProxyState) {
        self.state = state
    }

    func currentState() async throws -> SystemProxyState { state }

    func enable(host: String, port: Int, bypass: [String]) async throws {
        if cancelWrites { throw FakeCancelled() }
        enableCalls.append((host, port, bypass))
        state = SystemProxyState(services: state.services.map {
            ServiceProxyState(service: $0.service, http: ProxyEndpoint(enabled: true, host: host, port: port), https: ProxyEndpoint(enabled: true, host: host, port: port), bypass: bypass)
        })
    }

    func restore(_ previous: SystemProxyState) async throws {
        if cancelWrites { throw FakeCancelled() }
        restoreCalls.append(previous)
        state = previous
    }

    func set(_ state: SystemProxyState) { self.state = state }
    func setCancel(_ value: Bool) { cancelWrites = value }
}

@MainActor
struct SystemProxyModelTests {
    private let original = SystemProxyState(services: [
        ServiceProxyState(service: "Wi-Fi", http: ProxyEndpoint(enabled: true, host: "10.0.0.2", port: 3128), https: .disabled, bypass: ["*.corp"]),
        ServiceProxyState(service: "USB 10/100 LAN", http: .disabled, https: .disabled, bypass: []),
    ])

    private func makeStore() -> PreviousProxyStore {
        PreviousProxyStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-proxy-\(UUID().uuidString)/previous-proxy.json"))
    }

    @Test func enableThenDisableRestoresExactPreviousState() async {
        let fake = FakeSystemProxy(state: original)
        let store = makeStore()
        let model = SystemProxyModel(controller: fake, store: store, host: "127.0.0.1", port: 9091, bypass: { ["*.local", "localhost"] }, pollInterval: .seconds(60))
        await model.onLaunch()
        #expect(model.status == .off)
        await model.enable()
        #expect(model.status == .on)
        #expect(store.load() == original)
        #expect(await fake.enableCalls.first?.2 == ["*.local", "localhost"])
        #expect(await fake.state.points(toHost: "127.0.0.1", port: 9091))
        let restored = await model.disable()
        #expect(restored)
        #expect(model.status == .off)
        #expect(await fake.state == original)
        #expect(store.load() == nil)
    }

    @Test func previousStatePointingToProxyWomanIsTurnedOff() async {
        let pointing = SystemProxyState(services: [
            ServiceProxyState(service: "Wi-Fi", http: ProxyEndpoint(enabled: true, host: "localhost", port: 9091), https: ProxyEndpoint(enabled: true, host: "127.0.0.1", port: 9091), bypass: []),
        ])
        let fake = FakeSystemProxy(state: pointing)
        let store = makeStore()
        let model = SystemProxyModel(controller: fake, store: store, host: "127.0.0.1", port: 9091, pollInterval: .seconds(60))
        await model.enable()
        await model.disable()
        let final = await fake.state
        #expect(final.services[0].http.enabled == false)
        #expect(final.services[0].https.enabled == false)
    }

    @Test func leftoverFileShowsBannerAndIsNotAutoRestored() async throws {
        let fake = FakeSystemProxy(state: SystemProxyState(services: [
            ServiceProxyState(service: "Wi-Fi", http: ProxyEndpoint(enabled: true, host: "127.0.0.1", port: 9091), https: ProxyEndpoint(enabled: true, host: "127.0.0.1", port: 9091), bypass: []),
        ]))
        let store = makeStore()
        try store.save(original)
        let model = SystemProxyModel(controller: fake, store: store, host: "127.0.0.1", port: 9091, pollInterval: .seconds(60))
        await model.onLaunch()
        #expect(model.leftover == original)
        #expect(model.status == .on)
        #expect(await fake.restoreCalls.isEmpty)
        await model.restoreLeftover()
        #expect(model.leftover == nil)
        #expect(await fake.state == original)
        #expect(store.load() == nil)
    }

    @Test func enablingWithLeftoverKeepsTheOriginalSavedState() async throws {
        let fake = FakeSystemProxy(state: SystemProxyState(services: []))
        let store = makeStore()
        try store.save(original)
        await fake.set(SystemProxyState(services: [ServiceProxyState(service: "Wi-Fi", http: .disabled, https: .disabled, bypass: [])]))
        let model = SystemProxyModel(controller: fake, store: store, host: "127.0.0.1", port: 9091, pollInterval: .seconds(60))
        await model.enable()
        #expect(store.load() == original)
    }

    @Test func detectsOverrideAndReclaims() async {
        let fake = FakeSystemProxy(state: original)
        let store = makeStore()
        let model = SystemProxyModel(controller: fake, store: store, host: "127.0.0.1", port: 9091, pollInterval: .seconds(60))
        await model.enable()
        await model.checkOverride()
        #expect(model.status == .on)
        await fake.set(SystemProxyState(services: [
            ServiceProxyState(service: "Wi-Fi", http: ProxyEndpoint(enabled: true, host: "127.0.0.1", port: 9090), https: ProxyEndpoint(enabled: true, host: "127.0.0.1", port: 9090), bypass: []),
        ]))
        await model.checkOverride()
        #expect(model.status == .overridden("127.0.0.1:9090"))
        await model.reclaim()
        #expect(model.status == .on)
        #expect(store.load() == original)
        await model.disable()
        #expect(await fake.state == original)
    }

    @Test func notHoldingNeverReportsOverride() async {
        let fake = FakeSystemProxy(state: original)
        let model = SystemProxyModel(controller: fake, store: makeStore(), host: "127.0.0.1", port: 9091, pollInterval: .seconds(60))
        await model.onLaunch()
        await model.checkOverride()
        #expect(model.status == .off)
    }

    @Test func cancelledRestoreKeepsFileAndStaysOn() async {
        let fake = FakeSystemProxy(state: original)
        let store = makeStore()
        let model = SystemProxyModel(controller: fake, store: store, host: "127.0.0.1", port: 9091, pollInterval: .seconds(60))
        await model.enable()
        await fake.setCancel(true)
        await model.prepareForQuit()
        #expect(store.load() == original)
        #expect(model.status == .on)
        #expect(model.message?.hasPrefix("Đã huỷ") == true)
    }

    @Test func trustActionsDriveStatus() async {
        final class Box: @unchecked Sendable { var trusted = false }
        let box = Box()
        let actions = CATrustActions(isTrusted: { box.trusted }, trust: { box.trusted = true }, untrust: { box.trusted = false })
        let model = SystemProxyModel(controller: FakeSystemProxy(state: original), store: makeStore(), host: "127.0.0.1", port: 9091, trust: actions, pollInterval: .seconds(60))
        await model.onLaunch()
        #expect(model.trustStatus == .notTrusted)
        await model.trustCA()
        #expect(model.trustStatus == .trusted)
        await model.untrustCA()
        #expect(model.trustStatus == .notTrusted)
    }
}

@MainActor
struct DeadPreviousProxyTests {
    private let proxyman = ProxyEndpoint(enabled: true, host: "127.0.0.1", port: 9090)
    private let corporate = ProxyEndpoint(enabled: true, host: "10.0.0.2", port: 3128)

    private func run(previous: SystemProxyState, alive: Set<String>) async -> (FakeSystemProxy, SystemProxyModel) {
        let fake = FakeSystemProxy(state: previous)
        let store = PreviousProxyStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-dead-\(UUID().uuidString)/previous-proxy.json"))
        let model = SystemProxyModel(controller: fake, store: store, host: "127.0.0.1", port: 9091, pollInterval: .seconds(60)) { host, port in
            alive.contains(host + ":" + String(port))
        }
        await model.enable()
        await model.disable()
        return (fake, model)
    }

    @Test func deadPreviousProxyIsTurnedOffNotRestored() async {
        let previous = SystemProxyState(services: [ServiceProxyState(service: "Wi-Fi", http: proxyman, https: proxyman, bypass: ["*.local"])])
        let (fake, model) = await run(previous: previous, alive: [])
        let restores = await fake.restoreCalls
        #expect(restores.count == 1)
        #expect(restores[0].services[0].http == .disabled)
        #expect(restores[0].services[0].https == .disabled)
        #expect(restores[0].services[0].bypass == ["*.local"])
        #expect(model.message == "Proxy cũ 127.0.0.1:9090 không còn chạy nên đã tắt system proxy.")
        #expect(model.status == .off)
    }

    @Test func alivePreviousProxyIsRestored() async {
        let previous = SystemProxyState(services: [ServiceProxyState(service: "Wi-Fi", http: proxyman, https: proxyman, bypass: [])])
        let (fake, model) = await run(previous: previous, alive: ["127.0.0.1:9090"])
        #expect(await fake.restoreCalls == [previous])
        #expect(model.message == nil)
    }

    @Test func mixedServicesAreHandledPerEndpoint() async {
        let previous = SystemProxyState(services: [
            ServiceProxyState(service: "Wi-Fi", http: corporate, https: corporate, bypass: []),
            ServiceProxyState(service: "USB 10/100 LAN", http: proxyman, https: corporate, bypass: []),
            ServiceProxyState(service: "Thunderbolt Bridge", http: .disabled, https: .disabled, bypass: []),
        ])
        let (fake, model) = await run(previous: previous, alive: ["10.0.0.2:3128"])
        let restores = await fake.restoreCalls
        #expect(restores.count == 1)
        let services = restores[0].services
        #expect(services[0].http == corporate && services[0].https == corporate)
        #expect(services[1].http == .disabled)
        #expect(services[1].https == corporate)
        #expect(services[2].http == .disabled && services[2].https == .disabled)
        #expect(model.message == "Proxy cũ 127.0.0.1:9090 không còn chạy nên đã tắt system proxy.")
    }
}
