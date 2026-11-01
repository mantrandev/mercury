import Domain
import Foundation
import Security

public struct CertificateTrustTool: Sendable {
    public static let tool = "/usr/bin/security"
    private let runner: any CommandRunner
    private let loginKeychain: URL

    public init(runner: any CommandRunner = SystemCommandRunner(), loginKeychain: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Keychains/login.keychain-db")) {
        self.runner = runner
        self.loginKeychain = loginKeychain
    }

    public func trustArguments(caFile: URL) -> [String] {
        ["add-trusted-cert", "-r", "trustRoot", "-k", loginKeychain.path, caFile.path]
    }

    public func untrustArguments(caFile: URL) -> [String] {
        ["remove-trusted-cert", caFile.path]
    }

    public func trust(caFile: URL) async throws {
        _ = try await runner.run(Self.tool, trustArguments(caFile: caFile))
    }

    public func untrust(caFile: URL) async throws {
        _ = try await runner.run(Self.tool, untrustArguments(caFile: caFile))
    }

    public static func isTrusted(leaf: LeafCertificate, host: String) -> Bool {
        let certificates = leaf.certificateChainDER.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !certificates.isEmpty else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certificates as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess, let trust else {
            return false
        }
        SecTrustSetNetworkFetchAllowed(trust, false)
        return SecTrustEvaluateWithError(trust, nil)
    }
}
