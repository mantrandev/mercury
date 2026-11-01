import Darwin
import Domain
import Foundation
import NIOSSL
import SwiftASN1
import X509

enum TLSFailureDescription {
    static func code(of error: Error) -> String {
        if let sslError = error as? NIOSSLError, case .uncleanShutdown = sslError {
            return "unclean_shutdown"
        }
        if let extra = error as? NIOSSLExtraError, extra == .failedToValidateHostname {
            return "failed_to_validate_hostname"
        }
        let text = String(describing: error)
        if let marker = text.range(of: "OPENSSL_internal:") {
            let tail = text[marker.upperBound...]
            let token = tail.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            var code = String(token)
            for prefix in ["TLSV1_ALERT_", "SSLV3_ALERT_"] where code.hasPrefix(prefix) {
                code.removeFirst(prefix.count)
            }
            return code.lowercased()
        }
        return text.count > 80 ? String(text.prefix(80)) : text
    }

    static func client(_ error: Error) -> (reason: FlowReason, message: String) {
        let code = code(of: error)
        switch code {
        case "unclean_shutdown":
            return (.clientCancelled, FailureMessage.clientClosedDuringHandshake)
        case "unknown_ca":
            return (.clientRejectedCertificate, "client không tin CA (\(code))")
        case "bad_certificate", "certificate_unknown", "unsupported_certificate", "certificate_expired", "certificate_revoked", "access_denied":
            return (.clientRejectedCertificate, "client từ chối cert (\(code))")
        case "http_request", "https_proxy_request", "wrong_version_number", "unknown_protocol", "unsupported_protocol":
            return (.badRequest, "client không nói TLS (\(code))")
        default:
            return (.clientRejectedCertificate, "bắt tay TLS với client thất bại: \(code) (client_tls_failed)")
        }
    }

    static func upstream(_ error: Error, peer: NIOSSLCertificate?, serverName: String?, customRoots: [Certificate]?) -> String {
        let code = code(of: error)
        switch code {
        case "failed_to_validate_hostname":
            return "cert upstream sai host (upstream_cert_wrong_host)"
        case "certificate_verify_failed":
            return diagnose(peer: peer, serverName: serverName, customRoots: customRoots)
        default:
            return "bắt tay TLS với upstream thất bại: \(code) (upstream_tls_failed)"
        }
    }

    private static func diagnose(peer: NIOSSLCertificate?, serverName: String?, customRoots: [Certificate]?) -> String {
        let invalid = "cert upstream không hợp lệ (upstream_cert_invalid)"
        guard let peer, let der = try? peer.toDERBytes(), let leaf = try? Certificate(derEncoded: der) else {
            return invalid
        }
        let now = Date()
        if leaf.notValidAfter < now {
            return "cert upstream hết hạn (upstream_cert_expired)"
        }
        if leaf.notValidBefore > now {
            return "cert upstream chưa tới hạn (upstream_cert_not_yet_valid)"
        }
        if let serverName, !matches(leaf, host: serverName) {
            return "cert upstream sai host (upstream_cert_wrong_host)"
        }
        if leaf.issuer == leaf.subject {
            return "cert upstream tự ký (upstream_cert_self_signed)"
        }
        if let customRoots, !customRoots.contains(where: { $0.subject == leaf.issuer }) {
            return "cert upstream không được tin, CA lạ (upstream_cert_unknown_ca)"
        }
        return invalid
    }

    private static func matches(_ certificate: Certificate, host: String) -> Bool {
        guard let names = try? certificate.extensions.subjectAlternativeNames else { return false }
        let host = host.lowercased()
        let ipBytes = ipAddressBytes(host)
        return names.contains { name in
            switch name {
            case .dnsName(let pattern):
                return dnsName(pattern.lowercased(), matches: host)
            case .ipAddress(let octets):
                return ipBytes.map { Array(octets.bytes) == $0 } ?? false
            default:
                return false
            }
        }
    }

    private static func dnsName(_ pattern: String, matches host: String) -> Bool {
        guard pattern.hasPrefix("*.") else { return pattern == host }
        let suffix = pattern.dropFirst(1)
        guard host.hasSuffix(suffix) else { return false }
        let label = host.dropLast(suffix.count)
        return !label.isEmpty && !label.contains(".")
    }

    private static func ipAddressBytes(_ host: String) -> [UInt8]? {
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            return withUnsafeBytes(of: &v4) { Array($0) }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            return withUnsafeBytes(of: &v6) { Array($0) }
        }
        return nil
    }
}
