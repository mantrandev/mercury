import Foundation

public struct LeafCertificate: Sendable, Equatable {
    public var certificateChainDER: [Data]
    public var privateKeyDER: Data

    public init(certificateChainDER: [Data], privateKeyDER: Data) {
        self.certificateChainDER = certificateChainDER
        self.privateKeyDER = privateKeyDER
    }
}

public protocol LeafCertificateProvider: Sendable {
    func leafCertificate(for host: String) throws -> LeafCertificate
}
