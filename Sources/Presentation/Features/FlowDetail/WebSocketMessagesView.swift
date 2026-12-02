import Domain
import SwiftUI

public enum WebSocketDirectionFilter: String, CaseIterable, Sendable {
    case all, sent, received
}

public enum WebSocketFilter {
    public static let displayLimit = 2000

    public static func apply(_ messages: [WebSocketMessage], text: String, direction: WebSocketDirectionFilter) -> [WebSocketMessage] {
        let needle = text.trimmingCharacters(in: .whitespaces).lowercased()
        return messages.filter { message in
            switch direction {
            case .sent where message.direction != .clientToServer: return false
            case .received where message.direction != .serverToClient: return false
            default: break
            }
            guard !needle.isEmpty else { return true }
            return preview(message, limit: Int.max).lowercased().contains(needle) || message.opcode.rawValue.contains(needle)
        }
    }

    public static func preview(_ message: WebSocketMessage, limit: Int = 120) -> String {
        if message.opcode == .binary || String(data: message.payload, encoding: .utf8) == nil {
            return message.payload.prefix(min(limit, 48)).map { String(format: "%02x", $0) }.joined(separator: " ")
        }
        let text = String(decoding: message.payload, as: UTF8.self)
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}

struct WebSocketMessagesView: View {
    let messages: [WebSocketMessage]
    @State private var filterText = ""
    @State private var direction: WebSocketDirectionFilter = .all
    @State private var selected: UUID?

    var body: some View {
        let filtered = WebSocketFilter.apply(messages, text: filterText, direction: direction)
        let shown = Array(filtered.suffix(WebSocketFilter.displayLimit))
        VStack(spacing: 0) {
            HStack(spacing: PWSpace.s2) {
                TextField("Lọc message", text: $filterText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                Picker("", selection: $direction) {
                    Text("Tất cả").tag(WebSocketDirectionFilter.all)
                    Text("↑ Gửi").tag(WebSocketDirectionFilter.sent)
                    Text("↓ Nhận").tag(WebSocketDirectionFilter.received)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                Text(verbatim: filtered.count == messages.count ? String(messages.count) + " message" : String(filtered.count) + " / " + String(messages.count))
                    .font(PWFont.statusBar)
                    .foregroundStyle(PWColor.textTertiary)
            }
            .padding(.horizontal, PWSpace.s3)
            .padding(.vertical, PWSpace.s2)
            Divider()
            if messages.isEmpty {
                EmptyPaneText(text: "Chưa có message nào")
            } else {
                VerticalSplit(topMin: 80, bottomMin: 80, topFraction: 0.55) {
                    List(shown, selection: $selected) { message in
                        WebSocketMessageRow(message: message)
                            .listRowInsets(EdgeInsets(top: 1, leading: PWSpace.s2, bottom: 1, trailing: PWSpace.s2))
                    }
                    .listStyle(.plain)
                    .environment(\.defaultMinListRowHeight, 20)
                    .overlay(alignment: .bottom) {
                        if filtered.count > shown.count {
                            Text(verbatim: "Chỉ hiện " + String(shown.count) + " message mới nhất")
                                .font(.system(size: 11))
                                .foregroundStyle(PWColor.textTertiary)
                                .padding(PWSpace.s1)
                                .background(PWColor.bgWindow)
                        }
                    }
                } bottom: {
                    if let message = messages.first(where: { $0.id == selected }) {
                        WebSocketMessageDetail(message: message)
                    } else {
                        EmptyPaneText(text: "Chọn một message để xem toàn văn")
                    }
                }
            }
        }
    }
}

struct WebSocketMessageRow: View {
    let message: WebSocketMessage

    var body: some View {
        HStack(spacing: PWSpace.s2) {
            Image(systemName: message.direction == .clientToServer ? "arrow.up" : "arrow.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(message.direction == .clientToServer ? PWColor.accentText : PWColor.success)
                .frame(width: 12)
                .help(message.direction == .clientToServer ? "Client → server" : "Server → client")
            Text(verbatim: message.opcode.rawValue)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(PWColor.textSecondary)
                .frame(width: 44, alignment: .leading)
            Text(verbatim: WebSocketFilter.timeFormatter.string(from: message.timestamp))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(PWColor.textTertiary)
            Text(verbatim: ByteFormat.string(message.size))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(PWColor.textTertiary)
                .frame(width: 56, alignment: .trailing)
            Text(verbatim: WebSocketFilter.preview(message))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(PWColor.textPrimary)
                .lineLimit(1)
        }
    }
}

struct WebSocketMessageDetail: View {
    let message: WebSocketMessage

    var body: some View {
        let isText = message.opcode != .binary && String(data: message.payload, encoding: .utf8) != nil
        Group {
            if isText, let json = JSONNode.parse(message.payload), json.children != nil {
                JSONTreeView(root: json)
            } else if isText {
                ScrollView {
                    Text(verbatim: String(decoding: message.payload, as: UTF8.self))
                        .font(PWFont.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(PWSpace.s3)
                }
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: PWSpace.half) {
                        ForEach(Array(BodyInspector.hexDump(message.payload).enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line).font(PWFont.body)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(PWSpace.s3)
                }
            }
        }
        .id(message.id)
    }
}
