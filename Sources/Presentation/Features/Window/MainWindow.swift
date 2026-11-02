import AppKit
import SwiftUI

public struct MainWindow: View {
    @Bindable var model: WorkspaceModel
    @Environment(\.openWindow) private var openWindow
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var inspectorPresented: Bool
    @State private var inspectorDecided: Bool
    @State private var windowWidth: CGFloat = 1440
    @State private var confirmClear = false
    @State private var clearCount = 0
    @FocusState private var focus: FocusRegion?

    public init(model: WorkspaceModel, inspectorPresented: Bool? = nil) {
        self.model = model
        _inspectorPresented = State(initialValue: inspectorPresented ?? false)
        _inspectorDecided = State(initialValue: inspectorPresented != nil)
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SourceSidebar(model: model)
                .focusable(interactions: .activate)
                .focused($focus, equals: .sidebar)
                .modifier(RegionTabHandler(region: .sidebar, model: model, inspectorShown: inspectorPresented))
                .onMoveCommand { model.moveScope($0) }
                .accessibilityLabel(Text("Nguồn"))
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
                .focusable(interactions: .activate)
                .focused($focus, equals: .detail)
                .modifier(RegionTabHandler(region: .detail, model: model, inspectorShown: inspectorPresented))
            }
            .background(PWColor.bgSurface)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                StatusBar(model: model)
            }
            .frame(minWidth: 640)
            .inspector(isPresented: $inspectorPresented) {
                SelectedPipelineInspector(model: model)
                    .focusable(interactions: .activate)
                    .focused($focus, equals: .inspector)
                    .modifier(RegionTabHandler(region: .inspector, model: model, inspectorShown: inspectorPresented))
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            inspectorToggle
                        }
                    }
            }
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    if !model.isReadOnly {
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
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: PWSpace.s2) {
                        ProxyStatusCapsule(model: model)
                        if let network = model.network {
                            NetworkBadges(network: network)
                        }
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
        .modifier(FlowSearchField(model: model))
        .onChange(of: focus) { _, region in model.focusedRegion = region }
        .onChange(of: model.focusRequest) { _, request in
            guard let request else { return }
            if request.region == .table {
                focus = nil
                model.focusTable?()
                model.focusedRegion = .table
            } else if request.region == .inspector && !inspectorPresented {
                focus = .sidebar
            } else {
                focus = request.region
            }
        }
        .sheet(isPresented: $model.onboardingPresented) {
            OnboardingCard(model: model) { model.onboardingPresented = false }
                .padding(PWSpace.s4)
        }
        .sheet(item: $model.commentDraft) { draft in
            CommentEditor(draft: draft) { text in
                model.setComment(draft.id, text)
                model.commentDraft = nil
            } onCancel: {
                model.commentDraft = nil
            }
        }
        .focusedSceneValue(\.workspace, model)
        .onAppear {
            let open = openWindow
            model.openRules = { open(id: RulesWindow.windowID) }
            model.openBreakpoints = { open(id: BreakpointWindow.windowID) }
            model.compose?.openWindow = { open(id: ComposeWindow.windowID) }
            model.compare?.openWindow = { open(id: CompareWindow.windowID) }
            model.network?.openWindow = { open(id: NetworkWindow.windowID) }
            model.devices?.openWindow = { open(id: DevicesWindow.windowID) }
        }
        .navigationTitle(model.documentName ?? "proxy_woman")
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
            enableDecryptionForApp: { key in Task { await model.enableDecryption(forApp: key) } },
            onCopy: { kind in FlowClipboard.copy(kind, records: model.selectedRecord.map { [$0] } ?? [], model: model) },
            readOnly: model.isReadOnly,
            webSocketMessages: model.selectedRecord.map { $0.isWebSocket ? model.messages(for: $0.id) : [] } ?? []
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

struct CommentEditor: View {
    let draft: CommentDraft
    let onSave: (String) -> Void
    let onCancel: () -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s3) {
            Text("Ghi chú cho flow").font(.headline)
            TextEditor(text: $text)
                .font(.system(size: 13))
                .frame(width: 380, height: 120)
                .overlay(RoundedRectangle(cornerRadius: PWRadius.control).strokeBorder(PWColor.borderSubtle))
            HStack {
                Spacer()
                Button("Huỷ", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lưu") { onSave(text) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(PWSpace.s4)
        .onAppear { text = draft.text }
    }
}

public struct WorkspaceFocusKey: FocusedValueKey {
    public typealias Value = WorkspaceModel
}

extension FocusedValues {
    public var workspace: WorkspaceModel? {
        get { self[WorkspaceFocusKey.self] }
        set { self[WorkspaceFocusKey.self] = newValue }
    }
}

struct FlowSearchField: ViewModifier {
    @Bindable var model: WorkspaceModel

    func body(content: Content) -> some View {
        content.searchable(text: $model.searchFieldText, placement: .toolbar, prompt: "Lọc: host: header: body: regex: size> duration>")
    }
}

public enum FocusRegion: Hashable, Sendable {
    case sidebar
    case table
    case detail
    case inspector

    func next(forward: Bool, inspectorShown: Bool) -> FocusRegion {
        let order: [FocusRegion] = inspectorShown ? [.sidebar, .table, .detail, .inspector] : [.sidebar, .table, .detail]
        let index = order.firstIndex(of: self) ?? 0
        return order[(index + (forward ? 1 : order.count - 1)) % order.count]
    }
}

public struct FocusRequest: Equatable, Sendable {
    public var region: FocusRegion
    public var serial: Int
}

extension WorkspaceModel {
    public func requestFocus(_ region: FocusRegion) {
        focusRequest = FocusRequest(region: region, serial: (focusRequest?.serial ?? 0) + 1)
    }
}

struct RegionTabHandler: ViewModifier {
    let region: FocusRegion
    let model: WorkspaceModel
    let inspectorShown: Bool

    func body(content: Content) -> some View {
        content.onKeyPress(.tab, phases: .down) { press in
            model.requestFocus(region.next(forward: !press.modifiers.contains(.shift), inspectorShown: inspectorShown))
            return .handled
        }
    }
}
