import AppKit
import Domain
import Foundation
@testable import Presentation
import SwiftUI
import Testing

@MainActor
struct SnapshotTests {
    nonisolated private static let outputDirectory = ProcessInfo.processInfo.environment["MERCURY_UI_SHOTS"]

    private func spin(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    private func render(selection: UUID, appearance: NSAppearance.Name) -> NSBitmapImageRep {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        model.proxyState = .running(host: "127.0.0.1", port: 9091)
        model.ingest(SampleFlows.events())
        model.acknowledgeNewFlows()
        let records = model.store.records
        model.togglePin([records[1].id, SampleFlows.mappedID])
        model.setMark([records[11].id], .red)
        model.setMark([records[15].id], .blue)
        model.setComment(SampleFlows.mappedID, "Mock profile cho màn Cài đặt, đổi sau khi backend xong")
        model.savedFilters = [
            SavedFilter(name: "API chậm", filter: FilterState(searchText: "host:api duration>500ms")),
            SavedFilter(name: "Có Authorization", filter: FilterState(tokens: [.httpProtocol(.h2)], searchText: "header:authorization")),
        ]
        model.network = sampleNetwork()
        model.selection = selection
        let hosting = NSHostingView(rootView: MainWindow(model: model, inspectorPresented: true).controlSize(.large))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = FocusedWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.setFrame(NSRect(x: -20_000, y: -20_000, width: 1440, height: 900), display: false)
        window.orderFrontRegardless()
        spin(1.5)
        model.ingest(SampleFlows.lateEvents())
        spin(1.0)
        let frameView = window.contentView!.superview!
        let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds)!
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        window.orderOut(nil)
        window.close()
        return rep
    }

    private func write(_ rep: NSBitmapImageRep, name: String, directory: String) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    private func renderView<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name, title: String = "Rules") -> NSBitmapImageRep {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: view.controlSize(.large))
        let window = FocusedWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.title = title
        window.contentView = hosting
        window.orderFrontRegardless()
        spin(1.0)
        let frameView = window.contentView!.superview!
        let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds)!
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        window.orderOut(nil)
        window.close()
        return rep
    }

    private func sampleRules() -> RulesModel {
        let rules = RulesModel(ruleSet: RuleSet(
            rules: [
                Rule(name: "profile mock", matcher: RuleMatcher(pattern: "https://api.acme.dev/v1/profile", methods: ["PUT"], includeSubpaths: false), action: .mapLocal(MapLocalResponse(statusCode: 200, filePath: "/Users/me/Library/Application Support/Mercury/map-local/profile.json"))),
                Rule(name: "orders rỗng", isEnabled: false, matcher: RuleMatcher(pattern: "https://api.acme.dev/v1/orders*", methods: ["GET"]), action: .mapLocal(MapLocalResponse(statusCode: 200, body: Data("{\"orders\":[]}".utf8)))),
                Rule(name: "API sang staging", matcher: RuleMatcher(mode: .regex, pattern: "^https://api\\.acme\\.dev/v2/.*"), action: .mapRemote(MapRemoteTarget(host: "staging.acme.dev", preserveHostHeader: true))),
                Rule(name: "Chặn quảng cáo", matcher: RuleMatcher(pattern: "*://ads.example.com/*"), action: .block(.default)),
                Rule(name: "Chặn telemetry", matcher: RuleMatcher(pattern: "*://telemetry.acme.dev/*"), action: .block(.dropConnection)),
            ],
            allowList: [RuleMatcher(pattern: "*://*.acme.dev/*")],
            allowListEnabled: false,
            breakpoints: [BreakpointRule(name: "Sửa đơn hàng", matcher: RuleMatcher(pattern: "https://api.acme.dev/v1/orders", methods: ["POST"]), onRequest: true, onResponse: true)],
            scripts: [ScriptRule(name: "Gắn X-Debug", matcher: RuleMatcher(pattern: "*://api.acme.dev/*"), source: ScriptDraft.template)]
        ), mapLocalDirectory: FileManager.default.temporaryDirectory, persist: { _ in }, apply: { _ in })
        return rules
    }

    @Test(.enabled(if: outputDirectory != nil))
    func rulesWindowAndMappedFlow() throws {
        let directory = try #require(Self.outputDirectory)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            try write(renderView(RulesWindow(rules: sampleRules()), size: NSSize(width: 760, height: 640), appearance: appearance), name: "rules-\(suffix).png", directory: directory)
            try write(render(selection: SampleFlows.mappedID, appearance: appearance), name: "maplocal-\(suffix).png", directory: directory)
        }
        try write(render(selection: SampleFlows.webSocketID, appearance: .darkAqua), name: "websocket-dark.png", directory: directory)
    }

    private func sampleNetwork() -> NetworkModel {
        NetworkModel(
            settings: NetworkSettings(
                networkConditions: [
                    NetworkConditionRule(name: "3G cho API", matcher: RuleMatcher(pattern: "*://api.acme.dev/*"), profile: .threeG),
                    NetworkConditionRule(name: "Mất mạng CDN", isEnabled: false, matcher: RuleMatcher(pattern: "*://cdn.acme.dev/*"), profile: .fullLoss),
                ],
                dnsOverrides: [DNSOverride(hostPattern: "api.acme.dev", address: "10.0.0.12"), DNSOverride(isEnabled: false, hostPattern: "*.staging.acme.dev", address: "192.168.1.20")],
                externalProxy: ExternalProxy(kind: .http, host: "proxy.corp.local", port: 3128, username: "lan", bypassHosts: ["*.local", "10.0.0.0/8"]),
                socks: SOCKSSettings(isEnabled: true, port: 9093),
                reverseProxies: [ReverseProxyRule(listenPort: 8081, target: "https://api.acme.dev", preserveHostHeader: true)],
                clientCertificates: [ClientCertificate(hostPattern: "api.acme.dev", certificatePath: "/Users/dev/certs/acme-client.p12")]
            ),
            persist: { _ in },
            apply: { _ in },
            secrets: SecretStore(read: { "x" }, write: { _ in })
        )
    }

    @Test(.enabled(if: outputDirectory != nil))
    func devicesWindowTabs() async throws {
        let directory = try #require(Self.outputDirectory)
        let devices = DevicesModel(actions: DeviceActions(
            listSimulators: { [SimulatorInfo(udid: "E3795B8F-9DC3-4A74-A2B6-F304126347E2", name: "iPhone 18 Pro", runtime: "iOS 27.0"), SimulatorInfo(udid: "22ACC74D-83BE-4054-88E1-7A8E3382275A", name: "iPad Air 13-inch", runtime: "iOS 26.5")] },
            installCertificate: { _, _ in },
            lanAddress: { "192.168.1.23" },
            listAndroid: { [AndroidDeviceInfo(serial: "emulator-5554", state: "device", isEmulator: true), AndroidDeviceInfo(serial: "R58M123ABC", state: "unauthorized", isEmulator: false)] },
            setAndroidProxy: { _, _ in }
        ))
        devices.proxyPort = { 9091 }
        devices.caFile = { URL(fileURLWithPath: "/tmp/ca.pem") }
        await devices.refresh()
        await devices.installCertificate(on: "E3795B8F-9DC3-4A74-A2B6-F304126347E2")
        await devices.setAndroidProxy("emulator-5554", enabled: true)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for tab in DeviceTab.allCases where tab != .android || suffix == "dark" {
                devices.tab = tab
                try write(renderView(DevicesWindow(devices: devices, systemProxy: nil), size: NSSize(width: 780, height: tab == .android ? 1500 : 600), appearance: appearance, title: "Thiết bị"), name: "devices-\(tab.rawValue)-\(suffix).png", directory: directory)
            }
        }
    }

    @Test(.enabled(if: outputDirectory != nil))
    func structuredBodyViewers() throws {
        let directory = try #require(Self.outputDirectory)
        let graphQL = Data(#"{"operationName":"GetUser","query":"query GetUser($id: ID!) { user(id: $id) { id name orders(first: 3) { edges { node { id total status } } } } }","variables":{"id":"u_81"}}"#.utf8)
        let inner: [UInt8] = [0x08, 0xA4, 0x12, 0x12, 0x07] + Array("created".utf8)
        var message: [UInt8] = [0x0A, 0x04] + Array("u_81".utf8) + [0x10, 0x96, 0x01, 0x1A, UInt8(inner.count)] + inner + [0x25, 0x00, 0x00, 0x80, 0x3F]
        message += [0x2A, 0x03, 0xFF, 0x00, 0x01]
        let frame: [UInt8] = [0x00] + withUnsafeBytes(of: UInt32(message.count).bigEndian, Array.init) + message
        let trailer = Array("grpc-status: 0\r\n".utf8)
        let grpc = frame + [0x80] + withUnsafeBytes(of: UInt32(trailer.count).bigEndian, Array.init) + trailer
        let cases: [(String, Data, String)] = [
            ("graphql", graphQL, "application/json"),
            ("grpc", Data(grpc), "application/grpc"),
        ]
        for (name, data, type) in cases {
            let view = BodyView(data: data, totalBytes: data.count, headers: [HTTPHeader(name: "Content-Type", value: type)], truncated: false)
                .frame(width: 620, height: 460)
                .background(PWColor.bgSurface)
            try write(renderView(view, size: NSSize(width: 620, height: 460), appearance: .darkAqua, title: "Body"), name: "body-\(name)-dark.png", directory: directory)
        }
    }

    @Test(.enabled(if: outputDirectory != nil))
    func scriptEditorAndRemoteAccess() async throws {
        let directory = try #require(Self.outputDirectory)
        let draft = ScriptDraft(rule: ScriptRule(name: "Gắn X-Debug", matcher: RuleMatcher(pattern: "*://api.acme.dev/*"), source: ScriptDraft.template), testURL: "https://api.acme.dev/v1/orders")
        try write(renderView(ScriptRuleEditor(draft: draft, onSave: { _ in }, onCancel: {}), size: NSSize(width: 760, height: 760), appearance: .darkAqua, title: "Script"), name: "script-editor-dark.png", directory: directory)
        let original = SampleFlows.events().compactMap { if case .completed(let flow) = $0, flow.request.method == "POST", flow.response != nil { flow } else { nil } }.first!
        var edited = original.request
        edited.headers.append(HTTPHeader(name: "X-Debug", value: "1"))
        let dry = ScriptDryRunResult(request: edited, requestBody: Data(#"{"items":[{"sku":"A-17","qty":2}],"coupon":"FALL26","source":"script"}"#.utf8), response: original.response, responseBody: Data(#"{"id":2340,"status":"paid"}"#.utf8), requestChanges: ["header X-Debug", "body"], responseChanges: ["body"], logs: ["onRequest POST https://api.acme.dev/v1/orders?source=web", "warn: total không đổi"])
        let panel = ScriptDryRunPanel(target: ScriptDryRunTarget(label: "#13 POST https://api.acme.dev/v1/orders?source=web", flow: original), report: ScriptDryRunReport(original: original, result: dry), running: false, available: true, run: {})
        try write(renderView(panel.frame(width: 760).background(PWColor.bgSurface), size: NSSize(width: 760, height: 330), appearance: .darkAqua, title: "Chạy thử"), name: "script-dryrun-dark.png", directory: directory)
        let devices = DevicesModel(actions: DeviceActions(listSimulators: { [] }, installCertificate: { _, _ in }, lanAddress: { "192.168.1.23" }))
        devices.proxyPort = { 9091 }
        let remote = RemoteAccessModel(settings: RemoteAccessSettings(isEnabled: true, allowedClients: ["192.168.1.40", "10.0.0.0/24"]), actions: RemoteAccessActions(persist: { _ in }, apply: { _ in }, approve: { _ in }, deny: { _ in }))
        devices.remoteAccess = remote
        await devices.refresh()
        devices.tab = .iOS
        try write(renderView(DevicesWindow(devices: devices, systemProxy: nil), size: NSSize(width: 780, height: 760), appearance: .darkAqua, title: "Thiết bị"), name: "devices-remote-dark.png", directory: directory)
        remote.receive(RemoteAccessRequest(ip: "192.168.1.52"))
        try write(renderView(RemoteRequestBanner(remote: remote).frame(width: 900), size: NSSize(width: 900, height: 60), appearance: .darkAqua, title: "Banner"), name: "remote-request-dark.png", directory: directory)
    }

    @Test(.enabled(if: outputDirectory != nil))
    func androidWithoutAdbAndRuleTestField() async throws {
        let directory = try #require(Self.outputDirectory)
        let devices = DevicesModel(actions: DeviceActions(listSimulators: { [] }, installCertificate: { _, _ in }, lanAddress: { "192.168.1.23" }))
        devices.proxyPort = { 9091 }
        devices.tab = .android
        try write(renderView(DevicesWindow(devices: devices, systemProxy: nil), size: NSSize(width: 780, height: 900), appearance: .darkAqua, title: "Thiết bị"), name: "devices-android-noadb-dark.png", directory: directory)
        let rules = sampleRules()
        rules.selectedURL = { "https://api.acme.dev/v1/orders?page=2" }
        rules.beginNewBreakpoint(matcher: RuleMatcher(pattern: "*://api.acme.dev/v1/*"))
        let draft = try #require(rules.editingBreakpoint)
        try write(renderView(BreakpointRuleEditor(draft: draft, onSave: { _ in }, onCancel: {}), size: NSSize(width: 600, height: 520), appearance: .darkAqua, title: "Breakpoint"), name: "rule-test-field-dark.png", directory: directory)
    }

    @Test(.enabled(if: outputDirectory != nil))
    func onboardingCard() async throws {
        let directory = try #require(Self.outputDirectory)
        let fake = FakeSystemProxy(state: SystemProxyState(services: [ServiceProxyState(service: "Wi-Fi", http: .disabled, https: .disabled, bypass: [])]))
        let systemProxy = SystemProxyModel(
            controller: fake, store: PreviousProxyStore(url: FileManager.default.temporaryDirectory.appending(path: "pw-onboard-shot-\(UUID().uuidString).json")),
            host: "127.0.0.1", port: 9091,
            trust: CATrustActions(isTrusted: { true }, trust: {}, untrust: {}),
            pollInterval: .seconds(600)
        )
        await systemProxy.refreshTrust()
        let model = WorkspaceModel()
        model.proxyState = .running(host: "127.0.0.1", port: 9091)
        model.systemProxy = systemProxy
        UserDefaults.standard.removeObject(forKey: OnboardingProgress.hiddenKey)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            try write(renderView(OnboardingCard(model: model).padding(24), size: NSSize(width: 640, height: 520), appearance: appearance, title: "Bắt đầu"), name: "onboarding-\(suffix).png", directory: directory)
        }
    }

    @Test(.enabled(if: outputDirectory != nil))
    func networkWindowTabs() throws {
        let directory = try #require(Self.outputDirectory)
        let network = sampleNetwork()
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for tab in [NetworkTab.conditions, .externalProxy] {
                network.tab = tab
                try write(renderView(NetworkWindow(network: network), size: NSSize(width: 820, height: 520), appearance: appearance, title: "Mạng"), name: "network-\(tab.rawValue)-\(suffix).png", directory: directory)
            }
        }
        network.tab = .clientCertificate
        try write(renderView(NetworkWindow(network: network), size: NSSize(width: 900, height: 420), appearance: .darkAqua, title: "Mạng"), name: "network-clientCertificate-dark.png", directory: directory)
        network.tab = .dns
        try write(renderView(NetworkWindow(network: network), size: NSSize(width: 820, height: 420), appearance: .darkAqua, title: "Mạng"), name: "network-dns-dark.png", directory: directory)
        network.tab = .reverseProxy
        try write(renderView(NetworkWindow(network: network), size: NSSize(width: 820, height: 420), appearance: .darkAqua, title: "Mạng"), name: "network-reverseProxy-dark.png", directory: directory)
    }

    @Test(.enabled(if: outputDirectory != nil))
    func composeCompareAndSavedFilters() throws {
        let directory = try #require(Self.outputDirectory)
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        model.ingest(SampleFlows.events())
        let records = model.store.records
        let order = try #require(records.first { $0.flow.request.method == "POST" && $0.flow.response != nil })
        let compose = ComposeModel()
        compose.load(order.flow)
        compose.draft.headers.append(ComposeHeader(name: "X-Debug", value: "1"))
        let second = try #require(records.first { $0.host == "api.acme.dev" && $0.id != order.id && $0.flow.response != nil })
        let shown = ComposeHistoryEntry(id: UUID(), date: Date(timeIntervalSince1970: 1_793_520_200), draft: compose.draft, outcome: .response(status: 201, bytes: 233, milliseconds: 96))
        compose.history = [shown, ComposeHistoryEntry(id: UUID(), date: Date(timeIntervalSince1970: 1_793_520_100), draft: ComposeDraft(flow: second.flow), outcome: .failed("Hết thời gian chờ sau 30 s"))]
        compose.activeEntry = shown.id
        let compare = CompareModel()
        let base = order.flow
        let changedBody = Data(#"{"id":2341,"status":"paid","total":{"amount":129000,"currency":"VND"},"items":[{"sku":"A-17","qty":2,"price":64500}],"customer":{"id":"u_81","email":"lan@acme.dev"},"paid":true,"tags":["web","fall"]}"#.utf8)
        let changed = Flow(
            request: base.request,
            response: HTTPResponseHead(statusCode: 200, headers: (base.response?.headers ?? []).map { $0.name == "Date" ? HTTPHeader(name: "Date", value: "Sun, 02 Nov 2026 10:00:00 GMT") : $0 } + [HTTPHeader(name: "X-Request-Id", value: "r-77"), HTTPHeader(name: "X-Cache", value: "MISS")]),
            startedAt: base.startedAt.addingTimeInterval(60), duration: .milliseconds(96), requestBodyBytes: base.requestBodyBytes, responseBodyBytes: changedBody.count,
            requestBody: base.requestBody, responseBody: changedBody, reason: base.reason
        )
        compare.compare(order, FlowRecord(number: order.number + 30, flow: changed, isCompleted: true))
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            try write(renderView(ComposeWindow(compose: compose), size: NSSize(width: 980, height: 600), appearance: appearance, title: "Compose"), name: "compose-\(suffix).png", directory: directory)
            try write(renderView(CompareWindow(compare: compare), size: NSSize(width: 1200, height: 720), appearance: appearance, title: "So sánh"), name: "compare-\(suffix).png", directory: directory)
        }
    }

    @Test(.enabled(if: outputDirectory != nil))
    func mainWindowLightDarkAndTunnelInspector() throws {
        let directory = try #require(Self.outputDirectory)
        let light = render(selection: SampleFlows.selectedDecryptedID, appearance: .aqua)
        #expect(light.pixelsWide >= 1440)
        try write(light, name: "main-light.png", directory: directory)
        let dark = render(selection: SampleFlows.selectedDecryptedID, appearance: .darkAqua)
        try write(dark, name: "main-dark.png", directory: directory)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let tunnel = render(selection: SampleFlows.selectedTunnelID, appearance: appearance)
            try write(tunnel, name: "tunnel-window-\(suffix).png", directory: directory)
            let scale = CGFloat(tunnel.pixelsWide) / 1440
            let crop = CGRect(x: (1440 - 300) * scale, y: 0, width: 300 * scale, height: CGFloat(tunnel.pixelsHigh))
            let cropped = try #require(tunnel.cgImage?.cropping(to: crop))
            try write(NSBitmapImageRep(cgImage: cropped), name: "inspector-tunnel-\(suffix).png", directory: directory)
        }
    }
}

final class FocusedWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}
