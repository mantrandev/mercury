import Foundation

public enum FlowReason: String, Sendable {
    case plainHTTP
    case decrypted
    case tunneledNotInSSLList
    case clientRejectedCertificate
    case upstreamTLSFailed
    case upstreamUnreachable
    case upstreamTimeout
    case clientCancelled
    case badRequest
}
