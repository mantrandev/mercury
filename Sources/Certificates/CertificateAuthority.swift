import Crypto
import Darwin
import Domain
import Foundation
import os
import SwiftASN1
import X509

public final class CertificateAuthority: LeafCertificateProvider, Sendable {
    public static let leafLifetimeDays = 365
    public static let leafCacheCapacity = 512
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/proxy_woman", directoryHint: .isDirectory)
    }

    static let certificateFileName = "ca.pem"
    static let keyFileName = "ca-key.pem"

    public let certificate: Certificate
    private let key: P256.Signing.PrivateKey
    private let leafCache: OSAllocatedUnfairLock<LRUCache<String, LeafCertificate>>

    init(certificate: Certificate, key: P256.Signing.PrivateKey, leafCacheCapacity: Int = leafCacheCapacity) {
        self.certificate = certificate
        self.key = key
        leafCache = OSAllocatedUnfairLock(initialState: LRUCache(capacity: leafCacheCapacity))
    }

    public static func randomSerialNumber() -> Certificate.SerialNumber {
        var generator = SystemRandomNumberGenerator()
        var bytes = (0..<20).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        bytes[0] = UInt8.random(in: 0x01...0x7F, using: &generator)
        return Certificate.SerialNumber(bytes: bytes)
    }

    public static func makeInMemory() throws -> CertificateAuthority {
        try makeInMemory(leafCacheCapacity: leafCacheCapacity)
    }

    static func makeInMemory(leafCacheCapacity: Int) throws -> CertificateAuthority {
        let key = P256.Signing.PrivateKey()
        let certificateKey = Certificate.PrivateKey(key)
        let name = try DistinguishedName {
            CommonName("proxy_woman Root CA")
            OrganizationName("proxy_woman")
        }
        let now = Date()
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Self.randomSerialNumber(),
            publicKey: certificateKey.publicKey,
            notValidBefore: now.addingTimeInterval(-86_400),
            notValidAfter: now.addingTimeInterval(86_400 * 3650),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(keyCertSign: true, cRLSign: true))
                SubjectKeyIdentifier(hash: certificateKey.publicKey)
            },
            issuerPrivateKey: certificateKey
        )
        return CertificateAuthority(certificate: certificate, key: key, leafCacheCapacity: leafCacheCapacity)
    }

    public static func loadOrCreate(in directory: URL = defaultDirectory) throws -> CertificateAuthority {
        let fileManager = FileManager.default
        let certificateURL = directory.appending(path: certificateFileName)
        let keyURL = directory.appending(path: keyFileName)
        if fileManager.fileExists(atPath: certificateURL.path), fileManager.fileExists(atPath: keyURL.path) {
            let certificate = try Certificate(pemEncoded: String(contentsOf: certificateURL, encoding: .utf8))
            let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOf: keyURL, encoding: .utf8))
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            return CertificateAuthority(certificate: certificate, key: key)
        }
        let authority = try makeInMemory()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try writePrivately(Data(authority.key.pemRepresentation.utf8), to: keyURL)
        try authority.certificatePEM.write(to: certificateURL, atomically: true, encoding: .utf8)
        return authority
    }

    public var certificatePEM: String {
        get throws { try certificate.serializeAsPEM().pemString }
    }

    public var certificateDER: Data {
        get throws { Data(try Self.der(certificate)) }
    }

    public func leafCertificate(for host: String) throws -> LeafCertificate {
        let normalized = host.lowercased()
        if let cached = leafCache.withLock({ $0.value(for: normalized) }) {
            return cached
        }
        let issued = try issueLeaf(for: normalized)
        return leafCache.withLock { cache in
            if let existing = cache.value(for: normalized) {
                return existing
            }
            cache.insert(issued, for: normalized)
            return issued
        }
    }

    private func issueLeaf(for host: String) throws -> LeafCertificate {
        let leafKey = P256.Signing.PrivateKey()
        let publicKey = Certificate.PublicKey(leafKey.publicKey)
        let notValidBefore = Date().addingTimeInterval(-86_400)
        let notValidAfter = notValidBefore.addingTimeInterval(86_400 * Double(Self.leafLifetimeDays))
        let authorityKeyID = try certificate.extensions.subjectKeyIdentifier?.keyIdentifier
        let alternativeName: GeneralName = Self.ipAddressBytes(host).map {
            .ipAddress(ASN1OctetString(contentBytes: ArraySlice($0)))
        } ?? .dnsName(host)
        let leaf = try Certificate(
            version: .v3,
            serialNumber: Self.randomSerialNumber(),
            publicKey: publicKey,
            notValidBefore: notValidBefore,
            notValidAfter: notValidAfter,
            issuer: certificate.subject,
            subject: try DistinguishedName { CommonName(host) },
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames([alternativeName])
                SubjectKeyIdentifier(hash: publicKey)
                AuthorityKeyIdentifier(keyIdentifier: authorityKeyID)
            },
            issuerPrivateKey: Certificate.PrivateKey(key)
        )
        return LeafCertificate(
            certificateChainDER: [Data(try Self.der(leaf)), Data(try Self.der(certificate))],
            privateKeyDER: leafKey.derRepresentation
        )
    }

    static func writePrivately(_ data: Data, to url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    static func der(_ certificate: Certificate) throws -> [UInt8] {
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return serializer.serializedBytes
    }

    static func ipAddressBytes(_ host: String) -> [UInt8]? {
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
