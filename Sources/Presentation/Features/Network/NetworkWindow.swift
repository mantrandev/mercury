import AppKit
import Domain
import SwiftUI
import UniformTypeIdentifiers

public struct NetworkWindow: View {
    public static let windowID = "network"
    @Bindable var network: NetworkModel

    public init(network: NetworkModel) {
        self.network = network
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $network.tab) {
                    ForEach(NetworkTab.allCases) { tab in
                        Label(tab.title, systemImage: tab.symbol).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
            .padding(.horizontal, PWSpace.s4)
            .padding(.vertical, PWSpace.s3)
            Divider()
            if let error = network.lastError {
                InlineBanner(symbol: "exclamationmark.triangle.fill", text: Text(verbatim: error), foreground: PWColor.warning, background: PWColor.warningTint) { EmptyView() }
                Divider()
            }
            switch network.tab {
            case .conditions: NetworkConditionsPane(network: network)
            case .dns: DNSSpoofingPane(network: network)
            case .externalProxy: ExternalProxyPane(network: network)
            case .reverseProxy: ReverseProxyPane(network: network)
            case .clientCertificate: ClientCertificatePane(network: network)
            }
        }
        .frame(minWidth: 720, minHeight: 460)
        .background(PWColor.bgSurface)
    }
}

struct NetworkPaneHeader: View {
    let title: String
    let detail: String
    var addTitle: String?
    var onAdd: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: PWSpace.half) {
                Text(verbatim: title).font(.system(size: 15, weight: .semibold))
                Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
            }
            Spacer()
            if let addTitle {
                Button(action: onAdd) {
                    Label(addTitle, systemImage: "plus")
                }
            }
        }
        .padding(.horizontal, PWSpace.s4)
        .padding(.vertical, PWSpace.s3)
    }
}

struct NetworkRow<Trailing: View>: View {
    let isEnabled: Bool
    let title: String
    let subtitle: String
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: PWSpace.s3) {
            Toggle("", isOn: Binding { isEnabled } set: { onToggle($0) })
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
            VStack(alignment: .leading, spacing: PWSpace.half) {
                Text(verbatim: title)
                    .font(.system(size: 13))
                    .foregroundStyle(isEnabled ? PWColor.textPrimary : PWColor.textTertiary)
                Text(verbatim: subtitle)
                    .font(PWFont.headerValue)
                    .foregroundStyle(PWColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            trailing
            Button("Sửa", action: onEdit).controlSize(.small)
            IconButton(symbol: "trash", label: "Xoá", role: .destructive, action: onDelete)
        }
        .padding(.vertical, PWSpace.half)
        .contextMenu {
            Button("Sửa…", action: onEdit)
            Button("Xoá", action: onDelete)
        }
    }
}

struct NetworkConditionsPane: View {
    let network: NetworkModel
    @State private var editing: NetworkConditionRule?

    var body: some View {
        VStack(spacing: 0) {
            NetworkPaneHeader(title: "Network Conditions", detail: "Giả lập mạng chậm, trễ hoặc mất gói. Rule đầu tiên khớp sẽ được dùng.", addTitle: "Thêm") {
                editing = NetworkConditionRule(name: NetworkProfile.threeG.name, profile: .threeG)
            }
            List {
                if network.settings.networkConditions.isEmpty {
                    NetworkEmptyText(text: "Chưa có rule. Thêm một preset như 3G để thử app trên mạng chậm.")
                }
                ForEach(network.settings.networkConditions) { rule in
                    NetworkRow(
                        isEnabled: rule.isEnabled,
                        title: rule.name,
                        subtitle: (rule.matcher?.pattern ?? "Toàn cục") + " · " + NetworkText.profile(rule.profile),
                        onToggle: { network.setConditionEnabled(rule.id, $0) },
                        onEdit: { editing = rule },
                        onDelete: { network.deleteCondition(rule.id) }
                    ) {
                        Badge(text: rule.profile.name, style: BadgeStyle(foreground: PWNSColor.warning, background: PWNSColor.warningTint))
                    }
                }
            }
            .listStyle(.inset)
        }
        .sheet(item: $editing) { rule in
            NetworkConditionEditor(rule: rule) { saved in
                network.saveCondition(saved)
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }
}

struct NetworkEmptyText: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(PWColor.textTertiary)
    }
}

struct NetworkConditionEditor: View {
    @State var rule: NetworkConditionRule
    @State private var scoped: Bool
    @State private var pattern: String
    let onSave: (NetworkConditionRule) -> Void
    let onCancel: () -> Void

    init(rule: NetworkConditionRule, onSave: @escaping (NetworkConditionRule) -> Void, onCancel: @escaping () -> Void) {
        _rule = State(initialValue: rule)
        _scoped = State(initialValue: rule.matcher != nil)
        _pattern = State(initialValue: rule.matcher?.pattern ?? "")
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private var presetName: Binding<String> {
        Binding {
            NetworkProfile.presets.first { $0 == rule.profile }?.name ?? ""
        } set: { name in
            if let preset = NetworkProfile.presets.first(where: { $0.name == name }) {
                if rule.name == rule.profile.name || rule.name.isEmpty { rule.name = preset.name }
                rule.profile = preset
            }
        }
    }

    private func optionalKbps(_ keyPath: WritableKeyPath<NetworkProfile, Int?>) -> Binding<Int> {
        Binding { rule.profile[keyPath: keyPath] ?? 0 } set: { rule.profile[keyPath: keyPath] = $0 > 0 ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s3) {
            Text("Network Condition").font(.headline)
            Form {
                TextField("Tên", text: $rule.name)
                Picker("Preset", selection: presetName) {
                    Text("Tuỳ chỉnh").tag("")
                    ForEach(NetworkProfile.presets, id: \.name) { preset in
                        Text(verbatim: preset.name + " · " + NetworkText.profile(preset)).tag(preset.name)
                    }
                }
                TextField("Download (Kbps, 0 = không giới hạn)", value: optionalKbps(\.downloadKbps), format: .number)
                TextField("Upload (Kbps, 0 = không giới hạn)", value: optionalKbps(\.uploadKbps), format: .number)
                TextField("Độ trễ thêm (ms)", value: $rule.profile.latencyMs, format: .number)
                TextField("Mất gói (%)", value: $rule.profile.packetLossPercent, format: .number)
                Picker("Áp dụng cho", selection: $scoped) {
                    Text("Mọi request").tag(false)
                    Text("URL khớp pattern").tag(true)
                }
                .pickerStyle(.radioGroup)
                if scoped {
                    TextField("Pattern", text: $pattern, prompt: Text("*://api.example.com/*"))
                }
            }
            Text(verbatim: NetworkText.profile(rule.profile))
                .font(.system(size: 11))
                .foregroundStyle(PWColor.textTertiary)
            HStack {
                Spacer()
                Button("Huỷ", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lưu") {
                    var saved = rule
                    if rule.profile != NetworkProfile.presets.first(where: { $0.name == rule.profile.name }) && NetworkProfile.presets.contains(where: { $0.name == rule.profile.name }) {
                        saved.profile.name = "Tuỳ chỉnh"
                    }
                    let trimmed = pattern.trimmingCharacters(in: .whitespaces)
                    saved.matcher = scoped && !trimmed.isEmpty ? RuleMatcher(pattern: trimmed) : nil
                    saved.profile.packetLossPercent = min(100, max(0, saved.profile.packetLossPercent))
                    saved.profile.latencyMs = max(0, saved.profile.latencyMs)
                    onSave(saved)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(rule.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(PWSpace.s4)
        .frame(width: 480)
    }
}

struct DNSSpoofingPane: View {
    let network: NetworkModel
    @State private var editing: DNSOverride?

    var body: some View {
        VStack(spacing: 0) {
            NetworkPaneHeader(title: "DNS Spoofing", detail: "Trỏ host về IP khác. Header Host và SNI giữ nguyên.", addTitle: "Thêm") {
                editing = DNSOverride(hostPattern: "", address: "127.0.0.1")
            }
            List {
                if network.settings.dnsOverrides.isEmpty {
                    NetworkEmptyText(text: "Chưa có mục nào. Ví dụ: api.example.com → 10.0.0.12")
                }
                ForEach(network.settings.dnsOverrides) { entry in
                    NetworkRow(
                        isEnabled: entry.isEnabled,
                        title: entry.hostPattern,
                        subtitle: "→ " + entry.address,
                        onToggle: { network.setDNSEnabled(entry.id, $0) },
                        onEdit: { editing = entry },
                        onDelete: { network.deleteDNS(entry.id) }
                    ) {
                        EmptyView()
                    }
                }
            }
            .listStyle(.inset)
        }
        .sheet(item: $editing) { entry in
            DNSEditor(entry: entry) { saved in
                network.saveDNS(saved)
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }
}

struct DNSEditor: View {
    @State var entry: DNSOverride
    let onSave: (DNSOverride) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s3) {
            Text("DNS Spoofing").font(.headline)
            Form {
                TextField("Host", text: $entry.hostPattern, prompt: Text("api.example.com hoặc *.example.com"))
                TextField("IP", text: $entry.address, prompt: Text("10.0.0.12"))
            }
            HStack {
                Spacer()
                Button("Huỷ", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lưu") {
                    var saved = entry
                    saved.hostPattern = entry.hostPattern.trimmingCharacters(in: .whitespaces).lowercased()
                    saved.address = entry.address.trimmingCharacters(in: .whitespaces)
                    onSave(saved)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(entry.hostPattern.trimmingCharacters(in: .whitespaces).isEmpty || entry.address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(PWSpace.s4)
        .frame(width: 420)
    }
}

struct ExternalProxyPane: View {
    let network: NetworkModel
    @State private var draft = ExternalProxy(isEnabled: false, kind: .http, host: "", port: 8080)
    @State private var password = ""
    @State private var bypass = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NetworkPaneHeader(title: "External Proxy", detail: "Chuyển tiếp traffic ra ngoài qua một proxy khác. Mật khẩu lưu trong Keychain, không ghi vào network.json.")
            Form {
                Toggle("Dùng proxy ngoài", isOn: $draft.isEnabled)
                    .toggleStyle(.switch)
                Picker("Loại", selection: $draft.kind) {
                    Text("HTTP").tag(ExternalProxyKind.http)
                    Text("SOCKS5").tag(ExternalProxyKind.socks5)
                }
                .pickerStyle(.segmented)
                TextField("Host", text: $draft.host, prompt: Text("proxy.corp.local"))
                TextField("Cổng", value: $draft.port, format: .number.grouping(.never))
                TextField("Tài khoản", text: Binding { draft.username ?? "" } set: { draft.username = $0.isEmpty ? nil : $0 })
                SecureField("Mật khẩu", text: $password)
                TextField("Bỏ qua (mỗi dòng một host)", text: $bypass, axis: .vertical)
                    .lineLimit(3...6)
            }
            .formStyle(.grouped)
            HStack {
                Button("Xoá cấu hình") {
                    network.setExternalProxy(nil)
                    load()
                }
                .disabled(network.settings.externalProxy == nil)
                Spacer()
                Button("Lưu") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.host.trimmingCharacters(in: .whitespaces).isEmpty || !(1...65_535).contains(draft.port))
            }
            .padding(.horizontal, PWSpace.s4)
            .padding(.bottom, PWSpace.s3)
        }
        .onAppear(perform: load)
    }

    private func load() {
        let current = network.settings.externalProxy
        draft = current ?? ExternalProxy(isEnabled: false, kind: .http, host: "", port: 8080)
        password = current?.password ?? ""
        bypass = (current?.bypassHosts ?? []).joined(separator: "\n")
    }

    private func save() {
        var saved = draft
        saved.host = draft.host.trimmingCharacters(in: .whitespaces)
        saved.password = password.isEmpty ? nil : password
        saved.bypassHosts = bypass.split(whereSeparator: { $0.isNewline || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        network.setExternalProxy(saved)
    }
}

struct ReverseProxyPane: View {
    let network: NetworkModel
    @State private var editing: ReverseProxyRule?

    var body: some View {
        VStack(spacing: 0) {
            NetworkPaneHeader(title: "Reverse Proxy", detail: "Mở một cổng cục bộ, mọi request tới cổng đó được chuyển tới URL đích và ghi lại.", addTitle: "Thêm") {
                editing = ReverseProxyRule(listenPort: 8081, target: "https://")
            }
            List {
                if network.settings.reverseProxies.isEmpty {
                    NetworkEmptyText(text: "Chưa có mục nào. Ví dụ: 127.0.0.1:8081 → https://api.example.com")
                }
                ForEach(network.settings.reverseProxies) { rule in
                    NetworkRow(
                        isEnabled: rule.isEnabled,
                        title: "127.0.0.1:" + String(rule.listenPort),
                        subtitle: "→ " + rule.target + (rule.preserveHostHeader ? " · giữ Host" : ""),
                        onToggle: { network.setReverseEnabled(rule.id, $0) },
                        onEdit: { editing = rule },
                        onDelete: { network.deleteReverse(rule.id) }
                    ) {
                        EmptyView()
                    }
                }
            }
            .listStyle(.inset)
        }
        .sheet(item: $editing) { rule in
            ReverseProxyEditor(rule: rule) { saved in
                network.saveReverse(saved)
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }
}

struct ReverseProxyEditor: View {
    @State var rule: ReverseProxyRule
    let onSave: (ReverseProxyRule) -> Void
    let onCancel: () -> Void

    private var isValid: Bool {
        guard (1...65_535).contains(rule.listenPort), let url = URL(string: rule.target.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https"].contains(scheme) && url.host != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s3) {
            Text("Reverse Proxy").font(.headline)
            Form {
                TextField("Cổng nghe", value: $rule.listenPort, format: .number.grouping(.never))
                TextField("URL đích", text: $rule.target, prompt: Text("https://api.example.com"))
                Toggle("Giữ header Host gốc", isOn: $rule.preserveHostHeader)
            }
            HStack {
                Spacer()
                Button("Huỷ", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lưu") {
                    var saved = rule
                    saved.target = rule.target.trimmingCharacters(in: .whitespaces)
                    onSave(saved)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .padding(PWSpace.s4)
        .frame(width: 440)
    }
}

struct NetworkBadges: View {
    let network: NetworkModel

    var body: some View {
        HStack(spacing: PWSpace.s1) {
            ForEach(network.badges) { badge in
                Button {
                    network.open(badge.tab)
                } label: {
                    HStack(spacing: PWSpace.s1) {
                        Image(systemName: badge.symbol).font(.system(size: 9))
                        Text(verbatim: badge.text).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(PWColor.warning)
                    .padding(.horizontal, PWSpace.s2)
                    .frame(height: 20)
                    .background(Capsule().fill(PWColor.warningTint))
                }
                .buttonStyle(.plain)
                .help(badge.detail)
                .accessibilityLabel(Text(verbatim: badge.detail))
            }
        }
    }
}

struct ClientCertificatePane: View {
    let network: NetworkModel
    @State private var editing: ClientCertificate?

    var body: some View {
        VStack(spacing: 0) {
            NetworkPaneHeader(title: "Client Certificate", detail: "Gửi chứng chỉ phía client (mTLS) tới host khớp. Chỉ áp dụng cho host đang bật giải mã.", addTitle: "Thêm") {
                editing = ClientCertificate(hostPattern: "", certificatePath: "")
            }
            List {
                if network.settings.clientCertificates.isEmpty {
                    NetworkEmptyText(text: "Chưa có chứng chỉ nào. Ví dụ: api.example.com dùng client.p12")
                }
                ForEach(network.settings.clientCertificates) { entry in
                    NetworkRow(
                        isEnabled: entry.isEnabled,
                        title: entry.hostPattern,
                        subtitle: URL(fileURLWithPath: entry.certificatePath).lastPathComponent,
                        onToggle: { network.setClientCertificateEnabled(entry.id, $0) },
                        onEdit: { editing = entry },
                        onDelete: { network.deleteClientCertificate(entry.id) }
                    ) {
                        if let issue = network.clientCertificateIssue(entry) {
                            Label(issue, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(PWColor.warning)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .sheet(item: $editing) { entry in
            ClientCertificateEditor(entry: entry, issue: network.clientCertificateIssue) { saved in
                network.saveClientCertificate(saved)
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }
}

struct ClientCertificateEditor: View {
    @State var entry: ClientCertificate
    let issue: (ClientCertificate) -> String?
    let onSave: (ClientCertificate) -> Void
    let onCancel: () -> Void

    private var password: Binding<String> {
        Binding { entry.password ?? "" } set: { entry.password = $0.isEmpty ? nil : $0 }
    }

    private var normalized: ClientCertificate {
        var saved = entry
        saved.hostPattern = entry.hostPattern.trimmingCharacters(in: .whitespaces).lowercased()
        if saved.isPKCS12 { saved.keyPath = nil }
        return saved
    }

    private func choose(_ types: [String]) -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    private func fileRow(_ title: String, path: String, types: [String], onPick: @escaping (String) -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Text(verbatim: path.isEmpty ? "Chưa chọn" : URL(fileURLWithPath: path).lastPathComponent)
                    .foregroundStyle(path.isEmpty ? PWColor.textTertiary : PWColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
                Spacer()
                Button("Chọn file…") {
                    if let picked = choose(types) { onPick(picked) }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s3) {
            Text("Client Certificate").font(.headline)
            Form {
                TextField("Host", text: $entry.hostPattern, prompt: Text("api.example.com hoặc *.example.com"))
                fileRow("Chứng chỉ", path: entry.certificatePath, types: ["p12", "pfx", "pem", "crt", "cer"]) { entry.certificatePath = $0 }
                if !entry.certificatePath.isEmpty, !entry.isPKCS12 {
                    fileRow("Private key", path: entry.keyPath ?? "", types: ["pem", "key"]) { entry.keyPath = $0 }
                }
                SecureField("Mật khẩu", text: password, prompt: Text("Để trống nếu file không có mật khẩu"))
            }
            if !entry.certificatePath.isEmpty, let issue = issue(normalized) {
                Label(issue, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(PWColor.warning)
            }
            HStack {
                Spacer()
                Button("Huỷ", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lưu") { onSave(normalized) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(issue(normalized) != nil)
            }
        }
        .padding(PWSpace.s4)
        .frame(width: 460)
    }
}
