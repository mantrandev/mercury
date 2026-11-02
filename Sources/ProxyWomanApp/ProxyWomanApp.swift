import AppKit
import Certificates
import Domain
import Persistence
import Presentation
import ProxyEngine
import SwiftUI
import SystemProxy

@main
struct ProxyWomanApp: App {
    static let patternsKey = "pw.sslHostPatterns"
    static let savedFiltersKey = "pw.savedFilters"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: WorkspaceModel
    @State private var rules: RulesModel
    @State private var compose: ComposeModel
    @State private var compare: CompareModel

    init() {
        let model = WorkspaceModel()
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
        model.start(patterns: patterns, host: "127.0.0.1", port: port) { patterns in
            NIOProxyServer(sslProxying: authority.map { SSLProxyingConfiguration(hostPatterns: patterns, certificates: $0) })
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
        Task { await model.updateRules(initialRules) }
        _rules = State(initialValue: rules)
        QuitHandler.shared.action = { await systemProxy.prepareForQuit() }
        Task { await systemProxy.onLaunch() }
        _model = State(initialValue: model)
    }

    static func listenPort(arguments: [String] = CommandLine.arguments, environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
        if let index = arguments.firstIndex(of: "--port"), arguments.indices.contains(index + 1), let port = Int(arguments[index + 1]), (1...65_535).contains(port) {
            return port
        }
        if let value = environment["PW_PORT"], let port = Int(value), (1...65_535).contains(port) {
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
        WindowGroup {
            MainWindow(model: model)
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified)
        .commands { WorkspaceCommands(compose: compose) }

        Window("Breakpoint", id: BreakpointWindow.windowID) {
            BreakpointWindow(model: model)
        }
        .defaultSize(width: 720, height: 640)

        Window("Rules", id: RulesWindow.windowID) {
            RulesWindow(rules: rules)
        }
        .defaultSize(width: 760, height: 620)

        Window("Compose", id: ComposeWindow.windowID) {
            ComposeWindow(compose: compose)
        }
        .defaultSize(width: 980, height: 640)

        Window("So sánh", id: CompareWindow.windowID) {
            CompareWindow(compare: compare)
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
        }
    }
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
