import SwiftUI

public struct CompareWindow: View {
    public static let windowID = "compare"
    @Bindable var compare: CompareModel

    public init(compare: CompareModel) {
        self.compare = compare
    }

    public var body: some View {
        Group {
            if let comparison = compare.comparison {
                CompareContent(comparison: comparison, compare: compare)
            } else {
                ContentUnavailableView("Chưa chọn flow", systemImage: "rectangle.split.2x1", description: Text("Chọn 2 dòng trong bảng, chuột phải và chọn So sánh."))
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(PWColor.bgSurface)
    }
}

struct CompareContent: View {
    let comparison: FlowComparison
    @Bindable var compare: CompareModel
    @State private var largeBodyRows: [DiffRow] = []

    private var isLarge: Bool { comparison.bodyBytes(compare.side) > Self.inlineDiffBytes }

    var body: some View {
        let bodyRows = isLarge ? largeBodyRows : comparison.body(compare.side)
        let start = comparison.startLine(compare.side)
        let headers = comparison.headers(compare.side, ignoreVolatile: compare.ignoreVolatile)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                CompareFlowHeader(record: comparison.left)
                Divider()
                CompareFlowHeader(record: comparison.right)
            }
            .frame(height: 56)
            Divider()
            HStack(spacing: PWSpace.s3) {
                Picker("", selection: $compare.side) {
                    Text("Request").tag(DiffSide.request)
                    Text("Response").tag(DiffSide.response)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Toggle("Bỏ qua header đổi theo thời gian", isOn: $compare.ignoreVolatile)
                    .toggleStyle(.checkbox)
                    .help("Date, X-Request-Id, Age, CF-Ray, traceparent…")
                Spacer()
                Text(verbatim: summary(start: start, headers: headers.rows, bodyRows: bodyRows))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(PWColor.textSecondary)
                Button {
                    compare.swap()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .help("Đổi bên")
                .accessibilityLabel(Text("Đổi bên"))
            }
            .padding(.horizontal, PWSpace.s3)
            .frame(height: 40)
            Divider()
            ScrollView {
                if bodyRows.count > Self.lazyRowThreshold {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        sections(start: start, headers: headers, bodyRows: bodyRows)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        sections(start: start, headers: headers, bodyRows: bodyRows)
                    }
                }
            }
        }
        .task(id: TaskKey(left: comparison.left.id, right: comparison.right.id, side: compare.side)) {
            let comparison = comparison
            let side = compare.side
            guard comparison.bodyBytes(side) > Self.inlineDiffBytes else { return }
            largeBodyRows = []
            largeBodyRows = await Task.detached { comparison.body(side) }.value
        }
    }

    static let inlineDiffBytes = 256 * 1024
    static let lazyRowThreshold = 1500

    @ViewBuilder
    private func sections(start: DiffRow, headers: (rows: [DiffRow], hidden: Int), bodyRows: [DiffRow]) -> some View {
        Section {
            CompareRowView(row: start, monospaced: true)
        } header: {
            CompareSectionHeader(title: compare.side == .request ? "Request line" : "Status line")
        }
        Section {
            if headers.rows.isEmpty {
                CompareEmptyRow(text: "Không có header")
            }
            ForEach(headers.rows) { row in
                CompareRowView(row: row, monospaced: true)
            }
        } header: {
            CompareSectionHeader(title: "Header", detail: headers.hidden > 0 ? "ẩn " + String(headers.hidden) + " header đổi theo thời gian" : nil)
        }
        Section {
            if bodyRows.isEmpty {
                CompareEmptyRow(text: "Không có body")
            }
            ForEach(bodyRows) { row in
                CompareRowView(row: row, monospaced: true)
            }
        } header: {
            CompareSectionHeader(title: "Body", detail: "JSON được format và sắp key trước khi so")
        }
    }

    private struct TaskKey: Hashable {
        let left: UUID
        let right: UUID
        let side: DiffSide
    }

    private func summary(start: DiffRow, headers: [DiffRow], bodyRows: [DiffRow]) -> String {
        let headerChanges = headers.filter { $0.kind != .same }.count
        let bodyChanges = bodyRows.filter { $0.kind != .same }.count
        if start.kind == .same && headerChanges == 0 && bodyChanges == 0 { return "Giống nhau" }
        return String(headerChanges) + " header khác · " + String(bodyChanges) + " dòng body khác"
    }
}

struct CompareFlowHeader: View {
    let record: FlowRecord

    var body: some View {
        VStack(alignment: .leading, spacing: PWSpace.s1) {
            HStack(spacing: PWSpace.s2) {
                Text(verbatim: "#" + String(record.number))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(PWColor.textTertiary)
                MethodBadge(method: record.flow.request.method)
                StatusBadge(record: record)
                Text(verbatim: DurationFormat.string(milliseconds: record.flow.durationMilliseconds) + " · " + ByteFormat.string(record.flow.responseBodyBytes))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(PWColor.textSecondary)
            }
            Text(verbatim: record.displayURL)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(PWColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, PWSpace.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CompareSectionHeader: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(spacing: PWSpace.s2) {
            Text(verbatim: title).font(PWFont.sectionHeader).foregroundStyle(PWColor.textSecondary)
            if let detail {
                Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
            }
            Spacer()
        }
        .padding(.horizontal, PWSpace.s3)
        .frame(height: 26)
        .background(PWColor.bgSurfaceAlt)
        .overlay(alignment: .bottom) { Rectangle().fill(PWColor.borderSubtle).frame(height: 1) }
    }
}

struct CompareEmptyRow: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(PWColor.textTertiary)
            .padding(.horizontal, PWSpace.s3)
            .padding(.vertical, PWSpace.s2)
    }
}

struct CompareRowView: View {
    let row: DiffRow
    var monospaced = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            cell(text: row.left, number: row.leftNumber, isLeft: true)
            Rectangle().fill(PWColor.borderSubtle).frame(width: 1)
            cell(text: row.right, number: row.rightNumber, isLeft: false)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func background(isLeft: Bool, present: Bool) -> Color {
        switch row.kind {
        case .same: Color.clear
        case .changed: PWColor.warningTint
        case .removed: isLeft ? PWColor.errorTint : PWColor.bgSurfaceAlt
        case .added: isLeft ? PWColor.bgSurfaceAlt : PWColor.successTint
        }
    }

    private func marker(isLeft: Bool) -> String {
        switch row.kind {
        case .same: " "
        case .changed: "~"
        case .removed: isLeft ? "−" : " "
        case .added: isLeft ? " " : "+"
        }
    }

    private func markerColor() -> Color {
        switch row.kind {
        case .same: PWColor.textTertiary
        case .changed: PWColor.warning
        case .removed: PWColor.error
        case .added: PWColor.success
        }
    }

    private func cell(text: String?, number: Int?, isLeft: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: PWSpace.s2) {
            if row.label == nil {
                Text(verbatim: number.map(String.init) ?? "")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(PWColor.textTertiary)
                    .frame(width: 36, alignment: .trailing)
            }
            Text(verbatim: text == nil ? " " : marker(isLeft: isLeft))
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(markerColor())
                .frame(width: 10)
            if let label = row.label {
                Text(verbatim: text == nil ? "" : label + ":")
                    .font(PWFont.headerKey)
                    .foregroundStyle(PWColor.textSecondary)
                    .frame(width: 170, alignment: .leading)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(verbatim: text ?? "")
                .font(monospaced ? PWFont.body : .system(size: 12))
                .foregroundStyle(PWColor.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, PWSpace.s2)
        .padding(.vertical, PWSpace.s1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background(isLeft: isLeft, present: text != nil))
    }
}
