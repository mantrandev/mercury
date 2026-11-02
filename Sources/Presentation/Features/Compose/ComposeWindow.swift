import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ComposeTab: String, CaseIterable, Identifiable {
    case headers
    case body

    var id: String { rawValue }
}

public struct ComposeWindow: View {
    public static let windowID = "compose"
    @Bindable var compose: ComposeModel
    @State private var tab = ComposeTab.headers

    public init(compose: ComposeModel) {
        self.compose = compose
    }

    public var body: some View {
        HStack(spacing: 0) {
            ComposeHistoryList(compose: compose)
                .frame(width: 230)
            Divider()
            VStack(spacing: 0) {
                ComposeRequestBar(compose: compose)
                Divider()
                if let error = compose.error {
                    InlineBanner(symbol: "exclamationmark.triangle.fill", text: Text(verbatim: error), foreground: PWColor.error, background: PWColor.errorTint) { EmptyView() }
                    Divider()
                } else if let note = compose.note {
                    InlineBanner(symbol: "info.circle.fill", text: Text(verbatim: note), foreground: PWColor.info, background: PWColor.infoTint) { EmptyView() }
                    Divider()
                }
                HStack(spacing: PWSpace.s1) {
                    ForEach(ComposeTab.allCases) { item in
                        TabButton(title: title(item), selected: tab == item) { tab = item }
                    }
                    Spacer()
                }
                .padding(.horizontal, PWSpace.s3)
                .frame(height: PWMetrics.tabBarHeight + 8)
                Divider()
                switch tab {
                case .headers: ComposeHeaderEditor(headers: $compose.draft.headers)
                case .body: ComposeBodyEditor(draft: $compose.draft, error: $compose.error)
                }
                Divider()
                ComposeFooter(compose: compose)
            }
            .background(PWColor.bgSurface)
        }
        .frame(minWidth: 820, minHeight: 520)
    }

    private func title(_ item: ComposeTab) -> String {
        switch item {
        case .headers:
            let count = compose.draft.headers.filter(\.isEnabled).count
            return count == 0 ? "Header" : "Header (\(count))"
        case .body:
            return compose.draft.bodyMode == .file ? "Body · file" : (compose.draft.bodyText.isEmpty ? "Body" : "Body · " + ByteFormat.string(compose.draft.bodyText.utf8.count))
        }
    }
}

struct ComposeRequestBar: View {
    @Bindable var compose: ComposeModel

    var body: some View {
        HStack(spacing: PWSpace.s2) {
            Menu {
                ForEach(ComposeDraft.methods, id: \.self) { method in
                    Button(method) { compose.draft.method = method }
                }
            } label: {
                Text(verbatim: compose.draft.method)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(nsColor: PWSemantic.methodColor(compose.draft.method)))
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            TextField("https://api.example.com/v1/items", text: $compose.draft.url)
                .textFieldStyle(.roundedBorder)
                .font(PWFont.urlBar)
                .onSubmit(send)
            Button(action: send) {
                HStack(spacing: PWSpace.s1) {
                    if compose.isSending {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "paperplane.fill")
                    }
                    Text("Gửi")
                }
                .frame(minWidth: 56)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: [.command])
            .help("Gửi qua proxy ⌘↩")
        }
        .padding(.horizontal, PWSpace.s3)
        .frame(height: PWMetrics.toolbarHeight)
    }

    private func send() {
        Task { await compose.send() }
    }
}

struct ComposeHeaderEditor: View {
    @Binding var headers: [ComposeHeader]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: PWSpace.s2) {
                    Color.clear.frame(width: 18)
                    Text("Tên").frame(width: 220, alignment: .leading)
                    Text("Giá trị").frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: 18)
                }
                .font(PWFont.sectionHeader)
                .foregroundStyle(PWColor.textTertiary)
                .padding(.vertical, PWSpace.s1)
                ForEach($headers) { $header in
                    HStack(spacing: PWSpace.s2) {
                        Toggle("", isOn: $header.isEnabled)
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .frame(width: 18)
                        TextField("Header", text: $header.name)
                            .textFieldStyle(.plain)
                            .font(PWFont.headerKey)
                            .frame(width: 220)
                        TextField("Giá trị", text: $header.value)
                            .textFieldStyle(.plain)
                            .font(PWFont.headerValue)
                        Button {
                            headers.removeAll { $0.id == header.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(PWColor.textTertiary)
                        .help("Xoá header")
                        .accessibilityLabel(Text("Xoá header"))
                        .frame(width: 18)
                    }
                    .opacity(header.isEnabled ? 1 : 0.5)
                    .padding(.vertical, 5)
                    Divider()
                }
                HStack {
                    Button {
                        headers.append(ComposeHeader(name: "", value: ""))
                    } label: {
                        Label("Thêm header", systemImage: "plus")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PWColor.accentText)
                    Spacer()
                    Text("Host và Content-Length do hệ thống tự điền.")
                        .font(.system(size: 11))
                        .foregroundStyle(PWColor.textTertiary)
                }
                .padding(.vertical, PWSpace.s2)
            }
            .padding(.horizontal, PWSpace.s3)
        }
        .frame(maxHeight: .infinity)
    }
}

struct ComposeBodyEditor: View {
    @Binding var draft: ComposeDraft
    @Binding var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PWSpace.s2) {
                Picker("", selection: $draft.bodyMode) {
                    ForEach(ComposeBodyMode.allCases) { mode in
                        Text(verbatim: mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if draft.bodyMode == .json {
                    Button("Format") {
                        do {
                            try draft.formatJSON()
                            error = nil
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, PWSpace.s3)
            .padding(.vertical, PWSpace.s2)
            if draft.bodyMode == .file {
                fileChooser
            } else {
                TextEditor(text: $draft.bodyText)
                    .font(PWFont.body)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, PWSpace.s2)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var fileChooser: some View {
        VStack(spacing: PWSpace.s3) {
            Image(systemName: "doc")
                .font(.system(size: 28))
                .foregroundStyle(PWColor.textTertiary)
            if let file = draft.bodyFile {
                Text(verbatim: file.lastPathComponent).font(PWFont.headerValue)
                Text(verbatim: fileSize(file)).font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
            } else {
                Text("Chưa chọn file").foregroundStyle(PWColor.textSecondary)
            }
            Button(draft.bodyFile == nil ? "Chọn file…" : "Đổi file…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url { draft.bodyFile = url }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func fileSize(_ url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteFormat.string(size)
    }
}

struct ComposeFooter: View {
    @Bindable var compose: ComposeModel

    var body: some View {
        HStack(spacing: PWSpace.s2) {
            Text("Timeout").foregroundStyle(PWColor.textSecondary)
            TextField("", value: $compose.draft.timeout, format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 52)
                .multilineTextAlignment(.trailing)
            Stepper("", value: $compose.draft.timeout, in: 1...600, step: 5)
                .labelsHidden()
            Text("s").foregroundStyle(PWColor.textSecondary)
            Spacer()
            if let outcome = compose.lastOutcome {
                ComposeOutcomeView(outcome: outcome, large: true)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, PWSpace.s3)
        .frame(height: 40)
    }
}

struct ComposeOutcomeView: View {
    let outcome: ComposeOutcome
    var large = false

    var body: some View {
        switch outcome {
        case .sending:
            HStack(spacing: PWSpace.s1) {
                ProgressView().controlSize(.mini)
                Text("Đang gửi")
            }
            .font(.system(size: 11))
            .foregroundStyle(PWColor.textSecondary)
        case .response(let status, let bytes, let milliseconds):
            HStack(spacing: PWSpace.s2) {
                Badge(text: large ? String(status) + " " + HTTPStatusText.phrase(for: status) : String(status), symbol: nil, style: PWSemantic.statusStyle(status), large: large, minWidth: large ? nil : 36)
                if large {
                    Text(verbatim: DurationFormat.string(milliseconds: milliseconds) + " · " + ByteFormat.string(bytes))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(PWColor.textSecondary)
                }
            }
        case .failed(let message):
            HStack(spacing: PWSpace.s1) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(PWColor.error)
                Text(verbatim: large ? message : "Lỗi").lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 11))
            .foregroundStyle(PWColor.textSecondary)
            .help(message)
        }
    }
}

struct ComposeHistoryList: View {
    @Bindable var compose: ComposeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Lịch sử phiên").font(PWFont.sectionHeader).foregroundStyle(PWColor.textTertiary)
                Spacer()
                Button {
                    compose.newDraft()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(.plain)
                .foregroundStyle(PWColor.accentText)
                .help("Soạn mới ⌘N")
                .accessibilityLabel(Text("Soạn request mới"))
            }
            .padding(.horizontal, PWSpace.s3)
            .frame(height: PWMetrics.toolbarHeight)
            if compose.history.isEmpty {
                Text("Chưa gửi request nào. Request gửi từ đây và ⌘R sẽ hiện ở đây.")
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.textTertiary)
                    .padding(PWSpace.s3)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(compose.history) { entry in
                            ComposeHistoryRow(entry: entry, selected: compose.activeEntry == entry.id) {
                                compose.restore(entry)
                            }
                        }
                    }
                    .padding(.horizontal, PWSpace.s2)
                }
            }
        }
        .background(PWColor.bgSidebar)
    }
}

struct ComposeHistoryRow: View {
    let entry: ComposeHistoryEntry
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: PWSpace.s1) {
                    MethodBadge(method: entry.draft.method)
                    Spacer(minLength: 0)
                    ComposeOutcomeView(outcome: entry.outcome)
                }
                Text(verbatim: hostAndPath)
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(entry.date, format: .dateTime.hour().minute().second())
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(PWColor.textTertiary)
            }
            .padding(.horizontal, PWSpace.s2)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: PWRadius.control).fill(selected ? PWColor.accentTint : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var hostAndPath: String {
        let title = entry.draft.title
        return String(title.drop { $0 != " " }.dropFirst())
    }
}
