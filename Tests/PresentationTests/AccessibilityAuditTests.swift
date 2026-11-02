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

enum SourceAudit {
    static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static func files(_ relative: String) -> [(String, [String])] {
        let base = root.appending(path: relative)
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }.compactMap { url in
            (try? String(contentsOf: url, encoding: .utf8)).map { (url.lastPathComponent, $0.components(separatedBy: "\n")) }
        }
    }

    static func iconOnlyButtonsWithoutLabel() -> [String] {
        var missing: [String] = []
        for (name, lines) in files("Sources/Presentation") {
            for (index, line) in lines.enumerated() {
                let text = line.trimmingCharacters(in: .whitespaces)
                let opensLabel = text.hasSuffix("} label: {") || (text.hasPrefix("Button(action:") && text.hasSuffix("{"))
                guard opensLabel else { continue }
                var body: [String] = []
                var depth = 1
                var end = index + 1
                while end < lines.count && depth > 0 {
                    let inner = lines[end].trimmingCharacters(in: .whitespaces)
                    depth += inner.filter { $0 == "{" }.count - inner.filter { $0 == "}" }.count
                    if depth > 0 { body.append(inner) }
                    end += 1
                }
                guard let first = body.first, first.hasPrefix("Image(systemName"), body.allSatisfy({ $0.hasPrefix("Image(systemName") || $0.hasPrefix(".") }) else { continue }
                let modifiers = lines[end..<min(lines.count, end + 10)].joined(separator: "\n")
                if !modifiers.contains(".accessibilityLabel(") { missing.append(name + ":" + String(index + 1)) }
            }
        }
        return missing
    }

    struct Shortcut: Hashable {
        var key: String
        var modifiers: String
    }

    static func menuShortcuts() -> [Shortcut: [String]] {
        var result: [Shortcut: [String]] = [:]
        let scoped = ["WorkspaceCommands.swift", "MainWindow.swift", "FlowDetailArea.swift", "FlowTable.swift", "FlowListArea.swift"]
        let pattern = try! NSRegularExpression(pattern: #"\.keyboardShortcut\(("([^"]+)"|\.(\w+))(, modifiers: (\[[^\]]*\]|\.\w+))?\)"#)
        for (name, lines) in files("Sources/Presentation") where scoped.contains(name) {
            for (index, line) in lines.enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                for match in pattern.matches(in: line, range: range) {
                    func group(_ i: Int) -> String? { Range(match.range(at: i), in: line).map { String(line[$0]) } }
                    let key = group(2) ?? "." + (group(3) ?? "")
                    if key == ".defaultAction" || key == ".cancelAction" { continue }
                    let rawModifiers = group(5) ?? "[.command]"
                    let modifiers = rawModifiers.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.sorted().joined(separator: "+")
                    result[Shortcut(key: key, modifiers: modifiers), default: []].append(name + ":" + String(index + 1))
                }
            }
        }
        return result
    }
}

@MainActor
struct AccessibilityAuditTests {
    @Test func iconOnlyButtonsHaveVietnameseLabels() {
        #expect(SourceAudit.iconOnlyButtonsWithoutLabel() == [])
    }

    @Test func menuShortcutsAreUnique() {
        let shortcuts = SourceAudit.menuShortcuts()
        #expect(shortcuts.count >= 15)
        let duplicates = shortcuts.filter { $0.value.count > 1 }
        #expect(duplicates.isEmpty, "\(duplicates)")
        for (shortcut, places) in shortcuts.sorted(by: { $0.key.key < $1.key.key }) {
            print("SHORTCUT", shortcut.modifiers, shortcut.key, places.joined(separator: " "))
        }
    }

    @Test func mainWindowExposesNoUnlabeledContentButtons() {
        let model = WorkspaceModel(batchInterval: .milliseconds(10))
        model.proxyState = .running(host: "127.0.0.1", port: 9091)
        model.ingest(SampleFlows.events())
        model.selection = SampleFlows.selectedDecryptedID
        let all = AccessibilityAudit.all(MainWindow(model: model, inspectorPresented: true), size: NSSize(width: 1440, height: 900))
        let unlabeled = all.filter { [.button, .menuButton, .popUpButton, .checkBox].contains($0.role) && $0.label.isEmpty && !$0.path.contains("WidgetCell") && !$0.path.contains("ScrollerPart") }
        #expect(unlabeled.isEmpty, "\(unlabeled.map(\.path))")
        #expect(all.contains { $0.role == .table && $0.label == "Danh sách flow" })
    }
}
