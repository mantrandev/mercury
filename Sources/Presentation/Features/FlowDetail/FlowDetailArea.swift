import Domain
import SwiftUI

enum MessageSide: String {
    case request = "Request"
    case response = "Response"
}

struct FlowDetailArea: View {
    let record: FlowRecord?
    let splitPanes: Bool
    let showPipeline: () -> Void
    var enableDecryption: (String) -> Void = { _ in }
    var enableDecryptionForApp: (String) -> Void = { _ in }
    var onCopy: (CopyKind) -> Void = { _ in }
    var readOnly = false
    var webSocketMessages: [WebSocketMessage] = []
    @State private var singleSide: MessageSide = .response
    @AppStorage("mercury.detail.paneFraction") private var paneFraction = 0.5

    var body: some View {
        if let record {
            let actions = TunnelActions(enableHost: enableDecryption, enableApp: enableDecryptionForApp, readOnly: readOnly)
            VStack(spacing: 0) {
                FlowURLBar(record: record, showPipeline: showPipeline, onCopy: onCopy)
                Divider()
                if record.isError {
                    InlineBanner(
                        symbol: "bolt.slash.fill",
                        text: Text(PWSemantic.reasonSummary(record.flow)).fontWeight(.medium) + Text(verbatim: record.flow.failure.map { " " + $0 } ?? ""),
                        foreground: PWColor.error,
                        background: PWColor.errorTint
                    ) {
                        Button("Xem đường đi", action: showPipeline)
                    }
                    Divider()
                }
                if splitPanes {
                    HorizontalSplit(minWidth: 240, fraction: $paneFraction) {
                        MessagePane(side: .request, record: record, actions: actions)
                            .frame(maxHeight: .infinity)
                    } trailing: {
                        MessagePane(side: .response, record: record, actions: actions, webSocketMessages: webSocketMessages)
                            .frame(maxHeight: .infinity)
                    }
                } else {
                    MessagePane(side: singleSide, record: record, actions: actions, webSocketMessages: webSocketMessages, sidePicker: $singleSide)
                }
            }
            .background(PWColor.bgSurface)
        } else {
            ContentUnavailableView("Chưa chọn flow", systemImage: "cursorarrow.click", description: Text("Chọn một dòng trong bảng để xem request và response."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PWColor.bgSurface)
        }
    }
}

struct TunnelActions {
    var enableHost: (String) -> Void
    var enableApp: (String) -> Void
    var readOnly = false
}

struct TunnelEmptyState: View {
    let record: FlowRecord
    let compact: Bool
    let actions: TunnelActions

    var body: some View {
        VStack(spacing: PWSpace.s3) {
            ZStack {
                Circle().fill(PWColor.bgWindow)
                Circle().strokeBorder(PWColor.borderSubtle, lineWidth: 1)
                Image(systemName: "lock.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(PWColor.textTertiary)
            }
            .frame(width: 52, height: 52)
            Text(verbatim: compact ? "Request HTTPS đã mã hoá" : "Response HTTPS đã mã hoá")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(PWColor.textPrimary)
            Text(verbatim: record.host + " không có trong SSL list. Proxy chỉ chuyển byte, không đọc được nội dung.")
                .font(.system(size: 12))
                .foregroundStyle(PWColor.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !compact && !actions.readOnly {
                Button {
                    actions.enableHost(record.host)
                } label: {
                    HStack(spacing: PWSpace.s2) {
                        Text("Bật giải mã cho domain này")
                        Text(verbatim: "⌥↩").foregroundStyle(Color.white.opacity(0.7))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(PWColor.iris)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .option)
                if let key = record.appKey, let name = record.appName {
                    Text("hoặc")
                        .font(.system(size: 11))
                        .foregroundStyle(PWColor.textTertiary)
                    Button("Bật cho mọi domain của " + name) { actions.enableApp(key) }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                        .foregroundStyle(PWColor.accentText)
                }
                Text("Áp dụng cho kết nối mới. Flow này giữ nguyên.")
                    .font(.system(size: 11))
                    .foregroundStyle(PWColor.textTertiary)
            }
        }
        .frame(maxWidth: 340)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(PWSpace.s4)
    }
}

struct FlowURLBar: View {
    let record: FlowRecord
    let showPipeline: () -> Void
    var onCopy: (CopyKind) -> Void = { _ in }

    var body: some View {
        HStack(spacing: PWSpace.s2) {
            MethodBadge(method: record.flow.request.method)
            StatusBadge(record: record, large: true)
            if !record.isConnect {
                Text(verbatim: record.httpProtocol.rawValue)
                    .font(PWFont.badge)
                    .foregroundStyle(PWColor.textSecondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: PWRadius.badge).strokeBorder(PWColor.borderStrong, lineWidth: 1))
                    .help(record.flow.request.httpVersion)
            }
            urlText
                .font(PWFont.urlBar)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(record.displayURL)
            Spacer(minLength: PWSpace.s2)
            Button(action: showPipeline) {
                HStack(spacing: PWSpace.s1) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 11))
                    Text(verbatim: PWSemantic.whyLabel(record.flow.reason)).font(.system(size: 12))
                }
                .foregroundStyle(PWColor.accentText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("i", modifiers: .command)
            .help("Xem đường đi trong Pipeline Inspector (⌘I)")
        }
        .padding(.horizontal, PWSpace.s4)
        .frame(height: PWMetrics.urlBarHeight)
        .contentShape(Rectangle())
        .contextMenu {
            if !record.isConnect {
                Button("Copy cURL") { onCopy(.curl) }
            }
            if !record.isConnect {
                Menu("Copy dưới dạng…") {
                    ForEach(CodeLanguage.allCases) { language in
                        Button(language.title) { onCopy(.code(language)) }
                    }
                }
            }
            Button("Copy URL") { onCopy(.url) }
            Button("Copy request headers") { onCopy(.requestHeaders) }
            Button("Copy response body") { onCopy(.responseBody) }
                .disabled(record.flow.response == nil)
        }
    }

    private var urlText: Text {
        var rest = Substring(record.displayURL)
        var scheme = ""
        if let range = rest.range(of: "://") {
            scheme = String(rest[..<range.upperBound])
            rest = rest[range.upperBound...]
        }
        let authorityEnd = rest.firstIndex { $0 == "/" || $0 == "?" } ?? rest.endIndex
        let authority = rest[..<authorityEnd]
        let portStart = authority.lastIndex(of: ":").flatMap { index in authority[authority.index(after: index)...].allSatisfy(\.isNumber) ? index : nil } ?? authority.endIndex
        let tail = rest[authorityEnd...]
        let queryStart = tail.firstIndex(of: "?") ?? tail.endIndex
        return Text(verbatim: scheme).foregroundStyle(PWColor.textTertiary)
            + Text(verbatim: String(authority[..<portStart])).foregroundStyle(PWColor.textPrimary).fontWeight(.medium)
            + Text(verbatim: String(authority[portStart...])).foregroundStyle(PWColor.textTertiary)
            + Text(verbatim: String(tail[..<queryStart])).foregroundStyle(PWColor.textPrimary)
            + Text(verbatim: String(tail[queryStart...])).foregroundStyle(PWColor.textTertiary)
    }
}

enum MessageTab: String, CaseIterable, Identifiable {
    case headers = "Headers"
    case query = "Query"
    case body = "Body"
    case cookie = "Cookie"
    case raw = "Raw"
    case messages = "Messages"
    case scriptLog = "Script log"

    var id: String { rawValue }
}

struct MessagePane: View {
    let side: MessageSide
    let record: FlowRecord
    let actions: TunnelActions
    var webSocketMessages: [WebSocketMessage] = []
    var sidePicker: Binding<MessageSide>?
    @State private var tab: MessageTab?

    private var showsMessages: Bool { side == .response && record.isWebSocket }

    private var tabs: [MessageTab] {
        let base: [MessageTab] = side == .request ? [.headers, .query, .body, .cookie, .raw] : [.headers, .body, .cookie, .raw]
        let withLog = side == .response && (!record.flow.scriptLogs.isEmpty || record.isScriptError) ? base + [.scriptLog] : base
        return showsMessages ? [.messages] + withLog : withLog
    }

    private var currentTab: MessageTab {
        if let tab, tabs.contains(tab) { return tab }
        return showsMessages ? .messages : .headers
    }

    private var headers: [HTTPHeader]? {
        side == .request ? record.flow.request.headers : record.flow.response?.headers
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PWSpace.s3) {
                if let sidePicker {
                    Picker("", selection: sidePicker) {
                        Text("Request").tag(MessageSide.request)
                        Text("Response").tag(MessageSide.response)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                } else {
                    Text(verbatim: side.rawValue)
                        .font(PWFont.tabTitle)
                        .foregroundStyle(PWColor.textSecondary)
                }
                ForEach(tabs) { item in
                    TabButton(title: item.rawValue, selected: currentTab == item) { tab = item }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, PWSpace.s4)
            .frame(height: PWMetrics.tabBarHeight)
            .background(PWColor.bgWindow)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(PWColor.bgSurface)
    }

    @ViewBuilder
    private var content: some View {
        if currentTab == .scriptLog {
            ScriptLogView(record: record)
        } else if record.isTunnel && side == .response {
            TunnelEmptyState(record: record, compact: false, actions: actions)
        } else if record.isTunnel && currentTab == .body {
            TunnelEmptyState(record: record, compact: true, actions: actions)
        } else if side == .response && record.flow.response == nil {
            EmptyPaneText(text: record.isCompleted ? "Không có response" : "Đang chờ response")
        } else {
            switch currentTab {
            case .messages:
                WebSocketMessagesView(messages: webSocketMessages)
            case .scriptLog:
                ScriptLogView(record: record)
            case .headers:
                HeaderGrid(rows: (headers ?? []).enumerated().map { KeyValue(id: $0.offset, key: $0.element.name, value: $0.element.value) }, emptyText: "Không có header")
            case .query:
                HeaderGrid(rows: MessageParsing.queryItems(of: record.flow.request.url), emptyText: "Không có query")
            case .cookie:
                if side == .request {
                    HeaderGrid(rows: MessageParsing.requestCookies(headers ?? []), emptyText: "Không có cookie")
                } else {
                    let cookies = MessageParsing.responseCookies(headers ?? [])
                    HeaderGrid(
                        rows: cookies.map { KeyValue(id: $0.id, key: $0.name, value: ([$0.value] + $0.attributes).joined(separator: "; ")) },
                        emptyText: "Không có Set-Cookie"
                    )
                }
            case .body:
                BodyView(
                    data: side == .request ? record.requestBody : record.responseBody,
                    totalBytes: side == .request ? record.flow.requestBodyBytes : record.flow.responseBodyBytes,
                    headers: headers ?? [],
                    truncated: record.flow.bodyTruncated
                )
                .id("\(record.id)-\(side.rawValue)")
            case .raw:
                ScrollView([.vertical, .horizontal]) {
                    Text((side == .request ? MessageParsing.rawRequest(record.fullFlow) : MessageParsing.rawResponse(record.fullFlow)) ?? "")
                        .font(PWFont.body)
                        .foregroundStyle(PWColor.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(PWSpace.s4)
                }
            }
        }
    }
}

struct TabButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(PWFont.tab)
                .foregroundStyle(selected ? PWColor.textPrimary : PWColor.textTertiary)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if selected {
                        Rectangle().fill(PWColor.accentFill).frame(height: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct EmptyPaneText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(PWColor.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct HeaderGrid: View {
    let rows: [KeyValue]
    let emptyText: String

    var body: some View {
        if rows.isEmpty {
            EmptyPaneText(text: emptyText)
        } else {
            ScrollView {
                Grid(alignment: .topLeading, horizontalSpacing: PWSpace.s3, verticalSpacing: 2) {
                    ForEach(rows) { row in
                        GridRow {
                            Text(verbatim: row.key)
                                .font(PWFont.headerKey)
                                .foregroundStyle(PWColor.textTertiary)
                                .frame(minWidth: 140, alignment: .leading)
                                .textSelection(.enabled)
                            Text(verbatim: row.value)
                                .font(PWFont.headerValue)
                                .foregroundStyle(PWColor.textPrimary)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .help(row.value)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .padding(.horizontal, PWSpace.s4)
                .padding(.vertical, PWSpace.s2)
            }
        }
    }
}
