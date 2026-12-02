import Domain
import Foundation
import NIOSSL

struct ClientIdentities: Sendable {
    struct Entry: Sendable {
        let pattern: HostPatternList
        let plain: NIOSSLContext
        let alpn: NIOSSLContext
    }

    let entries: [Entry]
    let issues: [String]

    static let empty = ClientIdentities(entries: [], issues: [])

    init(entries: [Entry], issues: [String]) {
        self.entries = entries
        self.issues = issues
    }

    init(_ certificates: [ClientCertificate], trustRootsDER: [Data]?) {
        var entries: [Entry] = []
        var issues: [String] = []
        for certificate in certificates where certificate.isEnabled {
            if let issue = certificate.validationIssue {
                issues.append(certificate.hostPattern + ": " + issue)
                continue
            }
            do {
                entries.append(try Self.entry(certificate, trustRootsDER: trustRootsDER))
            } catch {
                issues.append(certificate.hostPattern + ": " + String(describing: error))
            }
        }
        self.entries = entries
        self.issues = issues
    }

    func context(for host: String, alpn: Bool) -> NIOSSLContext? {
        guard let entry = entries.first(where: { $0.pattern.match(host) != nil }) else { return nil }
        return alpn ? entry.alpn : entry.plain
    }

    private static func entry(_ certificate: ClientCertificate, trustRootsDER: [Data]?) throws -> Entry {
        let passphrase = Array((certificate.password ?? "").utf8)
        var chain: [NIOSSLCertificate]
        let key: NIOSSLPrivateKey
        if certificate.isPKCS12 {
            let bundle = try NIOSSLPKCS12Bundle(file: certificate.certificatePath, passphrase: passphrase)
            chain = bundle.certificateChain
            key = bundle.privateKey
        } else {
            chain = try NIOSSLCertificate.fromPEMFile(certificate.certificatePath)
            let keyPath = certificate.keyPath ?? ""
            key = passphrase.isEmpty
                ? try NIOSSLPrivateKey(file: keyPath, format: .pem)
                : try NIOSSLPrivateKey(file: keyPath, format: .pem) { completion in completion(passphrase) }
        }
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.certificateChain = chain.map { .certificate($0) }
        configuration.privateKey = .privateKey(key)
        if let trustRootsDER {
            configuration.trustRoots = .certificates(try trustRootsDER.map { try NIOSSLCertificate(bytes: Array($0), format: .der) })
        }
        configuration.applicationProtocols = ["http/1.1"]
        let plain = try NIOSSLContext(configuration: configuration)
        configuration.applicationProtocols = ["h2", "http/1.1"]
        return Entry(pattern: HostPatternList([certificate.hostPattern]), plain: plain, alpn: try NIOSSLContext(configuration: configuration))
    }
}

public enum ClientCertificateValidator {
    public static func issue(_ certificate: ClientCertificate) -> String? {
        if let issue = certificate.validationIssue { return issue }
        guard FileManager.default.isReadableFile(atPath: certificate.certificatePath) else { return "Không đọc được file chứng chỉ" }
        if !certificate.isPKCS12, !FileManager.default.isReadableFile(atPath: certificate.keyPath ?? "") { return "Không đọc được file private key" }
        var enabled = certificate
        enabled.isEnabled = true
        return ClientIdentities([enabled], trustRootsDER: nil).issues.isEmpty ? nil : "Không mở được: sai mật khẩu hoặc file không hợp lệ"
    }
}
