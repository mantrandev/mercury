import AppKit
import Domain
import SwiftUI

struct CodeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.font = CodeEditor.font
        textView.textColor = PWNSColor.textPrimary
        textView.backgroundColor = PWNSColor.surface
        textView.insertionPointColor = PWNSColor.textPrimary
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.delegate = context.coordinator
        textView.string = text
        CodeEditor.highlight(textView)
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = PWNSColor.surface
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
        CodeEditor.highlight(textView)
    }

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    static func color(_ kind: JSTokenKind) -> NSColor {
        switch kind {
        case .keyword: PWNSColor.accentText
        case .string: PWNSColor.success
        case .comment: PWNSColor.textTertiary
        case .number: PWNSColor.warning
        }
    }

    static func highlight(_ textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: PWNSColor.textPrimary], range: full)
        for token in JSHighlighter.tokens(storage.string) where token.range.upperBound <= storage.length {
            storage.addAttribute(.foregroundColor, value: color(token.kind), range: NSRange(location: token.range.lowerBound, length: token.range.count))
        }
        storage.endEditing()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            CodeEditor.highlight(textView)
            text.wrappedValue = textView.string
        }
    }
}

struct ScriptRow: View {
    let rule: ScriptRule
    let rules: RulesModel

    var body: some View {
        HStack(spacing: PWSpace.s3) {
            Toggle("", isOn: Binding { rule.isEnabled } set: { rules.setScriptEnabled(rule.id, $0) })
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
            VStack(alignment: .leading, spacing: PWSpace.half) {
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
            Text(verbatim: ScriptSummary.hooks(rule.source))
                .font(.system(size: 12))
                .foregroundStyle(PWColor.textSecondary)
        }
        .padding(.vertical, PWSpace.s1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { rules.beginEditScript(rule.id) }
        .contextMenu {
            Button("Sửa…") { rules.beginEditScript(rule.id) }
            Button("Nhân bản") { rules.duplicateScript(rule.id) }
            Divider()
            Button("Xoá", role: .destructive) { rules.deleteScript(rule.id) }
        }
    }
}

enum ScriptSummary {
    static func hooks(_ source: String) -> String {
        let parts = [source.contains("onRequest") ? "onRequest" : nil, source.contains("onResponse") ? "onResponse" : nil].compactMap { $0 }
        return parts.isEmpty ? "chưa có hàm" : parts.joined(separator: " · ")
    }
}

struct ScriptRuleEditor: View {
    @State var draft: ScriptDraft
    var runner: ScriptDryRunner?
    let onSave: (ScriptRule) -> Void
    let onCancel: () -> Void
    @State private var report: ScriptDryRunReport?
    @State private var running = false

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
                    LabeledContent("Method") {
                        HStack(spacing: PWSpace.half) {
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
            }
            .formStyle(.grouped)
            .frame(height: 250)
            HStack {
                Text("JavaScript").font(PWFont.sectionHeader).foregroundStyle(PWColor.textSecondary)
                Spacer()
                Button("Dùng mẫu") { draft.source = ScriptDraft.template }
                    .controlSize(.small)
            }
            .padding(.horizontal, PWSpace.s4)
            .padding(.vertical, PWSpace.s2)
            CodeEditor(text: $draft.source)
                .frame(minHeight: 240)
                .overlay(alignment: .top) { Divider() }
            Divider()
            ScriptDryRunPanel(target: runner?.target(), report: report, running: running, available: runner != nil, run: dryRun)
            Divider()
            HStack {
                if let error = draft.validationError {
                    Label(error, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(PWColor.warning)
                } else {
                    Text("console.log hiện ở tab Script log của flow.").font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
                }
                Spacer()
                Button("Huỷ", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Lưu") { onSave(draft.rule) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.validationError != nil)
            }
            .padding(PWSpace.s3)
        }
        .frame(width: 760, height: report == nil ? 760 : 900)
    }

    private func dryRun() {
        guard let runner, let target = runner.target() else { return }
        let rule = draft.rule
        running = true
        Task {
            let result = await runner.run(rule, target.flow)
            report = ScriptDryRunReport(original: target.flow, result: result)
            running = false
        }
    }
}

struct ScriptDryRunPanel: View {
    let target: ScriptDryRunTarget?
    let report: ScriptDryRunReport?
    let running: Bool
    let available: Bool
    let run: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s2) {
            HStack(spacing: PWSpace.s2) {
                Button(action: run) {
                    Label("Chạy thử", systemImage: "play.fill")
                }
                .disabled(target == nil || running || !available)
                if running { ProgressView().controlSize(.small) }
                Text(verbatim: target.map { "trên " + $0.label } ?? (available ? "Chọn một flow trong bảng chính để chạy thử script trên nó." : "Proxy chưa sẵn sàng để chạy thử."))
                    .font(.system(size: 11))
                    .foregroundStyle(target == nil ? PWColor.textTertiary : PWColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: PWSpace.s2) {
                        if let error = report.error {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(PWColor.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !report.changes.isEmpty {
                            Text(verbatim: report.changes.joined(separator: "  ·  "))
                                .font(.system(size: 11))
                                .foregroundStyle(PWColor.textSecondary)
                        }
                        if !report.hasChanges && report.error == nil {
                            Text("Script chạy xong, không đổi gì trên flow này.").font(.system(size: 12)).foregroundStyle(PWColor.textTertiary)
                        }
                        ForEach(report.sections) { section in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 0) {
                                    Text(verbatim: section.title + " · trước").frame(maxWidth: .infinity, alignment: .leading)
                                    Text("sau").frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(PWFont.sectionHeader)
                                .foregroundStyle(PWColor.textSecondary)
                                .padding(.horizontal, PWSpace.s2)
                                .padding(.vertical, PWSpace.s1)
                                .background(PWColor.bgSurfaceAlt)
                                ForEach(section.rows) { row in
                                    CompareRowView(row: row, monospaced: true)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: PWRadius.control))
                            .overlay(RoundedRectangle(cornerRadius: PWRadius.control).strokeBorder(PWColor.borderSubtle))
                        }
                        if !report.logs.isEmpty {
                            SectionLabel(text: "Log")
                            ForEach(Array(report.logs.enumerated()), id: \.offset) { _, line in
                                Text(verbatim: line)
                                    .font(PWFont.body)
                                    .foregroundStyle(ScriptLogView.isProblem(line) ? PWColor.warning : PWColor.textPrimary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(.horizontal, PWSpace.s4)
        .padding(.vertical, PWSpace.s2)
    }
}

struct ScriptLogView: View {
    let record: FlowRecord

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PWSpace.half) {
                if record.isScriptError {
                    Label(record.flow.failure ?? "Script lỗi", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(PWColor.warning)
                        .padding(.bottom, PWSpace.s2)
                }
                if record.flow.scriptLogs.isEmpty {
                    Text("Script không ghi log nào").font(.system(size: 12)).foregroundStyle(PWColor.textTertiary)
                }
                ForEach(Array(record.flow.scriptLogs.enumerated()), id: \.offset) { index, line in
                    HStack(alignment: .firstTextBaseline, spacing: PWSpace.s2) {
                        Text(verbatim: String(index + 1))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(PWColor.textTertiary)
                            .frame(width: 28, alignment: .trailing)
                        Text(verbatim: line)
                            .font(PWFont.body)
                            .foregroundStyle(ScriptLogView.isProblem(line) ? PWColor.warning : PWColor.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(PWSpace.s3)
        }
    }

    static func isProblem(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.hasPrefix("error") || lower.hasPrefix("warn") || lower.contains("exception")
    }
}
