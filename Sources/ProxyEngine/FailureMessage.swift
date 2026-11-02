import Darwin
import NIOCore
import NIOHTTP1
import NIOPosix

enum FailureMessage {
    static let allCodes: Set<String> = [
        "proxy_stopped", "client_closed", "client_hello_timeout", "handshake_timeout", "upstream_closed",
        "origin_form", "not_origin_form", "invalid_connect_target", "userinfo", "malformed_request",
        "client_write_failed", "glue_failed", "interception_setup_failed",
        "connect_timeout", "read_timeout", "closed_before_response", "dns", "malformed_response",
        "connection_refused", "connection_reset", "host_unreachable", "network_unreachable", "timed_out",
        "broken_pipe", "connect_failed", "upstream_error",
        "unknown_ca", "bad_certificate", "certificate_unknown", "unsupported_certificate", "certificate_expired",
        "certificate_revoked", "access_denied", "client_rejected_certificate",
        "http_request", "https_proxy_request", "wrong_version_number", "unknown_protocol", "unsupported_protocol",
        "client_tls_failed",
        "upstream_cert_wrong_host", "upstream_cert_expired", "upstream_cert_not_yet_valid",
        "upstream_cert_self_signed", "upstream_cert_unknown_ca", "upstream_cert_invalid", "upstream_tls_failed",
        "blocked_by_rule", "map_local_file_missing", "map_local_outside_directory", "no_tls_context",
        "aborted_by_breakpoint", "map_remote_loop", "body_too_large", "unexpected_upgrade",
        "external_proxy_unreachable", "external_proxy_auth_failed", "external_proxy_refused",
        "remote_not_allowed", "script_error", "reverse_proxy_loop",
    ]

    static func scriptFailed(_ name: String, _ error: String) -> String {
        "script \(name) lỗi: \(error) (script_error)"
    }

    static func remoteNotAllowed(_ ip: String) -> String {
        "thiết bị \(ip) chưa được phép dùng proxy (remote_not_allowed)"
    }

    static let proxyStopped = "proxy đã dừng (proxy_stopped)"
    static let clientClosedBeforeResponse = "client đóng kết nối trước khi có response (client_closed)"
    static let clientClosedBeforeTunnel = "client đóng kết nối trước khi mở tunnel (client_closed)"
    static let clientClosedBeforeHello = "client đóng kết nối trước ClientHello (client_closed)"
    static let clientClosedDuringHandshake = "client đóng kết nối giữa lúc bắt tay TLS (client_closed)"
    static let helloTimedOut = "quá hạn chờ ClientHello (client_hello_timeout)"
    static let handshakeTimedOut = "bắt tay TLS với client quá hạn (handshake_timeout)"
    static let upstreamClosedBeforeHello = "upstream đóng kết nối trước ClientHello (upstream_closed)"
    static let notAbsoluteURI = "request thiếu URL tuyệt đối (origin_form)"
    static let notOriginFormInsideTLS = "request trong TLS phải ở dạng origin-form (not_origin_form)"
    static let connectUserInfo = "đích CONNECT không hợp lệ (userinfo)"

    static func blocked(by rule: String) -> String {
        "bị chặn bởi rule \(rule) (blocked_by_rule)"
    }

    static func mapLocalMissing(_ path: String) -> String {
        "Map Local không tìm thấy file: \(path) (map_local_file_missing)"
    }

    static func mapLocalOutsideDirectory(_ path: String) -> String {
        "Map Local trỏ ra ngoài thư mục: \(path) (map_local_outside_directory)"
    }

    static let unexpectedUpgrade = "upstream trả 101 khi không được yêu cầu (unexpected_upgrade)"
    static let bodyTooLarge = "body quá lớn để giữ lại cho breakpoint (body_too_large)"
    static let mapRemoteLoop = "Map Remote trỏ về chính proxy (map_remote_loop)"
    static let reverseProxyLoop = "reverse proxy trỏ về chính nó (reverse_proxy_loop)"
    static let abortedByBreakpoint = "bị huỷ tại breakpoint (aborted_by_breakpoint)"
    static let clientClosedAtBreakpoint = "client đóng kết nối khi đang dừng ở breakpoint (client_closed)"
    static let noTLSContext = "không có cấu hình TLS cho upstream (no_tls_context)"

    static func invalidConnectTarget(_ target: String) -> String {
        "đích CONNECT không hợp lệ: \(target) (invalid_connect_target)"
    }

    static func malformedRequest(_ error: Error) -> String {
        "request sai cú pháp: \(error) (malformed_request)"
    }

    static func clientWriteFailed(_ error: Error) -> String {
        "không gửi được response cho client: \(detail(of: error)) (client_write_failed)"
    }

    static func glueFailed(_ error: Error) -> String {
        "không nối được tunnel: \(detail(of: error)) (glue_failed)"
    }

    static func interceptionSetupFailed(_ error: Error) -> String {
        "không chuẩn bị được giải mã TLS: \(detail(of: error)) (interception_setup_failed)"
    }

    static func upstream(_ error: Error) -> String {
        if let tls = error as? UpstreamTLSFailure {
            return tls.summary
        }
        if let proxy = error as? ExternalProxyError {
            switch proxy.kind {
            case .unreachable: return "không kết nối được proxy ngoài: \(proxy.detail) (external_proxy_unreachable)"
            case .authFailed: return "proxy ngoài từ chối xác thực: \(proxy.detail) (external_proxy_auth_failed)"
            case .refused: return "proxy ngoài từ chối kết nối: \(proxy.detail) (external_proxy_refused)"
            }
        }
        if case ChannelError.connectTimeout = error {
            return "kết nối upstream quá hạn (connect_timeout)"
        }
        if error is UpstreamResponseHandler.ReadTimeout {
            return "upstream không trả lời kịp (read_timeout)"
        }
        if error is UpstreamResponseHandler.ClosedBeforeResponse {
            return "upstream đóng kết nối trước khi trả response (closed_before_response)"
        }
        if let connection = error as? NIOConnectionError {
            if let failure = connection.connectionErrors.first {
                if let code = networkCode(of: failure.error) {
                    return "không kết nối được upstream (\(code))"
                }
                return "không kết nối được upstream: \(detail(of: failure.error)) (connect_failed)"
            }
            return "không phân giải được tên miền upstream (dns)"
        }
        if error is HTTPParserError {
            return "upstream trả response sai cú pháp: \(error) (malformed_response)"
        }
        if TLSInterceptor.isTLSError(error) {
            return TLSFailureDescription.upstream(error, peer: nil, serverName: nil, customRoots: nil)
        }
        if let code = networkCode(of: error) {
            return code == "connection_reset" || code == "broken_pipe"
                ? "upstream ngắt kết nối (\(code))"
                : "lỗi kết nối upstream (\(code))"
        }
        return "lỗi upstream: \(detail(of: error)) (upstream_error)"
    }

    static func code(from failure: String) -> String? {
        guard failure.hasSuffix(")"), let open = failure.lastIndex(of: "(") else { return nil }
        return String(failure[failure.index(after: open)..<failure.index(before: failure.endIndex)])
    }

    static func networkCode(of error: Error) -> String? {
        guard let ioError = error as? IOError else { return nil }
        switch ioError.errnoCode {
        case ECONNREFUSED: return "connection_refused"
        case ECONNRESET: return "connection_reset"
        case ETIMEDOUT: return "timed_out"
        case EHOSTUNREACH: return "host_unreachable"
        case ENETUNREACH: return "network_unreachable"
        case EPIPE: return "broken_pipe"
        default: return nil
        }
    }

    static func detail(of error: Error) -> String {
        if let code = networkCode(of: error) {
            return code
        }
        if let ioError = error as? IOError {
            return "errno \(ioError.errnoCode)"
        }
        let text = String(describing: error)
        return text.count > 60 ? String(text.prefix(60)) : text
    }
}
