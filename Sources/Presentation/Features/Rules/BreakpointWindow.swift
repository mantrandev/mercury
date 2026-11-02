import Domain
import SwiftUI

public struct BreakpointWindow: View {
    public static let windowID = "breakpoint"
    let model: WorkspaceModel

    public init(model: WorkspaceModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            if let hit = model.activeHit {
                BreakpointHitEditor(hit: hit, queued: model.breakpointQueue.count - 1, deadline: model.hitDeadline(hit.id)) { decision in
                    Task { await model.resolveBreakpoint(hit.id, decision) }
                }
                .id(hit.id)
            } else {
                ContentUnavailableView("Không có request nào đang dừng", systemImage: "pause.circle", description: Text("Thêm breakpoint trong cửa sổ Rules (⌥⌘R). Khi có request khớp, nó dừng ở đây để bạn sửa."))
            }
        }
        .frame(minWidth: 640, minHeight: 520)
    }
}

struct BreakpointHitEditor: View {
    let hit: BreakpointHit
    let queued: Int
    let deadline: Date?
    let onDecision: (BreakpointDecision) -> Void
    @State private var draft: BreakpointEditDraft

    init(hit: BreakpointHit, queued: Int, deadline: Date?, onDecision: @escaping (BreakpointDecision) -> Void) {
        self.hit = hit
        self.queued = queued
        self.deadline = deadline
        self.onDecision = onDecision
        _draft = State(initialValue: BreakpointEditDraft(hit: hit))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PWSpace.s3) {
                Badge(text: hit.phase == .request ? "Request" : "Response", symbol: "pause.circle.fill", style: BadgeStyle(foreground: PWNSColor.warning, background: PWNSColor.warningTint), large: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: hit.ruleName).font(.system(size: 13, weight: .medium))
                    Text(verbatim: hit.request.method + " " + hit.request.url.absoluteString)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(PWColor.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if queued > 0 {
                    Text(verbatim: "Còn " + String(queued) + " đang chờ")
                        .font(.system(size: 11))
                        .foregroundStyle(PWColor.textSecondary)
                }
                if let deadline {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = max(0, Int(deadline.timeIntervalSince(context.date)))
                        Label(String(format: "%d:%02d", left / 60, left % 60), systemImage: "timer")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(left < 30 ? PWColor.warning : PWColor.textSecondary)
                            .help("Hết giờ thì request đi tiếp không sửa")
                    }
                }
            }
            .padding(PWSpace.s4)
            Divider()
            Form {
                if hit.phase == .request {
                    TextField("Method", text: $draft.method).font(PWFont.headerValue)
                    TextField("URL", text: $draft.url).font(PWFont.headerValue)
                } else {
                    TextField("Status", text: $draft.statusCode).font(PWFont.headerValue)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Header, mỗi dòng một cặp Tên: Giá trị").font(.system(size: 12)).foregroundStyle(PWColor.textSecondary)
                    TextEditor(text: $draft.headersText).font(PWFont.headerValue).frame(minHeight: 100)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Body").font(.system(size: 12)).foregroundStyle(PWColor.textSecondary)
                    if draft.bodyIsBinary {
                        Text("Body nhị phân, giữ nguyên.").font(.system(size: 12)).foregroundStyle(PWColor.textTertiary)
                    } else {
                        TextEditor(text: $draft.bodyText).font(PWFont.body).frame(minHeight: 140)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let error = draft.validationError {
                    Label(error, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(PWColor.warning)
                }
                Spacer()
                Button("Huỷ request", role: .destructive) { onDecision(.abort) }
                Button("Bỏ qua sửa") { onDecision(.continueUnchanged) }
                Button("Tiếp tục") { onDecision(.resume(draft.edit)) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .tint(PWColor.iris)
                    .disabled(draft.validationError != nil)
            }
            .padding(PWSpace.s3)
        }
    }
}
