import AppKit
import Domain
import SwiftUI

enum StructuredBody: Sendable {
    case tree(JSONNode)
    case graphQL([GraphQLOperation])
    case failure(String)
}

struct DecodedBody: Sendable {
    var data: Data
    var kind: BodyKind
    var json: JSONNode?
    var encoding: String?
    var error: String?
    var headers: [HTTPHeader] = []
    var preferred: BodyViewer = .text
    var preferredStructure: StructuredBody?

    static func make(data: Data, headers: [HTTPHeader]) -> DecodedBody {
        let encoding = HeaderLookup.value("Content-Encoding", in: headers)
        let contentType = HeaderLookup.value("Content-Type", in: headers)
        var decoded = data
        var failureMessage: String?
        do {
            decoded = try BodyDecoder.decode(data, headers: headers)
        } catch {
            decoded = data
            if let encoding { failureMessage = "Không giải nén được \(encoding). Đang hiện byte gốc." }
        }
        let kind = BodyInspector.kind(of: decoded, contentType: contentType)
        let json = kind == .json ? JSONNode.parse(decoded) : nil
        var body = DecodedBody(data: decoded, kind: kind, json: json, encoding: encoding, error: failureMessage, headers: headers)
        body.preferred = BodyViewer.preferred(contentType: contentType, data: decoded, kind: kind)
        if body.preferred == .json && json == nil { body.preferred = .text }
        body.preferredStructure = body.structure(for: body.preferred)
        return body
    }

    func structure(for viewer: BodyViewer) -> StructuredBody? {
        do {
            switch viewer {
            case .graphQL:
                guard let operations = GraphQLDocument.parse(data, contentType: HeaderLookup.value("Content-Type", in: headers)) else {
                    return .failure("Body không phải request GraphQL (cần JSON có trường query)")
                }
                return .graphQL(operations)
            case .messagePack: return .tree(try MessagePackDecoder.decode(data))
            case .protobuf: return .tree(try ProtobufRawDecoder.decode(data))
            case .grpc: return .tree(try GRPCDecoder.decode(data, headers: headers))
            case .json: return json.map(StructuredBody.tree) ?? .failure("Body không phải JSON hợp lệ")
            case .text, .hex, .image: return nil
            }
        } catch {
            return .failure("Không giải mã được " + viewer.title + ": " + error.localizedDescription)
        }
    }
}

struct BodyView: View {
    let data: Data
    let totalBytes: Int
    let headers: [HTTPHeader]
    let truncated: Bool
    @State private var decoded: DecodedBody?
    @State private var viewer: BodyViewer?

    static let inlineDecodeBytes = 64 * 1024

    init(data: Data, totalBytes: Int, headers: [HTTPHeader], truncated: Bool) {
        self.data = data
        self.totalBytes = totalBytes
        self.headers = headers
        self.truncated = truncated
        _decoded = State(initialValue: data.count <= Self.inlineDecodeBytes ? DecodedBody.make(data: data, headers: headers) : nil)
    }

    var body: some View {
        Group {
            if data.isEmpty {
                EmptyPaneText(text: totalBytes > 0 ? "\(ByteFormat.string(totalBytes)) body không được lưu" : "Không có body")
            } else if let decoded {
                VStack(spacing: 0) {
                    toolbar(decoded)
                    Divider()
                    if let error = decoded.error {
                        InlineBanner(symbol: "exclamationmark.triangle.fill", text: Text(error), foreground: PWColor.warning, background: PWColor.warningTint) { EmptyView() }
                    }
                    content(decoded, viewer: viewer ?? decoded.preferred)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: data.count) {
            let data = data
            let headers = headers
            if data.count <= Self.inlineDecodeBytes {
                if decoded?.data.count != data.count || decoded == nil { decoded = DecodedBody.make(data: data, headers: headers) }
            } else {
                decoded = await Task.detached(priority: .userInitiated) { DecodedBody.make(data: data, headers: headers) }.value
            }
            viewer = nil
        }
    }

    private func toolbar(_ decoded: DecodedBody) -> some View {
        HStack(spacing: PWSpace.s2) {
            Picker("", selection: Binding { viewer ?? decoded.preferred } set: { viewer = $0 }) {
                ForEach(BodyViewer.allCases) { item in
                    Text(verbatim: item.title + (item == decoded.preferred ? " · tự chọn" : "")).tag(item)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("Đổi cách xem body")
            Spacer(minLength: 0)
            if let encoding = decoded.encoding, decoded.error == nil {
                Text(verbatim: "đã giải nén \(encoding)").font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
            }
            Text(ByteFormat.string(decoded.data.count) + (truncated ? " · đã cắt" : ""))
                .font(PWFont.statusBar)
                .foregroundStyle(PWColor.textSecondary)
        }
        .padding(.horizontal, PWSpace.s3)
        .frame(height: 28)
    }

    @ViewBuilder
    private func content(_ decoded: DecodedBody, viewer: BodyViewer) -> some View {
        switch viewer {
        case .text:
            let limit = 512 * 1024
            let text = String(decoding: decoded.data.prefix(limit), as: UTF8.self)
            ScrollView {
                Text(text + (decoded.data.count > limit ? "\n… đã cắt hiển thị ở 512 KB" : ""))
                    .font(PWFont.body)
                    .lineSpacing(3)
                    .foregroundStyle(PWColor.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(PWSpace.s3)
            }
        case .json, .graphQL, .messagePack, .protobuf, .grpc:
            switch viewer == decoded.preferred ? decoded.preferredStructure : decoded.structure(for: viewer) {
            case .tree(let node): JSONTreeView(root: node).id(viewer)
            case .graphQL(let operations): GraphQLView(operations: operations)
            case .failure(let message): EmptyPaneText(text: message)
            case nil: EmptyPaneText(text: "Không có dữ liệu")
            }
        case .hex:
            let lines = BodyInspector.hexDump(decoded.data)
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: PWSpace.half) {
                    ForEach(lines.indices, id: \.self) { index in
                        Text(lines[index]).font(PWFont.body).foregroundStyle(PWColor.textPrimary)
                    }
                    if decoded.data.count > 64 * 1024 {
                        Text("… chỉ hiện 64 KB đầu").font(.system(size: 11)).foregroundStyle(PWColor.textTertiary)
                    }
                }
                .textSelection(.enabled)
                .padding(PWSpace.s3)
            }
        case .image:
            if let image = NSImage(data: decoded.data) {
                ScrollView([.vertical, .horizontal]) {
                    VStack(spacing: PWSpace.s2) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.none)
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                        Text(verbatim: "\(Int(image.size.width))×\(Int(image.size.height))")
                            .font(PWFont.statusBar)
                            .foregroundStyle(PWColor.textSecondary)
                    }
                    .padding(PWSpace.s4)
                    .frame(maxWidth: .infinity)
                }
            } else {
                EmptyPaneText(text: "Không đọc được ảnh")
            }
        }
    }
}

struct JSONTreeView: View {
    let root: JSONNode
    @State private var expanded: Set<String>

    init(root: JSONNode) {
        self.root = root
        var initial: Set<String> = [root.id]
        for child in root.children ?? [] where (child.children?.count ?? 0) <= 20 {
            initial.insert(child.id)
        }
        _expanded = State(initialValue: initial)
    }

    private struct Row: Identifiable {
        let node: JSONNode
        let depth: Int
        var id: String { node.id }
    }

    private var rows: [Row] {
        var result: [Row] = []
        func visit(_ node: JSONNode, depth: Int) {
            result.append(Row(node: node, depth: depth))
            guard expanded.contains(node.id), let children = node.children else { return }
            for child in children { visit(child, depth: depth + 1) }
        }
        visit(root, depth: 0)
        return result
    }

    var body: some View {
        List(rows) { row in
            HStack(spacing: PWSpace.s1) {
                Group {
                    if row.node.children != nil {
                        Image(systemName: expanded.contains(row.id) ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(PWColor.textSecondary)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 12)
                Text(row.node.key).font(PWFont.headerKey).foregroundStyle(PWColor.accentText)
                Text(row.node.summary)
                    .font(PWFont.body)
                    .foregroundStyle(row.node.children != nil ? PWColor.textTertiary : (row.node.isString ? PWColor.success : PWColor.textPrimary))
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            .padding(.leading, CGFloat(row.depth) * 14)
            .contentShape(Rectangle())
            .onTapGesture {
                guard row.node.children != nil else { return }
                if expanded.contains(row.id) { expanded.remove(row.id) } else { expanded.insert(row.id) }
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 1, leading: PWSpace.s2, bottom: 1, trailing: PWSpace.s2))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 18)
    }
}

struct GraphQLView: View {
    let operations: [GraphQLOperation]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PWSpace.s4) {
                ForEach(Array(operations.enumerated()), id: \.offset) { _, operation in
                    VStack(alignment: .leading, spacing: PWSpace.s2) {
                        HStack(spacing: PWSpace.s2) {
                            Badge(text: "GraphQL", style: BadgeStyle(foreground: PWNSColor.accentText, background: PWNSColor.accentTint))
                            Text(verbatim: operation.operationName ?? "Không tên")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(PWColor.textPrimary)
                        }
                        Text(verbatim: operation.query)
                            .font(PWFont.body)
                            .lineSpacing(3)
                            .foregroundStyle(PWColor.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(PWSpace.s3)
                            .background(RoundedRectangle(cornerRadius: PWRadius.control).fill(PWColor.bgSurfaceAlt))
                        if let variables = operation.variables {
                            SectionLabel(text: "Variables")
                            Text(verbatim: variables)
                                .font(PWFont.body)
                                .foregroundStyle(PWColor.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(PWSpace.s3)
                                .background(RoundedRectangle(cornerRadius: PWRadius.control).fill(PWColor.bgSurfaceAlt))
                        }
                    }
                }
            }
            .padding(PWSpace.s3)
        }
    }
}
