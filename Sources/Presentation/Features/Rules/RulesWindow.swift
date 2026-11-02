import AppKit
import Domain
import SwiftUI

extension RuleKind: Identifiable {
    public var id: String { rawValue }

    var title: String {
        switch self {
        case .mapLocal: "Map Local"
        case .mapRemote: "Map Remote"
        case .block: "Chặn"
        case .breakpoint: "Breakpoint"
        case .script: "Script"
        }
    }

    var subtitle: String {
        switch self {
        case .mapLocal: "Trả response dựng sẵn, không gọi server"
        case .mapRemote: "Chuyển request sang host hoặc path khác"
        case .block: "Trả status hoặc ngắt kết nối"
        case .breakpoint: "Dừng request hoặc response để sửa tay"
        case .script: "Chạy JavaScript trên request và response"
        }
    }

    var symbol: String {
        switch self {
        case .mapLocal: "doc.text"
        case .mapRemote: "arrow.triangle.branch"
        case .block: "nosign"
        case .breakpoint: "pause.circle"
        case .script: "curlybraces"
        }
    }
}

enum RuleSummary {
    static func action(_ rule: Rule) -> String {
        switch rule.action {
        case .mapLocal(let response):
            let source = response.directoryPath.map { "thư mục " + URL(fileURLWithPath: $0).lastPathComponent }
                ?? response.filePath.map { "file " + URL(fileURLWithPath: $0).lastPathComponent }
                ?? (response.body.map { ByteFormat.string($0.count) + " nhập tay" } ?? "body rỗng")
            return String(response.statusCode) + " · " + source
        case .mapRemote(let target):
            let host = target.host.map { $0 + (target.port.map { ":" + String($0) } ?? "") } ?? "giữ host"
            let scheme = target.scheme.map { $0 + "://" } ?? ""
            return "→ " + scheme + host + (target.path ?? "") + (target.preserveHostHeader ? " · giữ Host" : "")
        case .block(let behavior):
            switch behavior {
            case .dropConnection: return "ngắt kết nối"
            case .returnStatus(let status): return "trả " + String(status)
            }
        }
    }
}

public struct RulesWindow: View {
    public static let windowID = "rules"
    @Bindable var rules: RulesModel
    @State private var newAllowPattern = ""

    public init(rules: RulesModel) {
        self.rules = rules
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PWSpace.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rules").font(.system(size: 15, weight: .semibold))
                    Text(verbatim: String(rules.activeCount) + " rule đang bật · thứ tự trong nhóm là thứ tự ưu tiên")
                        .font(.system(size: 11))
                        .foregroundStyle(PWColor.textTertiary)
                }
                Spacer()
                Menu {
                    ForEach(RulesModel.editableKinds) { kind in
                        Button(kind.title) { rules.beginNew(kind) }
                    }
                    Button("Breakpoint") { rules.beginNewBreakpoint() }
                    Button("Script") { rules.beginNewScript() }
                } label: {
                    Label("Thêm rule", systemImage: "plus")
                }
                .menuStyle(.borderedButton)
                .fixedSize()
            }
            .padding(.horizontal, PWSpace.s4)
            .padding(.vertical, PWSpace.s3)
            Divider()
            if let error = rules.lastError {
                InlineBanner(symbol: "exclamationmark.triangle.fill", text: Text(verbatim: error), foreground: PWColor.warning, background: PWColor.warningTint) { EmptyView() }
            }
            List {
                ForEach(RulesModel.editableKinds) { kind in
                    Section {
                        let group = rules.rules(of: kind)
                        RuleGroupHeader(kind: kind, rules: rules)
                        if group.isEmpty {
                            Text(verbatim: kind.subtitle + ". Chưa có rule.")
                                .font(.system(size: 12))
                                .foregroundStyle(PWColor.textTertiary)
                        }
                        ForEach(group) { rule in
                            RuleRow(rule: rule, rules: rules)
                        }
                        .onMove { source, destination in rules.move(kind, from: source, to: destination) }
                    }
                }
                Section {
                    GroupHeaderRow(symbol: RuleKind.breakpoint.symbol, title: "Breakpoint", states: rules.breakpoints.map(\.isEnabled), help: "Bật/tắt cả nhóm Breakpoint", addHelp: "Thêm breakpoint") { rules.setBreakpointsEnabled($0) } onAdd: {
                        rules.beginNewBreakpoint()
                    }
                    if rules.breakpoints.isEmpty {
                        Text(verbatim: RuleKind.breakpoint.subtitle + ". Chưa có breakpoint.")
                            .font(.system(size: 12))
                            .foregroundStyle(PWColor.textTertiary)
                    }
                    ForEach(rules.breakpoints) { rule in
                        BreakpointRow(rule: rule, rules: rules)
                    }
                    .onMove { rules.moveBreakpoints(from: $0, to: $1) }
                }
                Section {
                    GroupHeaderRow(symbol: RuleKind.script.symbol, title: RuleKind.script.title, states: rules.scripts.map(\.isEnabled), help: "Bật/tắt cả nhóm Script", addHelp: "Thêm script") { rules.setScriptsEnabled($0) } onAdd: {
                        rules.beginNewScript()
                    }
                    if rules.scripts.isEmpty {
                        Text(verbatim: RuleKind.script.subtitle + ". Chưa có script.")
                            .font(.system(size: 12))
                            .foregroundStyle(PWColor.textTertiary)
                    }
                    ForEach(rules.scripts) { rule in
                        ScriptRow(rule: rule, rules: rules)
                    }
                    .onMove { rules.moveScripts(from: $0, to: $1) }
                }
                Section {
                    Toggle(isOn: Binding { rules.ruleSet.allowListEnabled } set: { rules.setAllowListEnabled($0) }) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Chỉ ghi các URL khớp")
                            Text("Phần còn lại vẫn đi qua proxy nhưng không được ghi.")
                                .font(.system(size: 11))
                                .foregroundStyle(PWColor.textTertiary)
                        }
                    }
                    .toggleStyle(.switch)
                    ForEach(Array(rules.ruleSet.allowList.enumerated()), id: \.offset) { index, matcher in
                        HStack {
                            Text(verbatim: matcher.pattern).font(PWFont.headerValue)
                            Spacer()
                            Button {
                                rules.removeAllowPattern(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(PWColor.textTertiary)
                            .help("Xoá pattern")
                            .accessibilityLabel(Text("Xoá pattern"))
                        }
                    }
                    HStack {
                        TextField("*://api.example.com/*", text: $newAllowPattern)
                            .font(PWFont.headerValue)
                            .onSubmit(addAllow)
                        Button("Thêm", action: addAllow)
                            .disabled(newAllowPattern.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("Allow list")
                }
            }
            .listStyle(.inset)
        }
        .frame(minWidth: 640, minHeight: 480)
        .sheet(item: $rules.editingScript) { draft in
            ScriptRuleEditor(draft: draft, runner: rules.scriptDryRunner) { rule in
                rules.saveScript(rule)
                rules.editingScript = nil
            } onCancel: {
                rules.editingScript = nil
            }
        }
        .sheet(item: $rules.editingBreakpoint) { draft in
            BreakpointRuleEditor(draft: draft) { rule in
                rules.saveBreakpoint(rule)
                rules.editingBreakpoint = nil
            } onCancel: {
                rules.editingBreakpoint = nil
            }
        }
        .sheet(item: $rules.editing) { draft in
            RuleEditor(draft: draft) { rule in
                rules.save(rule)
                rules.editing = nil
            } onCancel: {
                rules.editing = nil
            }
        }
    }

    private func addAllow() {
        rules.addAllowPattern(newAllowPattern)
        newAllowPattern = ""
    }
}

struct RuleGroupHeader: View {
    let kind: RuleKind
    let rules: RulesModel

    var body: some View {
        GroupHeaderRow(symbol: kind.symbol, title: kind.title, states: rules.rules(of: kind).map(\.isEnabled), help: "Bật/tắt cả nhóm " + kind.title, addHelp: "Thêm rule " + kind.title) {
            rules.setGroupEnabled(kind, $0)
        } onAdd: {
            rules.beginNew(kind)
        }
    }
}

enum GroupToggleState: Equatable {
    case on
    case off
    case mixed

    init(_ states: [Bool]) {
        if states.allSatisfy({ $0 }) {
            self = .on
        } else if states.contains(true) {
            self = .mixed
        } else {
            self = .off
        }
    }
}

struct GroupHeaderRow: View {
    let symbol: String
    let title: String
    let states: [Bool]
    let help: String
    let addHelp: String
    let onToggle: (Bool) -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: PWSpace.s2) {
            Image(systemName: symbol).foregroundStyle(PWColor.textTertiary)
            Text(verbatim: title).font(.system(size: 12, weight: .semibold))
            Text(verbatim: String(states.count)).font(.system(size: 11).monospacedDigit()).foregroundStyle(PWColor.textTertiary)
            Spacer()
            if !states.isEmpty {
                MixedSwitch(state: GroupToggleState(states), action: onToggle)
                    .help(help)
            }
            Button(action: onAdd) {
                Image(systemName: "plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(PWColor.accentText)
            .help(addHelp)
            .accessibilityLabel(Text(verbatim: addHelp))
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .moveDisabled(true)
    }
}

struct MixedSwitch: View {
    let state: GroupToggleState
    let action: (Bool) -> Void

    var body: some View {
        if state == .mixed {
            Button {
                action(true)
            } label: {
                ZStack {
                    Capsule().fill(PWColor.accentFill.opacity(0.35))
                    Capsule().strokeBorder(PWColor.accentFill.opacity(0.6), lineWidth: 0.5)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 12, height: 3)
                }
                .frame(width: 36, height: 16)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Bật cả nhóm"))
            .accessibilityValue(Text("Một phần"))
        } else {
            Toggle("", isOn: Binding { state == .on } set: { action($0) })
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
    }
}

struct RuleRow: View {
    let rule: Rule
    let rules: RulesModel

    var body: some View {
        HStack(spacing: PWSpace.s3) {
            Toggle("", isOn: Binding { rule.isEnabled } set: { rules.setEnabled(rule.id, $0) })
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: rule.name)
                    .font(.system(size: 13))
                    .foregroundStyle(rule.isEnabled ? PWColor.textPrimary : PWColor.textTertiary)
                HStack(spacing: PWSpace.s2) {
                    if !rule.matcher.methods.isEmpty {
                        Text(verbatim: rule.matcher.methods.joined(separator: " "))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(PWColor.textSecondary)
                    }
                    Text(verbatim: rule.matcher.pattern)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(PWColor.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if rule.matcher.mode == .regex {
                        Text("regex").font(.system(size: 10)).foregroundStyle(PWColor.textTertiary)
                    }
                }
            }
            Spacer(minLength: PWSpace.s2)
            Text(verbatim: RuleSummary.action(rule))
                .font(.system(size: 12))
                .foregroundStyle(PWColor.textSecondary)
                .lineLimit(1)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { rules.beginEdit(rule.id) }
        .contextMenu {
            Button("Sửa…") { rules.beginEdit(rule.id) }
            Button("Nhân bản") { rules.duplicate(rule.id) }
            Divider()
            Button("Xoá", role: .destructive) { rules.delete(rule.id) }
        }
    }
}

struct RuleEditor: View {
    @State var draft: RuleDraft
    let onSave: (Rule) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Tên", text: $draft.name)
                    Picker("Kiểu pattern", selection: $draft.mode) {
                        Text("Wildcard").tag(RuleMatcher.Mode.wildcard)
                        Text("Regex").tag(RuleMatcher.Mode.regex)
                    }
                    .pickerStyle(.segmented)
                    TextField("Pattern", text: $draft.pattern, prompt: Text(verbatim: draft.mode == .wildcard ? "https://api.example.com/v1/*" : "^https://api\\.example\\.com/.*"))
                        .font(PWFont.headerValue)
                    if draft.mode == .wildcard {
                        Toggle("Khớp cả path con và query", isOn: $draft.includeSubpaths)
                    }
                    LabeledContent("Method") {
                        HStack(spacing: 2) {
                            ForEach(RuleDraft.commonMethods, id: \.self) { method in
                                Toggle(method, isOn: Binding { draft.methods.contains(method) } set: { on in
                                    if on { draft.methods.insert(method) } else { draft.methods.remove(method) }
                                })
                                .toggleStyle(ChipToggleStyle())
                            }
                        }
                    }
                    if draft.methods.isEmpty {
                        Text("Không chọn method nào nghĩa là mọi method.").font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
                    }
                    LabeledContent("Thử URL") {
                        PatternTestField(text: $draft.testURL, result: draft.testResult)
                    }
                } header: {
                    Text("Khớp request")
                }
                switch draft.kind {
                case .mapLocal: mapLocalSection
                case .mapRemote: mapRemoteSection
                case .block, .breakpoint, .script: blockSection
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let error = draft.validationError {
                    Label(error, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(PWColor.warning)
                }
                Spacer()
                Button("Huỷ", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lưu") { onSave(draft.rule) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.validationError != nil)
            }
            .padding(PWSpace.s3)
        }
        .frame(width: 600, height: 640)
    }

    private var mapLocalSection: some View {
        Section {
            TextField("Status", text: $draft.statusCode)
            VStack(alignment: .leading, spacing: 4) {
                Text("Header, mỗi dòng một cặp Tên: Giá trị").font(.system(size: 12)).foregroundStyle(PWColor.textSecondary)
                TextEditor(text: $draft.headersText)
                    .font(PWFont.headerValue)
                    .frame(height: 60)
            }
            Picker("Body", selection: $draft.bodySource) {
                Text("Nhập tay").tag(RuleDraft.BodySource.inline)
                Text("File").tag(RuleDraft.BodySource.file)
                Text("Thư mục").tag(RuleDraft.BodySource.directory)
            }
            .pickerStyle(.segmented)
            switch draft.bodySource {
            case .inline:
                TextEditor(text: $draft.bodyText)
                    .font(PWFont.body)
                    .frame(minHeight: 120)
            case .file:
                PathPicker(path: $draft.filePath, directory: false)
            case .directory:
                PathPicker(path: $draft.directoryPath, directory: true)
                Text("Path của request được nối vào thư mục để tìm file.").font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
            }
        } header: {
            Text("Response trả về")
        }
    }

    private var mapRemoteSection: some View {
        Section {
            Picker("Scheme", selection: $draft.remoteScheme) {
                Text("Giữ nguyên").tag("")
                Text("http").tag("http")
                Text("https").tag("https")
            }
            TextField("Host", text: $draft.remoteHost, prompt: Text("giữ nguyên"))
            TextField("Port", text: $draft.remotePort, prompt: Text("giữ nguyên"))
            TextField("Path", text: $draft.remotePath, prompt: Text("giữ nguyên"))
            TextField("Query", text: $draft.remoteQuery, prompt: Text("giữ nguyên"))
            Toggle("Giữ header Host gốc", isOn: $draft.preserveHost)
        } header: {
            Text("Gửi tới")
        } footer: {
            Text("Trường để trống giữ nguyên giá trị của request gốc.").font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
        }
    }

    private var blockSection: some View {
        Section {
            Picker("Khi khớp", selection: $draft.blockDrops) {
                Text("Trả status").tag(false)
                Text("Ngắt kết nối").tag(true)
            }
            .pickerStyle(.radioGroup)
            if !draft.blockDrops {
                TextField("Status", text: $draft.blockStatus)
            }
        } header: {
            Text("Chặn")
        }
    }
}

struct PatternTestField: View {
    @Binding var text: String
    let result: PatternTestResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Thử URL", text: $text, prompt: Text(verbatim: "https://api.example.com/v1/orders").foregroundStyle(PWColor.textTertiary))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(PWFont.headerValue)
            PatternTestBadge(result: result)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PatternTestBadge: View {
    let result: PatternTestResult

    var body: some View {
        switch result {
        case .empty:
            Text("Nhập URL để thử pattern").font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
        case .matches:
            Label("Khớp", systemImage: "checkmark.circle.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(PWColor.success)
        case .noMatch:
            Label("Không khớp", systemImage: "xmark.circle").font(.system(size: 12)).foregroundStyle(PWColor.textSecondary)
        case .invalid(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(PWColor.error)
        }
    }
}

struct PathPicker: View {
    @Binding var path: String
    let directory: Bool

    var body: some View {
        HStack {
            Text(verbatim: path.isEmpty ? (directory ? "Chưa chọn thư mục" : "Chưa chọn file") : path)
                .font(PWFont.headerValue)
                .foregroundStyle(path.isEmpty ? PWColor.textTertiary : PWColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button(directory ? "Chọn thư mục…" : "Chọn file…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = !directory
                panel.canChooseDirectories = directory
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url { path = url.path }
            }
        }
    }
}

struct BreakpointRow: View {
    let rule: BreakpointRule
    let rules: RulesModel

    var body: some View {
        HStack(spacing: PWSpace.s3) {
            Toggle("", isOn: Binding { rule.isEnabled } set: { rules.setBreakpointEnabled(rule.id, $0) })
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: rule.name)
                    .font(.system(size: 13))
                    .foregroundStyle(rule.isEnabled ? PWColor.textPrimary : PWColor.textTertiary)
                Text(verbatim: (rule.matcher.methods.isEmpty ? "" : rule.matcher.methods.joined(separator: " ") + "  ") + rule.matcher.pattern)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(PWColor.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: PWSpace.s2)
            Text(verbatim: [rule.onRequest ? "Request" : nil, rule.onResponse ? "Response" : nil].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(PWColor.textSecondary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { rules.beginEditBreakpoint(rule.id) }
        .contextMenu {
            Button("Sửa…") { rules.beginEditBreakpoint(rule.id) }
            Button("Nhân bản") { rules.duplicateBreakpoint(rule.id) }
            Divider()
            Button("Xoá", role: .destructive) { rules.deleteBreakpoint(rule.id) }
        }
    }
}

struct BreakpointRuleEditor: View {
    @State var draft: BreakpointDraft
    let onSave: (BreakpointRule) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Tên", text: $draft.name)
                    Picker("Kiểu pattern", selection: $draft.mode) {
                        Text("Wildcard").tag(RuleMatcher.Mode.wildcard)
                        Text("Regex").tag(RuleMatcher.Mode.regex)
                    }
                    .pickerStyle(.segmented)
                    TextField("Pattern", text: $draft.pattern).font(PWFont.headerValue)
                    if draft.mode == .wildcard {
                        Toggle("Khớp cả path con và query", isOn: $draft.includeSubpaths)
                    }
                    LabeledContent("Method") {
                        HStack(spacing: 2) {
                            ForEach(RuleDraft.commonMethods, id: \.self) { method in
                                Toggle(method, isOn: Binding { draft.methods.contains(method) } set: { on in
                                    if on { draft.methods.insert(method) } else { draft.methods.remove(method) }
                                })
                                .toggleStyle(ChipToggleStyle())
                            }
                        }
                    }
                    LabeledContent("Thử URL") {
                        PatternTestField(text: $draft.testURL, result: draft.testResult)
                    }
                } header: {
                    Text("Khớp request")
                }
                Section {
                    Toggle("Dừng trước khi gửi request đi", isOn: $draft.onRequest)
                    Toggle("Dừng khi có response, trước khi trả cho client", isOn: $draft.onResponse)
                } header: {
                    Text("Dừng ở pha")
                } footer: {
                    Text("Khi dừng, cửa sổ Breakpoint mở ra để sửa. Sau 5 phút không xử lý thì request tự đi tiếp không sửa.")
                        .font(.system(size: 11))
                        .foregroundStyle(PWColor.textTertiary)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let error = draft.validationError {
                    Label(error, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(PWColor.warning)
                }
                Spacer()
                Button("Huỷ", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lưu") { onSave(draft.rule) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.validationError != nil)
            }
            .padding(PWSpace.s3)
        }
        .frame(width: 600, height: 520)
    }
}
