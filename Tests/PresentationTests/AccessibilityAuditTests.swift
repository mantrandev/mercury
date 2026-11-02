import AppKit
import Domain
import Foundation
import SwiftUI
import Testing
@testable import Presentation

@MainActor
enum AccessibilityAudit {
    struct Element {
        var role: NSAccessibility.Role?
        var label: String
        var path: String
    }

    static func spin(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    static func elements(in root: Any, path: String = "", depth: Int = 0, into result: inout [Element]) {
        guard depth < 60 else { return }
        let object = root as AnyObject
        let role = (object as? NSAccessibilityProtocol)?.accessibilityRole()
        let label = [(object as? NSAccessibilityProtocol)?.accessibilityLabel(), (object as? NSAccessibilityProtocol)?.accessibilityTitle(), ((object as? NSAccessibilityProtocol)?.accessibilityValue() as? String)]
            .compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        result.append(Element(role: role, label: label, path: path + " <" + String(describing: type(of: object)) + ">" + (((object as? NSAccessibilityProtocol)?.accessibilityHelp()).map { " help=" + $0 } ?? "") + (((object as? NSAccessibilityProtocol)?.accessibilityIdentifier()).map { " id=" + $0 } ?? "")))
        var children = (object as? NSAccessibilityProtocol)?.accessibilityChildren() ?? []
        if let view = object as? NSView, children.isEmpty { children = view.subviews }
        if let window = object as? NSWindow, let content = window.contentView?.superview { children.append(content) }
        for (index, child) in children.enumerated() {
            elements(in: child, path: path + "/" + (role?.rawValue ?? "?") + "[\(index)]", depth: depth + 1, into: &result)
        }
    }

    static func unlabeledButtons<V: View>(_ view: V, size: NSSize, extraSetup: (NSWindow) -> Void = { _ in }) -> [Element] {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: view)
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = FocusedWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        extraSetup(window)
        spin(1.0)
        var all: [Element] = []
        elements(in: window, into: &all)
        window.orderOut(nil)
        window.close()
        return all.filter { ($0.role == .button || $0.role == .menuButton || $0.role == .popUpButton || $0.role == .checkBox) && $0.label.isEmpty }
    }

    static func all<V: View>(_ view: V, size: NSSize) -> [Element] {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: view)
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = FocusedWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        spin(1.0)
        var result: [Element] = []
        elements(in: window, into: &result)
        window.orderOut(nil)
        window.close()
        return result
    }
}

@MainActor
struct AccessibilityAuditTests {
    @Test func dump() {
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        model.proxyState = .running(host: "127.0.0.1", port: 9091)
        model.ingest(SampleFlows.events())
        model.selection = SampleFlows.selectedDecryptedID
        let all = AccessibilityAudit.all(MainWindow(model: model, inspectorPresented: true), size: NSSize(width: 1440, height: 900))
        print("AXCOUNT", all.count)
        for element in all where element.role == .row || element.role == .cell || element.role == .table { print("AXROW", element.role?.rawValue ?? "", "[" + element.label + "]", element.path.suffix(80)) }
        for element in all where element.role == .button || element.role == .menuButton || element.role == .popUpButton || element.role == .checkBox || element.role == .row {
            print("AX", element.role?.rawValue ?? "-", "[" + element.label + "]")
        }
    }
}
