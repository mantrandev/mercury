import AppKit
import Certificates
import Domain
import Persistence
import Presentation
import ProxyEngine
import SwiftUI
import SystemProxy

@main
struct MercuryApp: App {
    static let patternsKey = "mercury.sslHostPatterns"
    static let savedFiltersKey = "mercury.savedFilters"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: WorkspaceModel
    @State private var rules: RulesModel
    @State private var compose: ComposeModel
    @State private var compare: CompareModel
    @State private var network: NetworkModel
    @State private var devices: DevicesModel

    init() {
        let model = WorkspaceModel()
        BodySpool.cleanRoot()
        model.spool = BodySpool.session()
        let authority: CertificateAuthority?
        do {
            authority = try CertificateAuthority.loadOrCreate()
            model.certificate = CertificateInfo(fileURL: CertificateAuthority.defaultDirectory.appending(path: "ca.pem"), error: nil)
        } catch {
            authority = nil
            model.certificate = CertificateInfo(fileURL: nil, error: String(describing: error))
        }
        let defaults = UserDefaults.standard
        let patterns = (defaults.string(forKey: Self.patternsKey) ?? "")
            .split(separator: "\n")
            .map(String.init)
        model.onPatternsChanged = { patterns in
            UserDefaults.standard.set(patterns.joined(separator: "\n"), forKey: Self.patternsKey)
        }
        model.savedFilters = defaults.data(forKey: Self.savedFiltersKey).map(SavedFilter.decode) ?? []
        model.onSavedFiltersChanged = { filters in
            UserDefaults.standard.set(SavedFilter.encode(filters), forKey: Self.savedFiltersKey)
        }
        let compose = ComposeModel()
        model.attach(compose)
        _compose = State(initialValue: compose)
        let compare = CompareModel()
        model.compare = compare
        _compare = State(initialValue: compare)
        let port = Self.listenPort()
        let liveServer = LiveServer()
        model.start(patterns: patterns, host: "127.0.0.1", port: port) { patterns in
            let server = NIOProxyServer(sslProxying: authority.map { SSLProxyingConfiguration(hostPatterns: patterns, certificates: $0) })
            liveServer.server = server
            return server
        }
        let systemProxy = SystemProxyModel(
            controller: NetworkSetupController(),
            store: PreviousProxyStore(url: PreviousProxyStore.defaultURL),
            host: "127.0.0.1",
            port: port,
            bypass: { Self.bypassList() },
            trust: Self.trustActions(authority: authority, caFile: model.certificate?.fileURL),
            probe: { host, port in await EndpointProbe.isReachable(host: host, port: port) }
        )
        model.systemProxy = systemProxy
        model.archiver = Self.archiver
        let ruleStore = RuleSetStore(url: RuleSetStore.defaultURL)
        let initialRules = (try? ruleStore.load()) ?? RuleSet()
        let rules = RulesModel(
            ruleSet: initialRules,
            mapLocalDirectory: RuleSetStore.mapLocalDirectory,
            persist: { try ruleStore.save($0) },
            apply: { [weak model] ruleSet in await model?.updateRules(ruleSet) }
        )
        model.rulesModel = rules
        rules.selectedURL = { [weak model] in model?.selectedTestURL }
        rules.scriptDryRunner = model.scriptDryRunner
        Task { await model.updateRules(initialRules) }
        let networkStore = NetworkSettingsStore(url: NetworkSettingsStore.defaultURL)
        let keychain = KeychainPasswordStore.externalProxy
        let network = NetworkModel(
            settings: (try? networkStore.load()) ?? NetworkSettings(),
            persist: { try networkStore.save($0) },
            apply: { [weak model] settings in await model?.updateNetworkSettings(settings) },
            secrets: SecretStore(read: { keychain.read() }, write: { try keychain.write($0) }),
            certificateSecrets: { id in
                let store = KeychainPasswordStore.clientCertificate(id)
                return SecretStore(read: { store.read() }, write: { try store.write($0) })
            }
        )
        model.network = network
        network.validateClientCertificate = { ClientCertificateValidator.issue($0) }
        network.resolveSOCKSPort = { await liveServer.server?.socksPort }
        Task { await network.applyCurrent() }
        _network = State(initialValue: network)
        ConfigWatchers.shared.watch(RuleSetStore.defaultURL) { [weak model, weak rules] in
            guard let model, let rules else { return }
            do {
                if rules.reloadFromDisk(try ruleStore.load()) { model.flash("Đã nạp lại rules từ file") }
            } catch {
                model.flash("rules.json đổi nhưng không đọc được: " + error.localizedDescription)
            }
        }
        ConfigWatchers.shared.watch(NetworkSettingsStore.defaultURL) { [weak model, weak network] in
            guard let model, let network else { return }
            do {
                if network.reloadFromDisk(try networkStore.load()) { model.flash("Đã nạp lại cấu hình mạng từ file") }
            } catch {
                model.flash("network.json đổi nhưng không đọc được: " + error.localizedDescription)
            }
        }
        let simulatorTool = SimulatorTool()
        let devices = DevicesModel(actions: DeviceActions(
            listSimulators: { try await simulatorTool.bootedDevices().map { SimulatorInfo(udid: $0.udid, name: $0.name, runtime: $0.runtime) } },
            installCertificate: { udid, file in try await simulatorTool.installRootCertificate(udid: udid, caFile: file) },
            lanAddress: { LANAddress.primary() },
            listAndroid: Self.androidList(),
            setAndroidProxy: Self.androidSetProxy()
        ))
        model.attach(devices)
        let remoteStore = RemoteAccessStore(url: RemoteAccessStore.defaultURL)
        let remoteAccess = RemoteAccessModel(
            settings: (try? remoteStore.load()) ?? RemoteAccessSettings(),
            actions: RemoteAccessActions(
                persist: { try remoteStore.save($0) },
                apply: { [weak model] settings in await model?.updateRemoteAccess(settings) },
                approve: { [weak model] ip in await model?.approveRemote(ip: ip) },
                deny: { [weak model] ip in await model?.denyRemote(ip: ip) }
            )
        )
        model.remoteAccess = remoteAccess
        devices.remoteAccess = remoteAccess
        Task { await remoteAccess.applyCurrent() }
        _devices = State(initialValue: devices)
        _rules = State(initialValue: rules)
        QuitHandler.shared.action = { await systemProxy.prepareForQuit() }
        Task { await systemProxy.onLaunch() }
        _model = State(initialValue: model)
    }

    static func terminalExports() -> String? {
        guard let authority = try? CertificateAuthority.loadOrCreate(), let bundle = try? TrustBundle.write(authority: authority) else { return nil }
        let ca = CertificateAuthority.defaultDirectory.appending(path: "ca.pem")
        return TerminalEnvironment.exports(host: "127.0.0.1", port: listenPort(), caPath: ca.path, bundlePath: bundle.path)
    }

    static func listenPort(arguments: [String] = CommandLine.arguments, environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
        if let index = arguments.firstIndex(of: "--port"), arguments.indices.contains(index + 1), let port = Int(arguments[index + 1]), (1...65_535).contains(port) {
            return port
        }
        if let value = environment["MERCURY_PORT"], let port = Int(value), (1...65_535).contains(port) {
            return port
        }
        return 9091
    }

    static let archiver = SessionArchiver(
        encode: { items in
            try HARCodec.encode(items.map { item in
                HARItem(flow: item.flow, responseContent: item.decodedResponse, pinned: item.annotation.pinned, color: item.annotation.mark?.rawValue, comment: item.annotation.comment)
            })
        },
        decode: { data in
            try HARCodec.decode(data).map { item in
                SessionItem(flow: item.flow, annotation: FlowAnnotation(pinned: item.pinned, mark: item.color.flatMap(FlowMark.init(rawValue:)), comment: item.comment))
            }
        }
    )

    static func androidList() -> (@Sendable () async throws -> [AndroidDeviceInfo])? {
        guard let path = AndroidTool.locate() else { return nil }
        let tool = AndroidTool(adbPath: path)
        return {
            try await tool.devices().map { AndroidDeviceInfo(serial: $0.serial, state: $0.state, isEmulator: $0.isEmulator) }
        }
    }

    static func androidSetProxy() -> (@Sendable (String, Int?) async throws -> Void)? {
        guard let path = AndroidTool.locate() else { return nil }
        let tool = AndroidTool(adbPath: path)
        return { serial, port in
            try await tool.setProxy(serial: serial, port: port)
        }
    }

    static func bypassList() -> [String] {
        guard let text = UserDefaults.standard.string(forKey: SystemProxyModel.bypassDefaultsKey) else {
            return SystemProxyModel.defaultBypass
        }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func trustActions(authority: CertificateAuthority?, caFile: URL?) -> CATrustActions? {
        guard let authority, let caFile else { return nil }
        let tool = CertificateTrustTool()
        let probeHost = "trust-check.proxy-woman.invalid"
        return CATrustActions(
            isTrusted: {
                guard let leaf = try? authority.leafCertificate(for: probeHost) else { return false }
                return CertificateTrustTool.isTrusted(leaf: leaf, host: probeHost)
            },
            trust: { try await tool.trust(caFile: caFile) },
            untrust: { try await tool.untrust(caFile: caFile) }
        )
    }

    var body: some Scene {
        WindowGroup(id: MenuBarContent.mainWindowID) {
            MainWindow(model: model)
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified)
        .commands { WorkspaceCommands(compose: compose, network: network, devices: devices, terminalExports: Self.terminalExports) }

        Window("Breakpoint", id: BreakpointWindow.windowID) {
            BreakpointWindow(model: model)
                .tint(PWColor.accent)
                .controlSize(.large)
        }
        .defaultSize(width: 720, height: 640)

        Window("Rules", id: RulesWindow.windowID) {
            RulesWindow(rules: rules)
                .tint(PWColor.accent)
                .controlSize(.large)
        }
        .defaultSize(width: 760, height: 620)

        Window("Compose", id: ComposeWindow.windowID) {
            ComposeWindow(compose: compose)
                .tint(PWColor.accent)
                .controlSize(.large)
        }
        .defaultSize(width: 980, height: 640)

        Window("Thiết bị", id: DevicesWindow.windowID) {
            DevicesWindow(devices: devices, systemProxy: model.systemProxy)
                .tint(PWColor.accent)
                .controlSize(.large)
        }
        .defaultSize(width: 760, height: 560)

        Window("Mạng", id: NetworkWindow.windowID) {
            NetworkWindow(network: network)
                .tint(PWColor.accent)
                .controlSize(.large)
        }
        .defaultSize(width: 820, height: 560)

        Window("So sánh", id: CompareWindow.windowID) {
            CompareWindow(compare: compare)
                .tint(PWColor.accent)
                .controlSize(.large)
        }
        .defaultSize(width: 1200, height: 760)

        WindowGroup("Phiên", id: "session", for: URL.self) { $url in
            if let url {
                SessionWindow(url: url, archiver: Self.archiver, compose: compose, compare: compare)
            }
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified)

        Settings {
            CertificateSettingsView(model: model)
                .tint(PWColor.accent)
                .controlSize(.large)
        }

        MenuBarExtra {
            MenuBarContent(model: model, terminalExports: Self.terminalExports)
        } label: {
            Image(nsImage: MenuBarIcon.image)
        }
    }
}

@MainActor
final class ConfigWatchers {
    static let shared = ConfigWatchers()
    private var watchers: [FileChangeWatcher] = []

    func watch(_ url: URL, onChange: @escaping @MainActor () -> Void) {
        let watcher = FileChangeWatcher(url: url) {
            Task { @MainActor in onChange() }
        }
        watcher.start()
        watchers.append(watcher)
    }
}

@MainActor
final class LiveServer {
    weak var server: NIOProxyServer?
}

@MainActor
final class QuitHandler {
    static let shared = QuitHandler()
    var action: (@MainActor () async -> Void)?
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let action = QuitHandler.shared.action else { return .terminateNow }
        QuitHandler.shared.action = nil
        Task { @MainActor in
            await action()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
