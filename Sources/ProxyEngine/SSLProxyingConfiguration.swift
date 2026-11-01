import Domain
import Foundation

public struct SSLProxyingConfiguration: Sendable {
    public var hostPatterns: [String]
    public var certificates: any LeafCertificateProvider
    public var upstreamTrustRootsDER: [Data]?

    public init(hostPatterns: [String], certificates: any LeafCertificateProvider, upstreamTrustRootsDER: [Data]? = nil) {
        self.hostPatterns = hostPatterns
        self.certificates = certificates
        self.upstreamTrustRootsDER = upstreamTrustRootsDER
    }
}
