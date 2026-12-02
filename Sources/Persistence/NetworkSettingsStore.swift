import Domain
import Foundation
import Security

public struct NetworkSettingsStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Mercury/network.json")
    }

    public static func withoutSecrets(_ settings: NetworkSettings) -> NetworkSettings {
        var copy = settings
        copy.externalProxy?.password = nil
        for index in copy.clientCertificates.indices {
            copy.clientCertificates[index].password = nil
        }
        return copy
    }

    public func load() throws -> NetworkSettings {
        guard FileManager.default.fileExists(atPath: url.path) else { return NetworkSettings() }
        return Self.withoutSecrets(try JSONDecoder().decode(NetworkSettings.self, from: Data(contentsOf: url)))
    }

    public func save(_ settings: NetworkSettings) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(Self.withoutSecrets(settings)).write(to: url, options: .atomic)
    }
}

public enum KeychainError: Error, Equatable {
    case status(OSStatus)
}

public struct KeychainPasswordStore: Sendable {
    public let service: String
    public let account: String

    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    public static let externalProxy = KeychainPasswordStore(service: "dev.mercury.app.external-proxy", account: "default")

    public static func clientCertificate(_ id: UUID) -> KeychainPasswordStore {
        KeychainPasswordStore(service: "dev.mercury.app.client-certificate", account: id.uuidString)
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func read() -> String? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func write(_ password: String?) throws {
        guard let password, !password.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.status(status) }
            return
        }
        let data = Data(password.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError.status(update) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = service.hasSuffix("client-certificate") ? "Mercury client certificate" : "Mercury external proxy"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }
}
