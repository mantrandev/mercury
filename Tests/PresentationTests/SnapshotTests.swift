import AppKit
import Domain
import Foundation
import Presentation
import SwiftUI
import Testing

@MainActor
struct SnapshotTests {
    nonisolated private static let outputDirectory = ProcessInfo.processInfo.environment["PW_UI_SHOTS"]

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
        model.selection = selection
        let hosting = NSHostingView(rootView: MainWindow(model: model, inspectorPresented: true))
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

    private func renderView<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name) -> NSBitmapImageRep {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: view)
        let window = FocusedWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.title = "Rules"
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
                Rule(name: "profile mock", matcher: RuleMatcher(pattern: "https://api.acme.dev/v1/profile", methods: ["PUT"], includeSubpaths: false), action: .mapLocal(MapLocalResponse(statusCode: 200, filePath: "/Users/me/Library/Application Support/proxy_woman/map-local/profile.json"))),
                Rule(name: "orders rỗng", isEnabled: false, matcher: RuleMatcher(pattern: "https://api.acme.dev/v1/orders*", methods: ["GET"]), action: .mapLocal(MapLocalResponse(statusCode: 200, body: Data("{\"orders\":[]}".utf8)))),
                Rule(name: "API sang staging", matcher: RuleMatcher(mode: .regex, pattern: "^https://api\\.acme\\.dev/v2/.*"), action: .mapRemote(MapRemoteTarget(host: "staging.acme.dev", preserveHostHeader: true))),
                Rule(name: "Chặn quảng cáo", matcher: RuleMatcher(pattern: "*://ads.example.com/*"), action: .block(.default)),
                Rule(name: "Chặn telemetry", matcher: RuleMatcher(pattern: "*://telemetry.acme.dev/*"), action: .block(.dropConnection)),
            ],
            allowList: [RuleMatcher(pattern: "*://*.acme.dev/*")],
            allowListEnabled: false,
            breakpoints: [BreakpointRule(name: "Sửa đơn hàng", matcher: RuleMatcher(pattern: "https://api.acme.dev/v1/orders", methods: ["POST"]), onRequest: true, onResponse: true)]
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
