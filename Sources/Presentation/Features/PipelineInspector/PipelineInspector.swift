import Domain
import SwiftUI

enum RailStyle {
    case none, solid, dashed, accent
}

struct Diamond: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}

struct RailSegment: View {
    let style: RailStyle

    var body: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: proxy.size.width / 2, y: 0))
                path.addLine(to: CGPoint(x: proxy.size.width / 2, y: proxy.size.height))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 2, dash: style == .dashed ? [3, 3] : []))
        }
        .opacity(style == .none ? 0 : 1)
    }

    private var color: Color {
        switch style {
        case .accent: PWColor.accentText
        case .dashed: PWColor.textTertiary
        default: PWColor.borderStrong
        }
    }
}

struct StageNode: View {
    let kind: PipelineStageKind
    let outcome: StageOutcome
    let chosen: Bool

    var body: some View {
        Group {
            switch outcome {
            case .failed:
                Image(systemName: "xmark.octagon.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.error)
                    .background(Circle().fill(PWColor.bgSurface).padding(1))
            case .skipped:
                if PWSemantic.isDecision(kind) {
                    Diamond().stroke(PWColor.textTertiary, lineWidth: 1.5).padding(0.75).frame(width: 11, height: 11)
                } else {
                    Circle().strokeBorder(PWColor.textTertiary, lineWidth: 1.5).frame(width: 10, height: 10)
                }
            case .passed:
                if PWSemantic.isDecision(kind) {
                    Diamond().fill(PWColor.accentText).frame(width: 12, height: 12)
                } else {
                    Circle().fill(chosen ? PWColor.accentText : PWColor.textSecondary).frame(width: 10, height: 10)
                }
            }
        }
        .frame(width: 14, height: 14)
        .background(Circle().fill(PWColor.bgSurface).frame(width: 8, height: 8).opacity(outcome == .skipped ? 1 : 0))
    }
}

struct StepLayout {
    var outcome: StageOutcome
    var top: RailStyle
    var bottom: RailStyle
    var chosen: Bool
    var branch: Bool
}

struct PipelineStepRow: View {
    let stage: PipelineStage
    let flow: Flow
    let layout: StepLayout

    var body: some View {
        let skipped = layout.outcome == .skipped
        let failed = layout.outcome == .failed
        HStack(alignment: .top, spacing: PWSpace.s2) {
            rail.frame(width: 24)
            VStack(alignment: .leading, spacing: PWSpace.half) {
                HStack(spacing: PWSpace.s2) {
                    Text(verbatim: PWSemantic.stageName(stage.kind))
                        .font(PWFont.stepName)
                        .foregroundStyle(skipped ? PWColor.textTertiary : PWColor.textPrimary)
                    if let chip = PWSemantic.decisionChip(stage, flow: flow) {
                        Text(verbatim: chip.text)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(chip.foreground)
                            .padding(.horizontal, PWSpace.s2)
                            .frame(height: 18)
                            .background(RoundedRectangle(cornerRadius: PWRadius.badge).fill(chip.background))
                    }
                    Spacer(minLength: PWSpace.s1)
                    if skipped {
                        Text(verbatim: "Bỏ qua").font(PWFont.stepDetail).foregroundStyle(PWColor.textTertiary)
                    } else if let duration = stage.duration {
                        Text(verbatim: DurationFormat.string(duration))
                            .font(PWFont.stepDuration)
                            .foregroundStyle(PWColor.textSecondary)
                    }
                }
                Text(verbatim: stage.kind.rawValue)
                    .font(PWFont.stepHandler)
                    .foregroundStyle(PWColor.textTertiary)
                if let detail = PWSemantic.stageDetail(stage, client: flow.client) {
                    Text(verbatim: detail)
                        .font(PWFont.stepDetail)
                        .foregroundStyle(failed ? PWColor.error : (skipped ? PWColor.textTertiary : PWColor.textSecondary))
                        .lineLimit(2)
                        .help(stage.detail ?? detail)
                }
            }
            .padding(.vertical, PWSpace.s1)
            .padding(.bottom, PWSpace.s1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var rail: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                RailSegment(style: layout.top).frame(width: 14, height: 6)
                if layout.branch {
                    RailSegment(style: layout.top).frame(width: 14, height: 14)
                } else {
                    StageNode(kind: stage.kind, outcome: layout.outcome, chosen: layout.chosen)
                }
                RailSegment(style: layout.bottom).frame(width: 14).frame(maxHeight: .infinity)
            }
            if layout.branch {
                Path { path in
                    path.move(to: CGPoint(x: 8, y: 13))
                    path.addLine(to: CGPoint(x: 14, y: 13))
                }
                .stroke(PWColor.textTertiary, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                StageNode(kind: stage.kind, outcome: .skipped, chosen: false)
                    .offset(x: 12, y: 6)
            }
        }
    }
}

struct PipelineInspector: View {
    let record: FlowRecord?
    var connection: ConnectionSummary?

    var body: some View {
        Group {
            if let record {
                content(record)
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: .top)
        .background(PWColor.bgSurface)
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: PWSpace.s3) {
            SectionLabel(text: "Pipeline")
            Text(verbatim: "Chọn một flow để xem nó đi qua những bước nào.")
                .font(PWFont.summary)
                .foregroundStyle(PWColor.textSecondary)
            Spacer()
        }
        .padding(.horizontal, PWSpace.s4)
        .padding(.top, PWMetrics.toolbarHeight + PWSpace.s3)
    }

    private func content(_ record: FlowRecord) -> some View {
        let stages = PWSemantic.displayStages(record.flow)
        let layouts = Self.layouts(for: stages)
        let connectionIndices = stages.indices.filter { PWSemantic.isConnectionScope(stages[$0].kind) }
        let flowStages = stages.indices.filter { !PWSemantic.isConnectionScope(stages[$0].kind) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: PWSpace.s2) {
                    SectionLabel(text: "Pipeline")
                    summary(record)
                        .font(PWFont.summary)
                        .foregroundStyle(PWColor.textPrimary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, PWSpace.s4)
                .padding(.bottom, PWSpace.s4)
                .padding(.top, PWMetrics.toolbarHeight + PWSpace.s3)
                if !record.annotation.isEmpty {
                    annotationBlock(record.annotation)
                }
                PWDivider()
                connectionSection(record: record, indices: connectionIndices, stages: stages, layouts: layouts)
                PWDivider()
                section(title: "Flow #" + String(record.number), indices: flowStages, stages: stages, layouts: layouts, flow: record.flow)
                PWDivider()
                HStack {
                    Text(verbatim: "Tổng " + (record.isCompleted ? DurationFormat.string(record.flow.duration) : "đang chạy"))
                        .font(PWFont.stepDuration)
                        .foregroundStyle(PWColor.textSecondary)
                    Spacer()
                    Text(verbatim: String(record.flow.stages.count) + " bước")
                        .font(PWFont.stepDuration)
                        .foregroundStyle(PWColor.textTertiary)
                }
                .padding(.horizontal, PWSpace.s4)
                .padding(.vertical, PWSpace.s3)
            }
        }
    }

    private func annotationBlock(_ annotation: FlowAnnotation) -> some View {
        VStack(alignment: .leading, spacing: PWSpace.s1) {
            HStack(spacing: PWSpace.s2) {
                if annotation.pinned {
                    Label("Đã ghim", systemImage: "pin.fill").foregroundStyle(PWColor.accentText)
                }
                if let mark = annotation.mark {
                    HStack(spacing: PWSpace.s1) {
                        Circle().fill(Color(nsColor: SessionFiles.markColor(mark))).frame(width: 8, height: 8)
                        Text(verbatim: mark.title)
                    }
                    .foregroundStyle(PWColor.textSecondary)
                }
            }
            .font(.system(size: 11))
            if let comment = annotation.comment {
                Text(verbatim: comment)
                    .font(.system(size: 12))
                    .foregroundStyle(PWColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, PWSpace.s4)
        .padding(.bottom, PWSpace.s3)
    }

    private func connectionSection(record: FlowRecord, indices: [Int], stages: [PipelineStage], layouts: [StepLayout]) -> some View {
        let name = "c-" + record.flow.connectionID.uuidString.prefix(4).lowercased()
        let shared = connection.map { $0.flowCount > 1 } ?? false
        let reused = connection.map { $0.firstNumber != record.number } ?? false
        let isHTTP2 = record.httpProtocol == .h2
        let title = "Kết nối " + name + (isHTTP2 ? " · HTTP/2" : "") + (shared ? " · dùng chung " + String(connection?.flowCount ?? 0) + (isHTTP2 ? " stream" : " flow") : "")
        return VStack(alignment: .leading, spacing: 0) {
            if isHTTP2 {
                Label {
                    Text(verbatim: PWSemantic.streamText(position: connection?.position ?? 1, connection: name, firstNumber: reused ? connection?.firstNumber : nil))
                } icon: {
                    Image(systemName: "arrow.left.arrow.right.square")
                }
                .font(PWFont.stepDetail)
                .foregroundStyle(PWColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PWSpace.s4)
                .padding(.top, PWSpace.s3)
            } else if reused {
                Label {
                    Text(verbatim: "Dùng lại kết nối " + name + " của flow #" + String(connection?.firstNumber ?? 0) + ", không bắt tay lại. Thời gian phần này không cộng vào flow.")
                } icon: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .font(PWFont.stepDetail)
                .foregroundStyle(PWColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PWSpace.s4)
                .padding(.top, PWSpace.s3)
            }
            section(title: title, indices: indices, stages: stages, layouts: layouts, flow: record.flow)
                .opacity(reused ? 0.55 : 1)
        }
    }

    private func section(title: String, indices: [Int], stages: [PipelineStage], layouts: [StepLayout], flow: Flow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: title)
                .padding(.bottom, PWSpace.s2)
            if indices.isEmpty {
                Text(verbatim: "Chưa có trace cho phần này")
                    .italic()
                    .font(PWFont.stepDetail)
                    .foregroundStyle(PWColor.textTertiary)
            }
            ForEach(Array(indices.enumerated()), id: \.element) { position, index in
                PipelineStepRow(stage: stages[index], flow: flow, layout: Self.trimmed(layouts[index], first: position == 0, last: position == indices.count - 1))
            }
        }
        .padding(.horizontal, PWSpace.s4)
        .padding(.vertical, PWSpace.s3)
    }

    static func trimmed(_ layout: StepLayout, first: Bool, last: Bool) -> StepLayout {
        var result = layout
        if first { result.top = .none }
        if last { result.bottom = .none }
        return result
    }

    static func layouts(for stages: [PipelineStage]) -> [StepLayout] {
        let outcomes = stages.map(PWSemantic.displayOutcome)
        let scopes = stages.map { PWSemantic.isConnectionScope($0.kind) }
        let decision = stages.indices.first { stages[$0].kind == .sslDecision && outcomes[$0] == .passed }
        let chosen = decision.flatMap { d in stages.indices.first { $0 > d && outcomes[$0] == .passed } }
        func hasLaterInSection(_ index: Int) -> Bool {
            stages.indices.contains { $0 > index && scopes[$0] == scopes[index] && outcomes[$0] != .skipped }
        }
        func branch(_ index: Int) -> Bool {
            outcomes[index] == .skipped && hasLaterInSection(index)
        }
        func segment(_ upper: Int, _ lower: Int) -> RailStyle {
            if outcomes[upper] == .failed { return .dashed }
            if outcomes[lower] == .skipped && !branch(lower) { return .dashed }
            if outcomes[upper] == .skipped && !branch(upper) { return .dashed }
            if let decision, let chosen, upper >= decision, lower <= chosen { return .accent }
            return .solid
        }
        return stages.indices.map { index in
            StepLayout(
                outcome: outcomes[index],
                top: index == 0 ? .none : segment(index - 1, index),
                bottom: index == stages.count - 1 ? .none : segment(index, index + 1),
                chosen: index == chosen,
                branch: branch(index)
            )
        }
    }

    private func summary(_ record: FlowRecord) -> Text {
        var text = Text(verbatim: PWSemantic.reasonSummary(record.flow))
        if !record.isConnect {
            text = text + Text(verbatim: " Giao thức ") + Text(verbatim: record.flow.request.httpVersion).bold() + Text(verbatim: ".")
        }
        if let response = record.flow.response, !record.isConnect {
            text = text + Text(verbatim: " Server trả ") + Text(verbatim: String(response.statusCode)).bold() + Text(verbatim: " sau " + DurationFormat.string(milliseconds: record.flow.durationMilliseconds) + ".")
        } else if let failure = PWSemantic.failureText(record.flow), !PWSemantic.isProxyStopped(record.flow) {
            text = text + Text(verbatim: " ") + Text(verbatim: failure).foregroundStyle(PWColor.error)
        } else if !record.isCompleted {
            text = text + Text(verbatim: record.isTunnel ? " Tunnel đang mở." : " Đang chờ response.")
        }
        return text
    }
}

struct PWDivider: View {
    var body: some View {
        Rectangle().fill(PWColor.borderSubtle).frame(height: 1)
    }
}
