import AppKit
import SwiftUI

struct ProxyStatusCapsule: View {
    @Bindable var model: WorkspaceModel
    @State private var showDetails = false
    @State private var hovering = false

    var body: some View {
        Button {
            showDetails.toggle()
        } label: {
            HStack(spacing: PWSpace.s2) {
                icon
                Text(label).font(PWFont.capsuleLabel).foregroundStyle(PWColor.textPrimary)
                if let address {
                    Rectangle().fill(PWColor.borderSubtle).frame(width: 1, height: 12)
                    Text(verbatim: address).font(PWFont.capsuleAddress).foregroundStyle(PWColor.textTertiary)
                }
                if let systemProxy = model.systemProxy {
                    SystemProxySegment(systemProxy: systemProxy)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: hovering ? .heavy : .semibold))
                    .foregroundStyle(PWColor.textSecondary)
            }
            .padding(.horizontal, PWSpace.s3)
            .frame(height: 26)
            .frame(minWidth: 220)
            .background(Capsule().fill(background))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .popover(isPresented: $showDetails, arrowEdge: .bottom) { details }
        .contextMenu {
            if let systemProxy = model.systemProxy {
                SystemProxyMenuItems(systemProxy: systemProxy)
            }
        }
        .help("Trạng thái proxy")
    }

    private var isFailed: Bool {
        if case .failed = model.proxyState { return true }
        return false
    }

    private var background: Color {
        if isFailed { return PWColor.errorTint }
        return PWColor.textPrimary.opacity(showDetails ? 0.14 : (hovering ? 0.10 : 0.06))
    }

    @ViewBuilder
    private var icon: some View {
        switch model.proxyState {
        case .starting:
            ProgressView().controlSize(.mini)
        case .running:
            if model.isRecording {
                Circle().fill(PWColor.success).frame(width: 6, height: 6)
            } else {
                Image(systemName: "pause.fill").font(.system(size: 9)).foregroundStyle(PWColor.textSecondary)
            }
        case .failed:
            Image(systemName: "exclamationmark.octagon.fill").font(.system(size: 11)).foregroundStyle(PWColor.error)
        case .stopped:
            Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(PWColor.textSecondary)
        }
    }

    private var label: String {
        if let name = model.documentName { return "Chỉ đọc · " + name }
        return switch model.proxyState {
        case .starting: "Đang khởi động…"
        case .running: model.isRecording ? "Đang ghi" : "Tạm dừng ghi"
        case .failed(let message): message
        case .stopped: "Proxy tắt"
        }
    }

    private var address: String? {
        if case .running(let host, let port) = model.proxyState { return "\(host):\(port)" }
        return nil
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: PWSpace.s3) {
            Text("Proxy").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: PWSpace.s4, verticalSpacing: PWSpace.s2) {
                GridRow {
                    Text("Trạng thái").foregroundStyle(PWColor.textSecondary)
                    Text(label)
                }
                GridRow {
                    Text("Địa chỉ").foregroundStyle(PWColor.textSecondary)
                    HStack {
                        Text(address ?? "-").font(PWFont.capsuleAddress)
                        if let address {
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(address, forType: .string)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                GridRow {
                    Text("Flow").foregroundStyle(PWColor.textSecondary)
                    Text(verbatim: "\(CountFormat.string(model.totalCount)) / \(CountFormat.string(model.store.maxFlows))").monospacedDigit()
                }
            }
            .font(.system(size: 13))
            if let systemProxy = model.systemProxy {
                Divider()
                Text("System proxy").font(.headline)
                Text(verbatim: SystemProxyText.status(systemProxy.status))
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.textSecondary)
                HStack {
                    SystemProxyMenuItems(systemProxy: systemProxy)
                }
                .controlSize(.small)
                Divider()
                Text("Chứng chỉ").font(.headline)
                Text(verbatim: CATrustText.status(systemProxy.trustStatus))
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.textSecondary)
                HStack {
                    CATrustMenuItems(systemProxy: systemProxy)
                }
                .controlSize(.small)
            }
            if let network = model.network, !model.isReadOnly {
                Divider()
                NetworkCapsuleSection(network: network, address: address)
            }
            Divider()
            HStack {
                Button(model.isRecording ? "Tạm dừng ghi ⌘⇧R" : "Tiếp tục ghi ⌘⇧R") { model.toggleRecording() }
                if let devices = model.devices, !model.isReadOnly {
                    Button("Thiết bị…") { devices.open(devices.tab) }
                }
            }
        }
        .padding(PWSpace.s4)
        .frame(width: 320)
    }
}

struct NetworkCapsuleSection: View {
    let network: NetworkModel
    let address: String?

    private var socksAddress: String? {
        guard let address, let colon = address.lastIndex(of: ":"), let port = Int(address[address.index(after: colon)...]) else { return nil }
        return network.socksAddress(proxyHost: String(address[..<colon]), proxyPort: port)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s2) {
            Toggle(isOn: Binding { network.settings.socks.isEnabled } set: { network.setSOCKSEnabled($0) }) {
                VStack(alignment: .leading, spacing: PWSpace.half) {
                    Text("SOCKS5 proxy").font(.headline)
                    Text(verbatim: network.settings.socks.isEnabled ? "Đang nghe " + (socksAddress ?? "-") : "Tắt")
                        .font(PWFont.capsuleAddress)
                        .foregroundStyle(PWColor.textSecondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            ForEach(network.badges) { badge in
                Label(badge.detail, systemImage: badge.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Mạng…") { network.open(network.tab) }
                .controlSize(.small)
        }
    }
}

enum SystemProxyText {
    static func status(_ status: SystemProxyStatus) -> String {
        switch status {
        case .unknown: "Đang kiểm tra…"
        case .off: "Tắt. Các app khác không đi qua Mercury."
        case .working: "Đang đổi, chờ xác nhận mật khẩu…"
        case .on: "Bật. HTTP và HTTPS của mọi network service trỏ về Mercury."
        case .overridden(let other): "Bị ghi đè: system proxy đang trỏ về " + other + "."
        }
    }

    static func short(_ status: SystemProxyStatus) -> String {
        switch status {
        case .unknown, .working: "…"
        case .off: "tắt"
        case .on: "bật"
        case .overridden: "bị ghi đè"
        }
    }
}

enum CATrustText {
    static func status(_ status: CATrustStatus) -> String {
        switch status {
        case .unknown: "Đang kiểm tra…"
        case .trusted: "Đã tin Root CA. HTTPS trong SSL list được giải mã."
        case .notTrusted: "Chưa tin Root CA. HTTPS sẽ đi tunnel, không xem được nội dung."
        case .unavailable: "Không tìm thấy Root CA."
        }
    }
}

struct CATrustMenuItems: View {
    let systemProxy: SystemProxyModel

    var body: some View {
        switch systemProxy.trustStatus {
        case .notTrusted:
            Button("Tin CA") { Task { await systemProxy.trustCA() } }
                .buttonStyle(.borderedProminent)
        case .trusted:
            Button("Gỡ tin CA") { Task { await systemProxy.untrustCA() } }
        case .unknown, .unavailable:
            EmptyView()
        }
    }
}

struct SystemProxySegment: View {
    let systemProxy: SystemProxyModel

    var body: some View {
        switch systemProxy.status {
        case .on:
            Rectangle().fill(PWColor.borderSubtle).frame(width: 1, height: 12)
            HStack(spacing: PWSpace.s1) {
                Image(systemName: "network").font(.system(size: 10))
                Text("System").font(.system(size: 11))
            }
            .foregroundStyle(PWColor.textSecondary)
            .help("System proxy đang trỏ về Mercury")
        case .overridden:
            Rectangle().fill(PWColor.borderSubtle).frame(width: 1, height: 12)
            Label("Bị ghi đè", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PWColor.warning)
                .help(SystemProxyText.status(systemProxy.status))
        default:
            EmptyView()
        }
    }
}

struct SystemProxyMenuItems: View {
    let systemProxy: SystemProxyModel

    var body: some View {
        switch systemProxy.status {
        case .on:
            Button("Tắt system proxy") { Task { await systemProxy.disable() } }
        case .overridden:
            Button("Lấy lại system proxy") { Task { await systemProxy.reclaim() } }
            Button("Tắt system proxy") { Task { await systemProxy.disable() } }
        case .working, .unknown:
            Button("Đang đổi…") {}.disabled(true)
        case .off:
            Button("Bật system proxy (" + systemProxy.address + ")") { Task { await systemProxy.enable() } }
        }
    }
}

struct StatusBar: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
        let store = model.store
        let ratio = Double(store.totalBytes) / Double(store.maxBytes)
        HStack(spacing: PWSpace.s3) {
            Text(verbatim: summary)
            if model.filter.isActive {
                Button("Xoá lọc") { model.filter.clear() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(PWColor.accentText)
            }
            if store.evictedCount > 0 {
                Text(verbatim: "đã dọn " + CountFormat.string(store.evictedCount))
            }
            if !model.isRecording {
                Text(verbatim: "Tạm dừng · bỏ qua " + String(model.skippedWhilePaused))
            }
            if let systemProxy = model.systemProxy, systemProxy.status == .off || systemProxy.isOverridden {
                Text(verbatim: "System proxy: " + SystemProxyText.short(systemProxy.status))
                    .foregroundStyle(PWColor.warning)
            }
            Spacer(minLength: PWSpace.s2)
            HStack(spacing: PWSpace.s1) {
                if ratio >= 0.8 {
                    Image(systemName: "memorychip")
                }
                Text(verbatim: "Bộ nhớ " + ByteFormat.string(store.totalBytes) + " / " + ByteFormat.string(store.maxBytes))
            }
            .foregroundStyle(ratio >= 0.8 ? PWColor.warning : PWColor.textTertiary)
            .help(String("Giới hạn: \(CountFormat.string(store.maxFlows)) flow, \(ByteFormat.string(store.maxBytes)) bộ nhớ cho flow (body, header, chuỗi tìm kiếm)"))
        }
        .font(.system(size: 11))
        .foregroundStyle(PWColor.textTertiary)
        .padding(.horizontal, PWSpace.s3)
        .frame(height: PWMetrics.statusBarHeight)
        .background(PWColor.bgWindow)
        .overlay(alignment: .top) { Divider() }
    }

    private var summary: String {
        let visible = model.visible.count
        let total = model.store.count
        var text = model.filter.isActive ? CountFormat.string(visible) + " / " + CountFormat.string(total) + " flow" : CountFormat.string(total) + " flow"
        if model.selectedIDs.count > 1 {
            text += " · đã chọn " + String(model.selectedIDs.count)
        } else if let selected = model.selectedRecord {
            text += " · đã chọn #" + String(selected.number)
        }
        return text
    }
}
