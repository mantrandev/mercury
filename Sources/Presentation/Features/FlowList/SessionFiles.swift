import AppKit
import Foundation
import UniformTypeIdentifiers

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

@MainActor
public enum SessionFiles {
    static let harType = UTType(filenameExtension: "har") ?? .json

    public static func export(_ model: WorkspaceModel, scope: ExportScope, suggestedName: String) {
        let count = model.records(for: scope).count
        guard count > 0 else {
            model.flash("Không có flow nào để xuất.")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [harType]
        panel.nameFieldStringValue = suggestedName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportData(scope).write(to: url, options: .atomic)
            RecentSessions.add(url)
            model.flash("Đã lưu " + String(count) + " flow vào " + url.lastPathComponent + ".")
        } catch {
            model.flash("Không lưu được HAR: " + error.localizedDescription)
        }
    }

    public static func chooseSessionFile() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [harType, .json]
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func defaultName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return "proxy_woman-" + formatter.string(from: Date()) + ".har"
    }

    static func markColor(_ mark: FlowMark) -> NSColor {
        switch mark {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        }
    }
}
