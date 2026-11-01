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
