import AppKit
import SwiftUI

struct OnboardingCard: View {
    let model: WorkspaceModel
    @AppStorage(OnboardingProgress.hiddenKey) private var hidden = false
    var onClose: (() -> Void)?

    private var progress: OnboardingProgress {
        OnboardingProgress(trust: model.systemProxy?.trustStatus ?? .unknown, systemProxy: model.systemProxy?.status ?? .unknown, flowCount: model.store.count)
    }

    private var address: String {
        if case .running(let host, let port) = model.proxyState { return host + ":" + String(port) }
        return "127.0.0.1:9091"
    }

    private var curl: String { "curl -x http://" + address + " http://example.com" }

    var body: some View {
        let progress = progress
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Bắt đầu với Mercury").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(verbatim: String(progress.doneCount) + "/3").font(.system(size: 12).monospacedDigit()).foregroundStyle(PWColor.textTertiary)
                if let onClose {
                    Button("Đóng", action: onClose).controlSize(.small)
                }
            }
            .padding(.bottom, PWSpace.s4)
            OnboardingStepRow(number: 1, title: "Tạo và tin Root CA để xem HTTPS", detail: "Cần mật khẩu admin. Bỏ qua thì HTTPS vẫn chạy nhưng đi tunnel.", state: progress.state(.trustCA), isLast: false) {
                if let systemProxy = model.systemProxy, progress.state(.trustCA) != .done {
                    Button("Tin Root CA…") { Task { await systemProxy.trustCA() } }
                        .disabled(systemProxy.trustStatus == .unavailable)
                }
            }
            OnboardingStepRow(number: 2, title: "Bật system proxy", detail: "Mọi app trên Mac, kể cả iOS Simulator, sẽ đi qua " + address + ".", state: progress.state(.systemProxy), isLast: false) {
                if let systemProxy = model.systemProxy, progress.state(.systemProxy) != .done {
                    if systemProxy.isOverridden {
                        Button("Lấy lại") { Task { await systemProxy.reclaim() } }
                    } else {
                        Button("Bật system proxy") { Task { await systemProxy.enable() } }
                            .disabled(systemProxy.status == .working)
                    }
                }
            }
            OnboardingStepRow(number: 3, title: "Gửi request đầu tiên", detail: "Mở trang tải CA qua proxy, hoặc chạy lệnh curl dưới đây.", state: progress.state(.firstRequest), isLast: true) {
                if progress.state(.firstRequest) != .done {
                    Button("Mở " + DevicesModel.certificateURL) {
                        if let url = URL(string: DevicesModel.certificateURL) { NSWorkspace.shared.open(url) }
                    }
                }
            }
            CommandLine(text: curl)
                .padding(.leading, 34)
                .padding(.top, PWSpace.s1)
            Divider().padding(.vertical, PWSpace.s3)
            Toggle("Không hiện lại", isOn: $hidden)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
        }
        .padding(PWSpace.s6)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: PWRadius.card).fill(PWColor.bgSurfaceAlt))
        .overlay(RoundedRectangle(cornerRadius: PWRadius.card).strokeBorder(PWColor.borderSubtle))
    }
}

struct OnboardingStepRow<Action: View>: View {
    let number: Int
    let title: String
    let detail: String
    let state: OnboardingStepState
    let isLast: Bool
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .top, spacing: PWSpace.s3) {
            VStack(spacing: 0) {
                marker
                    .frame(width: 22, height: 22)
                if !isLast {
                    Rectangle().fill(state == .done ? PWColor.success.opacity(0.6) : PWColor.borderStrong).frame(width: 2).frame(minHeight: 20, maxHeight: .infinity)
                }
            }
            VStack(alignment: .leading, spacing: PWSpace.s1) {
                HStack(spacing: PWSpace.s2) {
                    Text(verbatim: String(number) + ". " + title)
                        .font(.system(size: 13, weight: state == .current ? .semibold : .regular))
                        .foregroundStyle(state == .pending ? PWColor.textSecondary : PWColor.textPrimary)
                    if state == .done {
                        Text("Xong").font(.system(size: 11, weight: .medium)).foregroundStyle(PWColor.success)
                    }
                    Spacer()
                    action.controlSize(.small)
                }
                if case .blocked(let message) = state {
                    Text(verbatim: message).font(.system(size: 12)).foregroundStyle(PWColor.warning).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(PWColor.textTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, isLast ? 0 : PWSpace.s3)
        }
    }

    @ViewBuilder
    private var marker: some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(PWColor.success)
        case .current:
            Image(systemName: "circle.circle").font(.system(size: 18)).foregroundStyle(PWColor.accentText)
        case .pending:
            Image(systemName: "circle").font(.system(size: 18)).foregroundStyle(PWColor.textTertiary)
        case .blocked:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 18)).foregroundStyle(PWColor.warning)
        }
    }
}
