import SwiftUI

struct QuickFilterBar: View {
    @Bindable var model: WorkspaceModel
    @State private var width: CGFloat = 900

    private func chip(_ token: FilterToken) -> some View {
        Toggle(token.label, isOn: Binding {
            model.filter.contains(token)
        } set: { _ in
            model.filter.toggle(token)
        })
        .toggleStyle(ChipToggleStyle())
    }

    private func schemeChip(_ title: String, _ scheme: FlowScheme?) -> some View {
        Toggle(title, isOn: Binding {
            model.filter.scheme == scheme
        } set: { _ in
            model.filter.scheme = scheme
        })
        .toggleStyle(ChipToggleStyle())
    }

    private var contentTokens: [FilterToken] { ContentKind.allCases.map { .content($0) } }
    private var statusTokens: [FilterToken] { StatusFilter.allCases.map { .status($0) } }
    private var pipelineTokens: [FilterToken] { PipelineFilter.allCases.map { .pipeline($0) } }
    private var protocolTokens: [FilterToken] { HTTPProtocol.allCases.map { .httpProtocol($0) } }

    private var schemeGroup: some View {
        HStack(spacing: PWSpace.half) {
            schemeChip("Tất cả", nil)
            schemeChip("HTTP", .http)
            schemeChip("HTTPS", .https)
            schemeChip("WS", .websocket)
        }
    }

    private func group(_ tokens: [FilterToken]) -> some View {
        HStack(spacing: PWSpace.half) {
            ForEach(tokens) { chip($0) }
        }
    }

    private func moreMenu(_ tokens: [FilterToken]) -> some View {
        Menu("Thêm bộ lọc") {
            ForEach(tokens) { token in
                Toggle(token.label, isOn: Binding {
                    model.filter.contains(token)
                } set: { _ in
                    model.filter.toggle(token)
                })
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    var body: some View {
        HStack(spacing: PWSpace.s3) {
            schemeGroup
            if width >= 940 {
                divider
                group(protocolTokens)
                divider
                group(contentTokens)
                divider
                group(statusTokens)
                divider
                group(pipelineTokens)
            } else if width >= 740 {
                divider
                group(protocolTokens)
                divider
                group(statusTokens)
                divider
                moreMenu(contentTokens + pipelineTokens)
            } else if width >= 520 {
                divider
                group(statusTokens)
                divider
                moreMenu(protocolTokens + contentTokens + pipelineTokens)
            } else {
                moreMenu(protocolTokens + statusTokens + contentTokens + pipelineTokens)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            width = newWidth
        }
        .padding(.horizontal, PWSpace.s3)
        .frame(height: PWMetrics.chipBarHeight)
        .background(PWColor.bgWindow)
    }

    private var divider: some View {
        Rectangle().fill(PWColor.borderSubtle).frame(width: 1, height: 14)
    }
}

struct FlowListArea: View {
    @Bindable var model: WorkspaceModel
    @AppStorage(OnboardingProgress.hiddenKey) private var onboardingHidden = false

    private var showsOnboarding: Bool {
        guard !model.isReadOnly, let systemProxy = model.systemProxy else { return false }
        let progress = OnboardingProgress(trust: systemProxy.trustStatus, systemProxy: systemProxy.status, flowCount: model.store.count)
        return OnboardingProgress.shouldShow(progress: progress, hidden: onboardingHidden, flowCount: model.store.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            QuickFilterBar(model: model)
            Divider()
            if !model.isRecording {
                InlineBanner(
                    symbol: "pause.circle.fill",
                    text: Text(verbatim: "Tạm dừng ghi. Traffic vẫn đi qua proxy nhưng không được lưu. Đã bỏ qua \(model.skippedWhilePaused) flow."),
                    foreground: PWColor.info,
                    background: PWColor.infoTint
                ) {
                    Button("Tiếp tục ghi ⌘⇧R") { model.toggleRecording() }
                }
                Divider()
            }
            if let systemProxy = model.systemProxy {
                SystemProxyBanners(systemProxy: systemProxy)
            }
            if let notice = model.notice {
                InlineBanner(
                    symbol: "checkmark.circle.fill",
                    text: Text(verbatim: notice),
                    foreground: PWColor.success,
                    background: PWColor.successTint
                ) {
                    Button("Đóng") { model.dismissNotice() }
                }
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(5))
                    if model.notice == notice { model.dismissNotice() }
                }
                Divider()
            }
            if let remote = model.remoteAccess, !model.isReadOnly {
                RemoteRequestBanner(remote: remote)
            }
            SearchIssuesBanner(model: model)
            if model.store.evictedCount > 0 {
                InlineBanner(
                    symbol: "memorychip",
                    text: Text(verbatim: "Đã xoá \(CountFormat.string(model.store.evictedCount)) flow cũ để giữ giới hạn \(CountFormat.string(model.store.maxFlows)) flow và \(ByteFormat.string(model.store.maxBytes)) bộ nhớ."),
                    foreground: PWColor.warning,
                    background: PWColor.warningTint
                ) {
                    EmptyView()
                }
                Divider()
            }
            content
        }
        .background(PWColor.bgSurface)
    }

    @ViewBuilder
    private var content: some View {
        if model.store.count == 0 && showsOnboarding {
            ScrollView {
                OnboardingCard(model: model)
                    .padding(PWSpace.s6)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.store.count == 0 {
            ContentUnavailableView {
                Label("Chưa có flow", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text(verbatim: "\(listenDescription) Gửi request qua proxy để thấy nó ở đây.")
            } actions: {
                Button("Copy lệnh curl") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(curlCommand, forType: .string)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack {
                FlowTable(model: model)
                    .opacity(model.visible.isEmpty ? 0 : 1)
                    .accessibilityHidden(model.visible.isEmpty)
                if model.visible.isEmpty {
                    ContentUnavailableView {
                        Label("Không flow nào khớp", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text(verbatim: "\(CountFormat.string(model.store.count)) flow đang bị ẩn")
                    } actions: {
                        Button("Xoá lọc") { model.filter.clear() }.keyboardShortcut(.escape, modifiers: [])
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PWColor.bgSurface)
                }
            }
        }
    }

    private var address: String {
        if case .running(let host, let port) = model.proxyState { return "\(host):\(port)" }
        return "127.0.0.1:9091"
    }

    private var listenDescription: String {
        if case .running = model.proxyState { return "Proxy đang nghe \(address)." }
        return "Proxy chưa chạy."
    }

    private var curlCommand: String { "curl -x http://\(address) http://example.com" }
}

struct SystemProxyBanners: View {
    let systemProxy: SystemProxyModel

    var body: some View {
        if systemProxy.leftover != nil {
            InlineBanner(
                symbol: "exclamationmark.triangle.fill",
                text: Text("Lần trước Mercury thoát khi đang giữ system proxy. Các app có thể đang trỏ vào proxy cũ."),
                foreground: PWColor.warning,
                background: PWColor.warningTint
            ) {
                Button("Khôi phục system proxy") { Task { await systemProxy.restoreLeftover() } }
            }
            Divider()
        }
        if systemProxy.trustStatus == .notTrusted {
            InlineBanner(
                symbol: "lock.trianglebadge.exclamationmark",
                text: Text("Chưa tin Root CA. HTTPS sẽ đi tunnel, không xem được nội dung."),
                foreground: PWColor.info,
                background: PWColor.infoTint
            ) {
                Button("Tin CA") { Task { await systemProxy.trustCA() } }
                    .buttonStyle(.borderedProminent)
            }
            Divider()
        }
        if let message = systemProxy.message {
            InlineBanner(
                symbol: "info.circle.fill",
                text: Text(verbatim: message),
                foreground: PWColor.textSecondary,
                background: PWColor.bgWindow
            ) {
                Button("Đóng") { systemProxy.dismissMessage() }
            }
            Divider()
        }
    }
}

struct SearchIssuesBanner: View {
    let model: WorkspaceModel

    var body: some View {
        let issues = model.filter.searchIssues
        if !issues.isEmpty {
            InlineBanner(
                symbol: "exclamationmark.magnifyingglass",
                text: Text(verbatim: "Không hiểu điều kiện lọc: " + issues.joined(separator: ", ") + ". Ví dụ: size>10kb, duration>500ms, regex:^https://api, header:content-type=json"),
                foreground: PWColor.warning,
                background: PWColor.warningTint
            ) {
                EmptyView()
            }
            Divider()
        }
    }
}
