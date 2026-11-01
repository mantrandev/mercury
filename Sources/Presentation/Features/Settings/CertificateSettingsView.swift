import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct CertificateSettingsView: View {
    let model: WorkspaceModel
    @State private var exportMessage: String?
    @AppStorage(SystemProxyModel.bypassDefaultsKey) private var bypassText = SystemProxyModel.defaultBypass.joined(separator: "\n")

    public init(model: WorkspaceModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section("Root CA") {
                if let url = model.certificate?.fileURL {
                    LabeledContent("File") {
                        Text(verbatim: url.path)
                            .font(PWFont.capsuleAddress)
                            .textSelection(.enabled)
                            .lineLimit(2)
                    }
                    HStack {
                        Button("Hiện trong Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        Button("Xuất CA…") { export(url) }
                    }
                    if let exportMessage {
                        Text(verbatim: exportMessage).font(.system(size: 11)).foregroundStyle(PWColor.textSecondary)
                    }
                } else {
                    Text(verbatim: model.certificate?.error.map { "Không tải được CA: " + $0 } ?? "Chưa có Root CA. HTTPS sẽ đi tunnel.")
                        .foregroundStyle(PWColor.error)
                }
            }
            if model.certificate?.fileURL != nil, let systemProxy = model.systemProxy {
                Section("Tin CA trên máy này") {
                    LabeledContent("Trạng thái") {
                        Text(verbatim: Self.trustText(systemProxy.trustStatus))
                            .foregroundStyle(systemProxy.trustStatus == .trusted ? PWColor.success : PWColor.warning)
                    }
                    Text(verbatim: "Tin CA trong login keychain của bạn. macOS sẽ hỏi xác nhận. Không cần sudo.")
                        .font(.system(size: 12))
                        .foregroundStyle(PWColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Tin CA") { Task { await systemProxy.trustCA() } }
                            .disabled(systemProxy.trustStatus == .trusted)
                        Button("Gỡ tin CA") { Task { await systemProxy.untrustCA() } }
                            .disabled(systemProxy.trustStatus != .trusted)
                        Button("Kiểm lại") { Task { await systemProxy.refreshTrust() } }
                    }
                }
            }
            if let systemProxy = model.systemProxy {
                Section("System proxy") {
                    LabeledContent("Trạng thái") {
                        Text(verbatim: SystemProxyText.status(systemProxy.status))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        SystemProxyMenuItems(systemProxy: systemProxy)
                    }
                    VStack(alignment: .leading, spacing: PWSpace.s1) {
                        Text(verbatim: "Bỏ qua proxy cho các domain dưới, mỗi dòng một mục. Áp dụng ở lần bật system proxy kế tiếp.")
                            .font(.system(size: 12))
                            .foregroundStyle(PWColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        TextEditor(text: $bypassText)
                            .font(PWFont.capsuleAddress)
                            .frame(minHeight: 90)
                        Button("Về mặc định") { bypassText = SystemProxyModel.defaultBypass.joined(separator: "\n") }
                            .controlSize(.small)
                    }
                }
            }
            Section("SSL list") {
                if model.sslPatterns.isEmpty {
                    Text(verbatim: "Chưa có domain nào. Bấm \"Bật giải mã\" trên một dòng tunnel để thêm.")
                        .foregroundStyle(PWColor.textSecondary)
                } else {
                    ForEach(model.sslPatterns, id: \.self) { pattern in
                        Text(verbatim: pattern).font(PWFont.capsuleAddress)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .frame(minHeight: 520)
    }

    static func trustText(_ status: CATrustStatus) -> String {
        switch status {
        case .trusted: "Đã tin. HTTPS trong SSL list sẽ được giải mã."
        case .notTrusted: "Chưa tin. Client sẽ từ chối leaf giả."
        case .unknown: "Đang kiểm tra…"
        case .unavailable: "Không kiểm được."
        }
    }

    private func export(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "proxy_woman-ca.pem"
        panel.allowedContentTypes = [UTType(filenameExtension: "pem") ?? .data]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)
            exportMessage = "Đã xuất tới " + destination.path
        } catch {
            exportMessage = "Không xuất được: " + error.localizedDescription
        }
    }
}
