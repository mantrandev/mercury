import CryptoKit
import Domain
import Foundation
import Observation

public enum DiffKind: String, Sendable, Equatable {
    case same
    case changed
    case removed
    case added
}

public struct DiffRow: Identifiable, Equatable, Sendable {
    public var id: Int
    public var kind: DiffKind
    public var left: String?
    public var right: String?
    public var leftNumber: Int?
    public var rightNumber: Int?
    public var label: String?
}

public enum LineDiff {
    public static let maxLines = 20_000

    public static func rows(_ left: [String], _ right: [String]) -> [DiffRow] {
        let difference = right.difference(from: left)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var rows: [DiffRow] = []
        rows.reserveCapacity(max(left.count, right.count))
        var i = 0
        var j = 0
        while i < left.count || j < right.count {
            let leftGone = i < left.count && removed.contains(i)
            let rightNew = j < right.count && inserted.contains(j)
            if leftGone && rightNew {
                rows.append(DiffRow(id: rows.count, kind: .changed, left: left[i], right: right[j], leftNumber: i + 1, rightNumber: j + 1))
                i += 1
                j += 1
            } else if leftGone {
                rows.append(DiffRow(id: rows.count, kind: .removed, left: left[i], right: nil, leftNumber: i + 1, rightNumber: nil))
                i += 1
            } else if rightNew {
                rows.append(DiffRow(id: rows.count, kind: .added, left: nil, right: right[j], leftNumber: nil, rightNumber: j + 1))
                j += 1
            } else if i < left.count && j < right.count {
                rows.append(DiffRow(id: rows.count, kind: .same, left: left[i], right: right[j], leftNumber: i + 1, rightNumber: j + 1))
                i += 1
                j += 1
            } else {
                break
            }
        }
        return rows
    }
}

public enum HeaderDiff {
    public static func rows(_ left: [HTTPHeader], _ right: [HTTPHeader], ignoring: Set<String> = []) -> (rows: [DiffRow], hidden: Int) {
        let leftValues = grouped(left)
        let rightValues = grouped(right)
        var order: [String] = []
        var names: [String: String] = [:]
        for header in left + right {
            let key = header.name.lowercased()
            if names[key] == nil {
                names[key] = header.name
                order.append(key)
            }
        }
        var rows: [DiffRow] = []
        var hidden = 0
        for key in order {
            if ignoring.contains(key) {
                hidden += 1
                continue
            }
            let a = leftValues[key]
            let b = rightValues[key]
            let kind: DiffKind = a == b ? .same : (a == nil ? .added : (b == nil ? .removed : .changed))
            rows.append(DiffRow(id: rows.count, kind: kind, left: a, right: b, label: names[key]))
        }
        return (rows, hidden)
    }

    private static func grouped(_ headers: [HTTPHeader]) -> [String: String] {
        var result: [String: String] = [:]
        for header in headers {
            let key = header.name.lowercased()
            result[key] = result[key].map { $0 + "\n" + header.value } ?? header.value
        }
        return result
    }
}

public enum DiffSide: String, CaseIterable, Identifiable, Sendable {
    case request
    case response

    public var id: String { rawValue }
}

public struct FlowComparison: Sendable {
    public static let volatileHeaders: Set<String> = [
        "date", "age", "expires", "last-modified", "x-request-id", "request-id", "x-correlation-id",
        "x-amz-request-id", "x-amz-cf-id", "x-amz-id-2", "cf-ray", "traceparent", "tracestate",
        "x-trace-id", "x-b3-traceid", "x-b3-spanid", "x-cloud-trace-context", "server-timing",
        "x-runtime", "x-response-time", "x-served-by", "x-timer", "x-cache-hits",
    ]

    public let left: FlowRecord
    public let right: FlowRecord

    public init(left: FlowRecord, right: FlowRecord) {
        self.left = left
        self.right = right
    }

    public var swapped: FlowComparison { FlowComparison(left: right, right: left) }

    public func startLine(_ side: DiffSide) -> DiffRow {
        let a = Self.startLine(left.flow, side)
        let b = Self.startLine(right.flow, side)
        let kind: DiffKind = a == b ? .same : (a == nil ? .added : (b == nil ? .removed : .changed))
        return DiffRow(id: 0, kind: kind, left: a, right: b)
    }

    public func headers(_ side: DiffSide, ignoreVolatile: Bool) -> (rows: [DiffRow], hidden: Int) {
        HeaderDiff.rows(Self.headers(left.flow, side), Self.headers(right.flow, side), ignoring: ignoreVolatile ? Self.volatileHeaders : [])
    }

    public func bodyBytes(_ side: DiffSide) -> Int {
        side == .request ? left.flow.requestBody.count + right.flow.requestBody.count : left.flow.responseBody.count + right.flow.responseBody.count
    }

    public func body(_ side: DiffSide) -> [DiffRow] {
        let a = Self.bodyLines(left.flow, side)
        let b = Self.bodyLines(right.flow, side)
        return LineDiff.rows(Array(a.prefix(LineDiff.maxLines)), Array(b.prefix(LineDiff.maxLines)))
    }

    static func startLine(_ flow: Flow, _ side: DiffSide) -> String? {
        switch side {
        case .request:
            return flow.request.method.uppercased() + " " + (flow.request.rawURL ?? flow.request.url.absoluteString)
        case .response:
            guard let response = flow.response else { return nil }
            return String(response.statusCode) + " " + HTTPStatusText.phrase(for: response.statusCode)
        }
    }

    static func headers(_ flow: Flow, _ side: DiffSide) -> [HTTPHeader] {
        side == .request ? flow.request.headers : (flow.response?.headers ?? [])
    }

    public static func bodyLines(_ flow: Flow, _ side: DiffSide) -> [String] {
        let headers = headers(flow, side)
        let raw = side == .request ? flow.requestBody : flow.responseBody
        guard !raw.isEmpty else { return [] }
        let data = (try? BodyDecoder.decode(raw, headers: headers)) ?? raw
        if let normalized = normalizedJSON(data) {
            return normalized.components(separatedBy: "\n")
        }
        let sample = data.prefix(4096)
        if !sample.contains(0), let text = String(data: data, encoding: .utf8) {
            return text.components(separatedBy: .newlines)
        }
        let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        return ["nhị phân · " + ByteFormat.string(data.count) + " · sha256 " + digest]
    }

    public static func normalizedJSON(_ data: Data) -> String? {
        guard BodyInspector.looksLikeJSON(data),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return nil }
        return String(decoding: pretty, as: UTF8.self)
    }
}

@Observable
@MainActor
public final class CompareModel {
    public var comparison: FlowComparison?
    public var side = DiffSide.response
    public var ignoreVolatile = true
    @ObservationIgnored public var openWindow: (() -> Void)?

    public init() {}

    public func compare(_ left: FlowRecord, _ right: FlowRecord) {
        comparison = FlowComparison(left: left, right: right)
        side = left.flow.response == nil && right.flow.response == nil ? .request : .response
        openWindow?()
    }

    public func swap() {
        comparison = comparison?.swapped
    }
}

extension WorkspaceModel {
    public func canCompare(_ ids: [UUID]) -> Bool {
        compare != nil && ids.count == 2
    }

    public func compareFlows(_ ids: [UUID]) {
        let records = ids.compactMap { store.record(id: $0) }.sorted { $0.number < $1.number }
        guard let compare, records.count == 2 else { return }
        compare.compare(records[0], records[1])
    }
}
