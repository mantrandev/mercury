import Foundation
import Security

public enum TrustBundle {
    public static let fileName = "ca-bundle.pem"

    public static func pem(der: Data) -> String {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n" + body + "\n-----END CERTIFICATE-----\n"
    }

    public static func systemRootsPEM() -> String {
        var anchors: CFArray?
        guard SecTrustCopyAnchorCertificates(&anchors) == errSecSuccess, let certificates = anchors as? [SecCertificate] else { return "" }
        return certificates.map { pem(der: SecCertificateCopyData($0) as Data) }.joined()
    }

    public static func write(authority: CertificateAuthority, in directory: URL = CertificateAuthority.defaultDirectory, systemRoots: String = systemRootsPEM()) throws -> URL {
        let url = directory.appending(path: fileName)
        let text = systemRoots + pem(der: try authority.certificateDER)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
