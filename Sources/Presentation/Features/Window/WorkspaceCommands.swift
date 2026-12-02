import AppKit
import SwiftUI

public struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspace) private var model
    @Environment(\.openWindow) private var openWindow
    @AppStorage(RecentSessions.key) private var recentText = ""
    private let compose: ComposeModel?
    private let network: NetworkModel?
    private let devices: DevicesModel?
    private let terminalExports: (() -> String?)?

    public init(compose: ComposeModel? = nil, network: NetworkModel? = nil, devices: DevicesModel? = nil, terminalExports: (() -> String?)? = nil) {
        self.compose = compose
        self.network = network
        self.devices = devices
        self.terminalExports = terminalExports
    }

    private func open(_ url: URL) {
        RecentSessions.add(url)
        openWindow(value: url)
    }

    private func copy(_ kind: CopyKind) {
        guard let model else { return }
        FlowClipboard.copy(kind, records: model.targetIDs(clicked: nil).compactMap { model.store.record(id: $0) }, model: model)
    }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Soạn request mới") {
                compose?.newDraft()
                openWindow(id: ComposeWindow.windowID)
            }
            .keyboardShortcut("n")
            .disabled(compose == nil)
        }
        CommandGroup(after: .newItem) {
            Button("Mở phiên…") {
                if let url = SessionFiles.chooseSessionFile() { open(url) }
            }
            .keyboardShortcut("o")
            Menu("Mở gần đây") {
                ForEach(RecentSessions.parse(recentText), id: \.self) { url in
                    Button(url.lastPathComponent) { open(url) }
                }
                Divider()
                Button("Xoá danh sách") { recentText = "" }
                    .disabled(recentText.isEmpty)
            }
            Divider()
            Button("Lưu phiên…") {
                if let model { SessionFiles.export(model, scope: .all, suggestedName: SessionFiles.defaultName()) }
            }
            .keyboardShortcut("s")
            .disabled(model == nil)
            Menu("Xuất HAR") {
                Button("Toàn phiên…") {
                    if let model { SessionFiles.export(model, scope: .all, suggestedName: SessionFiles.defaultName()) }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Các dòng đang chọn…") {
                    if let model { SessionFiles.export(model, scope: .selected, suggestedName: SessionFiles.defaultName()) }
                }
                .disabled(model?.selection == nil)
                Button("Kết quả lọc hiện tại…") {
                    if let model { SessionFiles.export(model, scope: .filtered, suggestedName: SessionFiles.defaultName()) }
                }
            }
            .disabled(model == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Tìm flow") { SearchFocus.focus(in: NSApp.keyWindow) }
                .keyboardShortcut("f")
                .disabled(model == nil)
        }
        CommandGroup(replacing: .help) {
            Button("Hướng dẫn bắt đầu") {
                UserDefaults.standard.set(false, forKey: OnboardingProgress.hiddenKey)
                model?.onboardingPresented = true
            }
            .disabled(model == nil)
        }
        CommandMenu("Công cụ") {
            Button("Rules…") { openWindow(id: RulesWindow.windowID) }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Breakpoint đang dừng…") { openWindow(id: BreakpointWindow.windowID) }
                .keyboardShortcut("b", modifiers: [.command, .option])
            Button("Compose…") { openWindow(id: ComposeWindow.windowID) }
                .disabled(compose == nil)
            Button("So sánh…") { openWindow(id: CompareWindow.windowID) }
            Divider()
            Button("Thiết bị…") { openWindow(id: DevicesWindow.windowID) }
                .disabled(devices == nil)
            Button("Copy lệnh proxy cho Terminal") {
                guard let text = terminalExports?() else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            .disabled(terminalExports == nil)
            Divider()
            ForEach(NetworkTab.allCases) { tab in
                Button(tab.title + "…") {
                    network?.tab = tab
                    openWindow(id: NetworkWindow.windowID)
                }
                .disabled(network == nil)
            }
        }
        CommandMenu("Flow") {
            Group {
            Button("Copy cURL") { copy(.curl) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Menu("Copy dưới dạng…") {
                ForEach(CodeLanguage.allCases) { language in
                    Button(language.title) { copy(.code(language)) }
                }
            }
            Button("Copy URL") { copy(.url) }
            Button("Copy request headers") { copy(.requestHeaders) }
            Button("Copy response body") { copy(.responseBody) }
            Divider()
            Button("Gửi lại") {
                if let model { model.repeatFlows(model.targetIDs(clicked: nil)) }
            }
            .keyboardShortcut("r")
            .disabled(model?.compose == nil)
            Button("Soạn từ flow này…") {
                if let model, let id = model.selection {
                    model.composeFrom(id)
                    openWindow(id: ComposeWindow.windowID)
                }
            }
            .disabled(model?.compose == nil)
            Button("So sánh 2 flow") {
                if let model {
                    model.compareFlows(model.targetIDs(clicked: nil))
                    openWindow(id: CompareWindow.windowID)
                }
            }
            .keyboardShortcut("d", modifiers: [.command, .option])
            .disabled(!(model.map { $0.canCompare(Array($0.selectedIDs)) } ?? false))
            Divider()
            Button("Ghim / Bỏ ghim") {
                if let model { model.togglePin(model.targetIDs(clicked: nil)) }
            }
            .keyboardShortcut("d")
            Menu("Tô màu") {
                ForEach(FlowMark.allCases) { mark in
                    Button(mark.title) {
                        if let model { model.setMark(model.targetIDs(clicked: nil), mark) }
                    }
                }
                Divider()
                Button("Bỏ màu") {
                    if let model { model.setMark(model.targetIDs(clicked: nil), nil) }
                }
            }
            Button("Ghi chú…") {
                if let model, let id = model.selection { model.beginComment(id) }
            }
            .keyboardShortcut("k", modifiers: [.command, .option])
            }
            .disabled(model?.selection == nil)
        }
    }
}

@MainActor
enum SearchFocus {
    @discardableResult
    static func focus(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        if let item = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first {
            item.beginSearchInteraction()
            return true
        }
        guard let field = searchField(in: window.contentView?.superview ?? window.contentView) else { return false }
        return window.makeFirstResponder(field)
    }

    static func searchField(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let field = view as? NSSearchField { return field }
        for subview in view.subviews {
            if let found = searchField(in: subview) { return found }
        }
        return nil
    }
}

public struct SessionWindow: View {
    let url: URL
    let archiver: SessionArchiver
    let compose: ComposeModel?
    let compare: CompareModel?
    @State private var model: WorkspaceModel?
    @State private var failure: String?

    public init(url: URL, archiver: SessionArchiver, compose: ComposeModel? = nil, compare: CompareModel? = nil) {
        self.url = url
        self.archiver = archiver
        self.compose = compose
        self.compare = compare
    }

    public var body: some View {
        Group {
            if let model {
                MainWindow(model: model)
            } else if let failure {
                ContentUnavailableView("Không mở được phiên", systemImage: "doc.badge.exclamationmark", description: Text(verbatim: failure))
                    .frame(minWidth: 480, minHeight: 320)
            } else {
                ProgressView().frame(minWidth: 480, minHeight: 320)
            }
        }
        .onDisappear { model?.spool?.removeAll() }
        .task(id: url) {
            let url = url
            let archiver = archiver
            do {
                let items = try await Task.detached { try archiver.decode(Data(contentsOf: url)) }.value
                let loaded = WorkspaceModel()
                loaded.spool = BodySpool.session()
                loaded.archiver = archiver
                loaded.compose = compose
                loaded.compare = compare
                loaded.loadSession(items, name: url.lastPathComponent)
                model = loaded
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
