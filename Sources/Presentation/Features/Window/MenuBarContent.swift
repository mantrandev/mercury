import AppKit
import SwiftUI

public enum MenuBarIcon {
    @MainActor public static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            NSColor.black.setFill()
            NSColor.black.setStroke()
            NSBezierPath(ovalIn: NSRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9)).fill()
            let ring = NSBezierPath(ovalIn: NSRect(x: -8, y: -2.6, width: 16, height: 5.2))
            ring.lineWidth = 1.4
            var transform = AffineTransform(translationByX: center.x, byY: center.y)
            transform.rotate(byDegrees: 22)
            ring.transform(using: transform)
            ring.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Mercury"
        return image
    }()
}

public struct MenuBarContent: View {
    public static let mainWindowID = "main"
    let model: WorkspaceModel
    let terminalExports: (() -> String?)?
    @Environment(\.openWindow) private var openWindow

    public init(model: WorkspaceModel, terminalExports: (() -> String?)? = nil) {
        self.model = model
        self.terminalExports = terminalExports
    }

    public static func statusText(_ state: ProxyState, isRecording: Bool) -> String {
        switch state {
        case .starting: "Đang khởi động…"
        case .running(let host, let port): (isRecording ? "Đang ghi · " : "Tạm dừng ghi · ") + host + ":" + String(port)
        case .failed(let message): message
        case .stopped: "Proxy đã dừng"
        }
    }

    public var body: some View {
        Text(verbatim: Self.statusText(model.proxyState, isRecording: model.isRecording))
        Divider()
        Button(model.isRecording ? "Tạm dừng ghi" : "Tiếp tục ghi") { model.toggleRecording() }
        if let systemProxy = model.systemProxy {
            SystemProxyMenuItems(systemProxy: systemProxy)
        }
        Button("Copy lệnh proxy cho Terminal") {
            guard let text = terminalExports?() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        .disabled(terminalExports == nil)
        Divider()
        Button("Mở Mercury") {
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
                window.makeKeyAndOrderFront(nil)
            } else {
                openWindow(id: Self.mainWindowID)
            }
        }
        Button("Thoát Mercury") { NSApp.terminate(nil) }
    }
}
