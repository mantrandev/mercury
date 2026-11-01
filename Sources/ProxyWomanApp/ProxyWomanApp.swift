import AppKit
import Certificates
import Domain
import Presentation
import ProxyEngine
import SwiftUI
import SystemProxy

@main
struct ProxyWomanApp: App {
    static let patternsKey = "pw.sslHostPatterns"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: WorkspaceModel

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
