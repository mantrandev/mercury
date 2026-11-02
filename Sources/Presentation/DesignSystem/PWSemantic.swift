import AppKit
import Domain
import SwiftUI

struct StatusPresentation {
    var label: String
    var symbol: String?
    var style: BadgeStyle
    var tooltip: String
    var isPending = false
    var isTunnelOpen = false
    var plainInTable = false
    var tableLabel: String?
}

struct GlyphPresentation {
    var symbol: String
    var color: NSColor
    var tooltip: String
}

struct DecisionChip {
    var text: String
    var foreground: Color
    var background: Color
}

enum PWSemantic {
    enum FailureCode {
        static let proxyStopped = "proxy_stopped"
        static let clientClosed = "client_closed"
        static let clientHelloTimeout = "client_hello_timeout"
        static let handled = [proxyStopped, clientClosed, clientHelloTimeout]
    }

    static func isProxyStopped(_ flow: Flow) -> Bool {
        flow.failureCode == FailureCode.proxyStopped
    }

    static func streamText(position: Int, connection: String, firstNumber: Int?) -> String {
        "Stream " + String(position) + " trên kết nối " + connection + (firstNumber.map { ", dùng lại bắt tay của flow #" + String($0) + "." } ?? ".")
    }

    static func statusStyle(_ code: Int) -> BadgeStyle {
        switch FlowRecord.statusClass(for: code) {
        case .informational: BadgeStyle(foreground: PWNSColor.slate, background: PWNSColor.slateTint)
        case .success: BadgeStyle(foreground: PWNSColor.success, background: PWNSColor.successTint)
        case .redirect: BadgeStyle(foreground: PWNSColor.redirect, background: PWNSColor.redirectTint)
        case .clientError: BadgeStyle(foreground: PWNSColor.warning, background: PWNSColor.warningTint)
        case .serverError: BadgeStyle(foreground: PWNSColor.error, background: PWNSColor.errorTint)
        }
    }

    static func methodColor(_ method: String) -> NSColor {
        method.uppercased() == "DELETE" ? PWNSColor.error : PWNSColor.textSecondary
    }

    static func status(_ record: FlowRecord) -> StatusPresentation {
        let flow = record.flow
        let errorStyle = BadgeStyle(foreground: PWNSColor.error, background: PWNSColor.errorTint)
        let slateStyle = BadgeStyle(foreground: PWNSColor.slate, background: PWNSColor.slateTint)
        let tooltip = failureText(flow) ?? reasonSummary(flow)
        if record.isPaused {
            return StatusPresentation(label: "Đang dừng", symbol: "pause.circle.fill", style: BadgeStyle(foreground: PWNSColor.warning, background: PWNSColor.warningTint), tooltip: "Đang dừng ở breakpoint, chờ bạn quyết định")
        }
        if record.isBlocked {
            let label = flow.response.map { "Chặn " + String($0.statusCode) } ?? "Bị chặn"
            return StatusPresentation(label: label, symbol: "nosign", style: BadgeStyle(foreground: PWNSColor.warning, background: PWNSColor.warningTint), tooltip: flow.failure ?? "Bị chặn bởi rule")
        }
        if record.isRemoteNotAllowed {
            return StatusPresentation(label: "Chưa cho phép", symbol: "iphone.slash", style: BadgeStyle(foreground: PWNSColor.warning, background: PWNSColor.warningTint), tooltip: flow.failure ?? "Thiết bị ngoài chưa được cho phép kết nối")
        }
        if record.isScriptError {
            let label = flow.response.map { "Script lỗi · " + String($0.statusCode) } ?? "Script lỗi"
            return StatusPresentation(label: label, symbol: "curlybraces", style: BadgeStyle(foreground: PWNSColor.warning, background: PWNSColor.warningTint), tooltip: flow.failure ?? "Script ném lỗi khi chạy")
        }
        if isProxyStopped(flow) {
            return StatusPresentation(label: "Đã dừng", symbol: nil, style: slateStyle, tooltip: flow.failure ?? "Proxy đã dừng", plainInTable: true, tableLabel: "đã dừng")
        }
        switch flow.reason {
        case .tunneledNotInSSLList:
            if record.isCompleted {
                return StatusPresentation(label: "Tunnel", symbol: "lock.fill", style: slateStyle, tooltip: "Tunnel đã đóng", plainInTable: true, tableLabel: "tunnel")
            }
            return StatusPresentation(label: "Mở", symbol: "circle.fill", style: BadgeStyle(foreground: PWNSColor.accentText, background: PWNSColor.accentTint), tooltip: "Tunnel đang mở", isTunnelOpen: true, plainInTable: true, tableLabel: "mở")
        case .clientRejectedCertificate, .upstreamTLSFailed:
            return StatusPresentation(label: "TLS", symbol: "bolt.slash.fill", style: errorStyle, tooltip: tooltip)
        case .upstreamTimeout:
            return StatusPresentation(label: "Timeout", symbol: "bolt.slash.fill", style: errorStyle, tooltip: tooltip)
        case .upstreamUnreachable:
            return StatusPresentation(label: "Refused", symbol: "bolt.slash.fill", style: errorStyle, tooltip: tooltip)
        case .clientCancelled where flow.failureCode == FailureCode.clientHelloTimeout:
            return StatusPresentation(label: "Timeout", symbol: "hourglass", style: slateStyle, tooltip: tooltip)
        case .clientCancelled:
            return StatusPresentation(label: "Huỷ", symbol: "xmark", style: slateStyle, tooltip: tooltip)
        case .badRequest where record.isConnect || flow.response == nil:
            return StatusPresentation(label: "Lỗi", symbol: "bolt.slash.fill", style: errorStyle, tooltip: tooltip)
        default:
            break
        }
        if record.isWebSocket, let response = flow.response {
            return StatusPresentation(label: "WS " + String(response.statusCode), symbol: "arrow.left.arrow.right", style: slateStyle, tooltip: "WebSocket, " + HTTPStatusText.phrase(for: response.statusCode))
        }
        if let response = flow.response {
            let code = response.statusCode
            let label = String(code)
            let phrase = HTTPStatusText.phrase(for: code)
            switch record.statusClass {
            case .informational:
                return StatusPresentation(label: label, symbol: "arrow.left.arrow.right", style: slateStyle, tooltip: phrase, plainInTable: true)
            case .redirect:
                return StatusPresentation(label: label, symbol: "arrow.turn.up.right", style: BadgeStyle(foreground: PWNSColor.redirect, background: PWNSColor.redirectTint), tooltip: phrase)
            case .clientError:
                return StatusPresentation(label: label, symbol: "exclamationmark.triangle.fill", style: BadgeStyle(foreground: PWNSColor.warning, background: PWNSColor.warningTint), tooltip: phrase)
            case .serverError:
                return StatusPresentation(label: label, symbol: "xmark.octagon.fill", style: errorStyle, tooltip: phrase)
            default:
                return StatusPresentation(label: label, symbol: nil, style: BadgeStyle(foreground: PWNSColor.success, background: PWNSColor.successTint), tooltip: phrase, plainInTable: true)
            }
        }
        if record.isCompleted {
            return StatusPresentation(label: "Lỗi", symbol: "bolt.slash.fill", style: errorStyle, tooltip: tooltip)
        }
        return StatusPresentation(label: "Chờ", symbol: nil, style: BadgeStyle(foreground: PWNSColor.textSecondary, background: nil), tooltip: "Đang chờ response", isPending: true, plainInTable: true, tableLabel: "chờ")
    }

    static func tlsGlyph(_ record: FlowRecord) -> GlyphPresentation? {
        switch record.flow.reason {
        case .decrypted:
            return GlyphPresentation(symbol: "lock.open", color: PWNSColor.textTertiary, tooltip: "Đã giải mã bằng leaf giả")
        case .tunneledNotInSSLList:
            return GlyphPresentation(symbol: "lock.fill", color: PWNSColor.textTertiary, tooltip: "Tunnel, chưa giải mã: domain ngoài SSL list")
        case .clientRejectedCertificate:
            return GlyphPresentation(symbol: "lock.trianglebadge.exclamationmark", color: PWNSColor.error, tooltip: "Client từ chối chứng chỉ")
        case .upstreamTLSFailed:
            return GlyphPresentation(symbol: "lock.trianglebadge.exclamationmark", color: PWNSColor.error, tooltip: "Bắt tay TLS với server thất bại")
        default:
            if record.isConnect {
                return GlyphPresentation(symbol: "lock.fill", color: PWNSColor.textTertiary, tooltip: "CONNECT, chưa tới bước TLS")
            }
            if record.scheme == .https {
                return GlyphPresentation(symbol: "lock.open", color: PWNSColor.textTertiary, tooltip: "HTTPS đã giải mã")
            }
            return nil
        }
    }

    static func ruleGlyph(_ record: FlowRecord) -> GlyphPresentation? {
        guard record.isModified || record.isBlocked || record.isPaused else { return nil }
        let names = record.flow.appliedRules.map { $0.ruleName + ($0.summary.isEmpty ? "" : ": " + $0.summary) }.joined(separator: "\n")
        if record.isBlocked {
            return GlyphPresentation(symbol: "nosign", color: PWNSColor.warning, tooltip: names.isEmpty ? "Bị chặn bởi rule" : names)
        }
        if record.isPaused || record.flow.appliedRules.contains(where: { $0.kind == .breakpoint }) {
            return GlyphPresentation(symbol: "pause.fill", color: PWNSColor.warning, tooltip: names.isEmpty ? "Đang dừng ở breakpoint" : names)
        }
        return GlyphPresentation(symbol: "pencil", color: PWNSColor.warning, tooltip: names)
    }

    static func pathReason(_ record: FlowRecord) -> String? {
        guard record.isConnect || record.pathAndQuery.isEmpty else { return nil }
        let flow = record.flow
        if isProxyStopped(flow) { return flow.failure ?? "proxy đã dừng" }
        if flow.failureCode == FailureCode.clientClosed || flow.failureCode == FailureCode.clientHelloTimeout, let failure = flow.failure {
            return failure
        }
        switch flow.reason {
        case .tunneledNotInSSLList: return nil
        case .clientRejectedCertificate: return flow.failure ?? "client từ chối CA"
        case .upstreamTLSFailed: return flow.failure ?? "server TLS lỗi"
        case .upstreamUnreachable: return "không tới được server"
        case .upstreamTimeout: return "server không trả lời"
        case .clientCancelled: return "client huỷ"
        case .badRequest: return "request không hợp lệ"
        case .plainHTTP, .decrypted: return nil
        }
    }

    static func reasonSummary(_ flow: Flow) -> String {
        if isProxyStopped(flow) { return "Proxy đã dừng trước khi flow xong." }
        if flow.failureCode == FailureCode.clientClosed { return "Client đóng kết nối trước khi flow xong." }
        if flow.failureCode == FailureCode.clientHelloTimeout { return "Hết giờ chờ ClientHello. Client mở CONNECT nhưng không bắt đầu TLS." }
        return reasonSummary(flow.reason)
    }

    static func reasonSummary(_ reason: FlowReason) -> String {
        switch reason {
        case .plainHTTP: "HTTP thường, không mã hoá."
        case .decrypted: "Đã giải mã HTTPS bằng leaf giả."
        case .tunneledNotInSSLList: "Chưa giải mã vì domain ngoài SSL list. Dữ liệu đi qua tunnel thô, proxy không thấy nội dung."
        case .clientRejectedCertificate: "Client từ chối chứng chỉ do proxy_woman ký. Thường do chưa tin Root CA hoặc app pin chứng chỉ."
        case .upstreamTLSFailed: "Bắt tay TLS với server thật thất bại."
        case .upstreamUnreachable: "Không kết nối được tới server."
        case .upstreamTimeout: "Server không trả lời trong thời gian chờ."
        case .clientCancelled: "Client huỷ trước khi có response."
        case .badRequest: "Request không hợp lệ nên proxy không chuyển tiếp."
        }
    }

    static func failureText(_ flow: Flow) -> String? {
        flow.failure
    }

    static func whyLabel(_ reason: FlowReason) -> String {
        switch reason {
        case .tunneledNotInSSLList: "Vì sao tunnel?"
        case .plainHTTP, .decrypted: "Đường đi"
        default: "Vì sao lỗi?"
        }
    }

    static func stageName(_ kind: PipelineStageKind) -> String {
        switch kind {
        case .accept: "Nhận kết nối"
        case .detectProtocol: "Giao thức?"
        case .connect: "Xử lý CONNECT"
        case .readSNI: "Đọc SNI"
        case .sslDecision: "Bật SSL proxying?"
        case .tlsIntercept: "TLS bằng leaf giả"
        case .tunnel: "Tunnel thô"
        case .interceptors: "Chuỗi interceptor"
        case .upstream: "Gửi tới server"
        case .record: "Ghi Flow"
        }
    }

    static func isDecision(_ kind: PipelineStageKind) -> Bool {
        kind == .detectProtocol || kind == .sslDecision
    }

    static func isConnectionScope(_ kind: PipelineStageKind) -> Bool {
        switch kind {
        case .accept, .detectProtocol, .connect, .readSNI, .sslDecision, .tlsIntercept, .tunnel: true
        case .interceptors, .upstream, .record: false
        }
    }

    static func displayStages(_ flow: Flow) -> [PipelineStage] {
        var stages = flow.stages.map { stage in
            guard isProxyStopped(flow), stage.outcome == .failed, stage.kind == .tunnel || stage.kind == .upstream else { return stage }
            var neutral = stage
            neutral.outcome = .passed
            return neutral
        }
        let kinds = Set(stages.map(\.kind))
        guard kinds.contains(.sslDecision) else { return stages }
        if kinds.contains(.tunnel), !kinds.contains(.tlsIntercept), let tunnel = stages.firstIndex(where: { $0.kind == .tunnel }) {
            stages.insert(PipelineStage(kind: .tlsIntercept, outcome: .skipped, detail: "Không giải mã nên không ký leaf giả"), at: tunnel)
        } else if kinds.contains(.tlsIntercept), !kinds.contains(.tunnel), let tls = stages.firstIndex(where: { $0.kind == .tlsIntercept }), stages[tls].outcome == .passed {
            stages.insert(PipelineStage(kind: .tunnel, outcome: .skipped, detail: "Đã giải mã nên không đi tunnel thô"), at: tls + 1)
        }
        return stages
    }

    static func displayOutcome(_ stage: PipelineStage) -> StageOutcome {
        guard stage.outcome == .skipped else { return stage.outcome }
        switch stage.kind {
        case .sslDecision: return .passed
        case .interceptors where stage.detail == nil || stage.detail == "no rules" || stage.detail == "0 rule": return .passed
        default: return .skipped
        }
    }

    static func decisionChip(_ stage: PipelineStage, flow: Flow) -> DecisionChip? {
        let accent = (PWColor.accentText, PWColor.accentTint)
        let slate = (PWColor.slate, PWColor.slateTint)
        if isProxyStopped(flow) && (stage.kind == .tunnel || stage.kind == .upstream) {
            return DecisionChip(text: "Đã dừng", foreground: slate.0, background: slate.1)
        }
        if stage.outcome == .failed { return DecisionChip(text: "Lỗi", foreground: PWColor.error, background: PWColor.errorTint) }
        switch stage.kind {
        case .detectProtocol:
            let detail = stage.detail ?? ""
            let text = detail.uppercased().hasPrefix("CONNECT") ? "CONNECT" : (detail.isEmpty ? "HTTP" : String(detail.prefix(10)))
            return DecisionChip(text: text, foreground: accent.0, background: accent.1)
        case .sslDecision:
            let decrypt = stage.outcome == .passed && flow.reason != .tunneledNotInSSLList
            return decrypt
                ? DecisionChip(text: "Có", foreground: accent.0, background: accent.1)
                : DecisionChip(text: "Không", foreground: slate.0, background: slate.1)
        case .interceptors where !flow.appliedRules.isEmpty && stage.outcome == .passed:
            let blocked = flow.appliedRules.contains { $0.kind == .block }
            return DecisionChip(text: blocked ? "Chặn" : "Đã sửa", foreground: PWColor.warning, background: PWColor.warningTint)
        case .interceptors where displayOutcome(stage) == .passed && (stage.detail == nil || stage.detail == "no rules" || stage.detail == "0 rule"):
            return DecisionChip(text: "0 rule", foreground: slate.0, background: slate.1)
        default:
            return nil
        }
    }

    static func stageDetail(_ stage: PipelineStage, client: ClientApp? = nil) -> String? {
        guard let detail = stage.detail, !detail.isEmpty else {
            return stage.kind == .interceptors ? "Không có rule nào bật" : nil
        }
        switch stage.kind {
        case .accept:
            let address = detail.split(separator: "/").last.map(String.init) ?? detail
            return client.map { address + " · " + ClientDisplay.name($0) } ?? address
        case .interceptors where detail == "no rules" || detail == "0 rule":
            return "Không có rule nào bật"
        case .sslDecision:
            if detail.hasPrefix("matched ") { return "Khớp mục \(detail.dropFirst(8)) trong SSL list" }
            if let range = detail.range(of: " not in SSL Proxying list") {
                return "\(detail[..<range.lowerBound]) không khớp mục nào trong SSL list"
            }
            return detail
        case .tunnel:
            if let bytes = tunnelBytes(detail) {
                return "↑ \(ByteFormat.string(bytes.up))  ↓ \(ByteFormat.string(bytes.down))"
            }
            return detail == "cancelled by client" ? "Client đã huỷ" : detail
        case .tlsIntercept where detail.hasPrefix("leaf for "):
            return "Leaf giả cho " + detail.dropFirst(9)
        case .readSNI where detail == "no SNI, using CONNECT host":
            return "Không có SNI, dùng host của CONNECT"
        case .connect where detail.hasPrefix("invalid CONNECT target"):
            return "Đích CONNECT không hợp lệ" + detail.dropFirst("invalid CONNECT target".count)
        case .detectProtocol where detail == "request target is not an absolute http URI":
            return "Request target không phải URI http tuyệt đối"
        default:
            return detail
        }
    }

    static func tunnelBytes(_ detail: String) -> (up: Int, down: Int)? {
        let parts = detail.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, parts[0].hasSuffix("B up"), parts[1].hasSuffix("B down"),
              let up = Int(parts[0].dropLast(4)), let down = Int(parts[1].dropLast(6)) else { return nil }
        return (up, down)
    }
}
