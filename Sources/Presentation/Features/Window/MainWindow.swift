import AppKit
import SwiftUI

public struct MainWindow: View {
    @Bindable var model: WorkspaceModel
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var inspectorPresented: Bool
    @State private var inspectorDecided: Bool
    @State private var windowWidth: CGFloat = 1440
    @State private var confirmClear = false
    @State private var clearCount = 0

    public init(model: WorkspaceModel, inspectorPresented: Bool? = nil) {
        self.model = model
        _inspectorPresented = State(initialValue: inspectorPresented ?? false)
        _inspectorDecided = State(initialValue: inspectorPresented != nil)
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SourceSidebar(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
        } detail: {
            VerticalSplit(topMin: 160, bottomMin: 200, topFraction: 0.55) {
                FlowListArea(model: model)
            } bottom: {
                SelectedFlowDetail(
                    model: model,
                    splitPanes: windowWidth >= PWMetrics.splitPaneMinWindowWidth,
                    showPipeline: { inspectorPresented = true }
                )
            }
            .background(PWColor.bgSurface)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                StatusBar(model: model)
            }
            .frame(minWidth: 640)
            .inspector(isPresented: $inspectorPresented) {
                SelectedPipelineInspector(model: model)
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            inspectorToggle
                        }
                    }
            }
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        model.toggleRecording()
                    } label: {
                        Label(model.isRecording ? "Tạm dừng ghi" : "Tiếp tục ghi", systemImage: model.isRecording ? "pause.fill" : "record.circle")
                    }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .help(model.isRecording ? "Tạm dừng ghi (⌘⇧R)" : "Tiếp tục ghi (⌘⇧R)")
                    Button {
                        clearCount = model.totalCount
                        if clearCount > 100 { confirmClear = true } else { model.clearSession() }
                    } label: {
                        Label("Xoá phiên", systemImage: "trash")
                    }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .help("Xoá phiên (⌘⇧⌫)")
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: PWSpace.s2) {
                        ProxyStatusCapsule(model: model)
                        if let systemProxy = model.systemProxy, case .overridden = systemProxy.status {
                            Button("Lấy lại") { Task { await systemProxy.reclaim() } }
                                .help(SystemProxyText.status(systemProxy.status))
                        }
                    }
                }
                if !inspectorPresented {
                    ToolbarItem(placement: .primaryAction) {
                        inspectorToggle
                    }
                }
            }
        }
        .searchable(text: $model.filter.searchText, placement: .toolbar, prompt: "Lọc: host: method: status:")
        .navigationTitle("proxy_woman")
        .background(WindowTitleHider())
        .confirmationDialog(Text(verbatim: "Xoá \(CountFormat.string(clearCount)) flow trong phiên?"), isPresented: $confirmClear) {
            Button("Xoá phiên", role: .destructive) { model.clearSession() }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            windowWidth = width
            if !inspectorDecided && width > 0 {
                inspectorDecided = true
                inspectorPresented = width >= PWMetrics.inspectorAutoOpenWidth
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .tint(PWColor.iris)
    }

    private var inspectorToggle: some View {
        Button {
            inspectorPresented.toggle()
        } label: {
            Label("Pipeline", systemImage: "sidebar.right")
        }
        .keyboardShortcut("i", modifiers: [.command, .option])
        .help("Ẩn/hiện Pipeline Inspector (⌥⌘I)")
    }
}

struct SelectedFlowDetail: View {
    let model: WorkspaceModel
    let splitPanes: Bool
    let showPipeline: () -> Void

    var body: some View {
        FlowDetailArea(
            record: model.selectedRecord,
            splitPanes: splitPanes,
            showPipeline: showPipeline,
            enableDecryption: { host in Task { await model.enableDecryption(for: host) } },
            enableDecryptionForApp: { key in Task { await model.enableDecryption(forApp: key) } }
        )
    }
}

struct SelectedPipelineInspector: View {
    let model: WorkspaceModel

    var body: some View {
        let record = model.selectedRecord
        PipelineInspector(record: record, connection: record.map(model.connectionSummary(for:)))
    }
}

struct WindowTitleHider: NSViewRepresentable {
    func makeNSView(context: Context) -> TitleHidingView { TitleHidingView() }
    func updateNSView(_ view: TitleHidingView, context: Context) {
        view.hideTitle()
    }

    final class TitleHidingView: NSView {
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.titleVisibility, options: [.new]) { window, _ in
                MainActor.assumeIsolated {
                    if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
                }
            }
            hideTitle()
        }

        func hideTitle() {
            guard let window, window.titleVisibility != .hidden else { return }
            window.titleVisibility = .hidden
        }
    }
}
