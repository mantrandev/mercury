@testable import Certificates
import Crypto
import Foundation
import Testing
import X509

struct CertificateAuthorityTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "pw-ca-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func createsOnceThenReusesStoredAuthority() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = try CertificateAuthority.loadOrCreate(in: directory)
        let second = try CertificateAuthority.loadOrCreate(in: directory)

        #expect(try first.certificateDER == second.certificateDER)
        let keyPath = directory.appending(path: "ca-key.pem").path
        let permissions = try FileManager.default.attributesOfItem(atPath: keyPath)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "ca.pem").path))
    }

    @Test func serialNumbersAreTwentyPositiveRandomBytes() throws {
        let serials = (0..<50).map { _ in CertificateAuthority.randomSerialNumber() }
        #expect(serials.allSatisfy { $0.bytes.count == 20 && $0.bytes.first! >= 0x01 && $0.bytes.first! <= 0x7F })
        #expect(Set(serials.map { Array($0.bytes) }).count == 50)
        let authority = try CertificateAuthority.makeInMemory()
        #expect(authority.certificate.serialNumber.bytes.count == 20)
    }

    @Test func rootUsesP256AndIsCertificateAuthority() throws {
        let authority = try CertificateAuthority.makeInMemory()
        #expect(P256.Signing.PublicKey(authority.certificate.publicKey) != nil)
        let constraints = try authority.certificate.extensions.basicConstraints
        #expect(constraints == .isCertificateAuthority(maxPathLength: 0))
    }

    @Test func leafIsSignedByRootForHostAndLasts365Days() throws {
        let authority = try CertificateAuthority.makeInMemory()
        let issued = try authority.leafCertificate(for: "Example.com")
        let leaf = try Certificate(derEncoded: Array(issued.certificateChainDER[0]))

        #expect(leaf.issuer == authority.certificate.subject)
        #expect(authority.certificate.publicKey.isValidSignature(leaf.signature, for: leaf))
        #expect(try leaf.extensions.subjectAlternativeNames == SubjectAlternativeNames([.dnsName("example.com")]))
        #expect(try leaf.extensions.extendedKeyUsage?.contains(.serverAuth) == true)
        #expect(leaf.notValidAfter.timeIntervalSince(leaf.notValidBefore) == 86_400 * 365)
        #expect(P256.Signing.PublicKey(leaf.publicKey) != nil)
        #expect(throws: Never.self) { try P256.Signing.PrivateKey(derRepresentation: issued.privateKeyDER) }
    }

    @Test func leafIsCachedPerHost() throws {
        let authority = try CertificateAuthority.makeInMemory()
        #expect(try authority.leafCertificate(for: "a.test") == authority.leafCertificate(for: "A.test"))
        #expect(try authority.leafCertificate(for: "a.test") != authority.leafCertificate(for: "b.test"))
    }

    @Test func ipHostGetsIPAddressSAN() throws {
        let authority = try CertificateAuthority.makeInMemory()
        let leaf = try Certificate(derEncoded: Array(try authority.leafCertificate(for: "127.0.0.1").certificateChainDER[0]))
        let names = try #require(try leaf.extensions.subjectAlternativeNames)
        #expect(Array(names) == [.ipAddress(.init(contentBytes: [127, 0, 0, 1]))])
    }

    @Test func leafCacheEvictsLeastRecentlyUsedHost() throws {
        let authority = try CertificateAuthority.makeInMemory(leafCacheCapacity: 2)
        let a = try authority.leafCertificate(for: "a.test")
        let b = try authority.leafCertificate(for: "b.test")
        _ = try authority.leafCertificate(for: "a.test")
        _ = try authority.leafCertificate(for: "c.test")
        #expect(try authority.leafCertificate(for: "a.test") == a)
        #expect(try authority.leafCertificate(for: "b.test") != b)
    }

    @Test func defaultLeafCacheHolds512Hosts() {
        #expect(CertificateAuthority.leafCacheCapacity == 512)
    }

    @Test func trustBundleKeepsSystemRootsAndAddsAuthority() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let authority = try CertificateAuthority.loadOrCreate(in: directory)
        let other = try CertificateAuthority.makeInMemory()
        let roots = TrustBundle.pem(der: try other.certificateDER)

        let url = try TrustBundle.write(authority: authority, in: directory, systemRoots: roots)
        let text = try String(contentsOf: url, encoding: .utf8)

        #expect(text.components(separatedBy: "-----BEGIN CERTIFICATE-----").count == 3)
        #expect(text.hasPrefix(roots))
        #expect(text.hasSuffix(TrustBundle.pem(der: try authority.certificateDER)))
        #expect(try Certificate(pemEncoded: TrustBundle.pem(der: try authority.certificateDER)) == authority.certificate)
    }

    @Test func systemRootsAreNotEmpty() {
        #expect(TrustBundle.systemRootsPEM().contains("-----BEGIN CERTIFICATE-----"))
    }
}
