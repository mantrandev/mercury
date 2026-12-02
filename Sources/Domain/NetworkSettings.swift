import Foundation

public struct NetworkProfile: Sendable, Equatable, Codable {
    public var name: String
    public var downloadKbps: Int?
    public var uploadKbps: Int?
    public var latencyMs: Int
    public var packetLossPercent: Double

    public init(name: String, downloadKbps: Int? = nil, uploadKbps: Int? = nil, latencyMs: Int = 0, packetLossPercent: Double = 0) {
        self.name = name
        self.downloadKbps = downloadKbps
        self.uploadKbps = uploadKbps
        self.latencyMs = latencyMs
        self.packetLossPercent = packetLossPercent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Custom"
        downloadKbps = try container.decodeIfPresent(Int.self, forKey: .downloadKbps)
        uploadKbps = try container.decodeIfPresent(Int.self, forKey: .uploadKbps)
        latencyMs = try container.decodeIfPresent(Int.self, forKey: .latencyMs) ?? 0
        packetLossPercent = try container.decodeIfPresent(Double.self, forKey: .packetLossPercent) ?? 0
    }

    public static let threeG = NetworkProfile(name: "3G", downloadKbps: 780, uploadKbps: 330, latencyMs: 100)
    public static let edge = NetworkProfile(name: "Edge", downloadKbps: 240, uploadKbps: 200, latencyMs: 400)
    public static let lte = NetworkProfile(name: "LTE", downloadKbps: 10_000, uploadKbps: 5_000, latencyMs: 50)
    public static let fullLoss = NetworkProfile(name: "100% Loss", latencyMs: 0, packetLossPercent: 100)
    public static let presets: [NetworkProfile] = [threeG, edge, lte, fullLoss]
}

public struct NetworkConditionRule: Identifiable, Sendable, Equatable, Codable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var matcher: RuleMatcher?
    public var profile: NetworkProfile

    public init(id: UUID = UUID(), name: String, isEnabled: Bool = true, matcher: RuleMatcher? = nil, profile: NetworkProfile) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.matcher = matcher
        self.profile = profile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Network condition"
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        matcher = try container.decodeIfPresent(RuleMatcher.self, forKey: .matcher)
        profile = try container.decode(NetworkProfile.self, forKey: .profile)
    }
}

public struct DNSOverride: Identifiable, Sendable, Equatable, Codable {
    public var id: UUID
    public var isEnabled: Bool
    public var hostPattern: String
    public var address: String

    public init(id: UUID = UUID(), isEnabled: Bool = true, hostPattern: String, address: String) {
        self.id = id
        self.isEnabled = isEnabled
        self.hostPattern = hostPattern
        self.address = address
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        hostPattern = try container.decode(String.self, forKey: .hostPattern)
        address = try container.decode(String.self, forKey: .address)
    }
}

public enum ExternalProxyKind: String, Sendable, Codable {
    case http
    case socks5
}

public struct ExternalProxy: Sendable, Equatable, Codable {
    public var isEnabled: Bool
    public var kind: ExternalProxyKind
    public var host: String
    public var port: Int
    public var username: String?
    public var password: String?
    public var bypassHosts: [String]

    public init(
        isEnabled: Bool = true,
        kind: ExternalProxyKind,
        host: String,
        port: Int,
        username: String? = nil,
        password: String? = nil,
        bypassHosts: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.bypassHosts = bypassHosts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        kind = try container.decodeIfPresent(ExternalProxyKind.self, forKey: .kind) ?? .http
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        username = try container.decodeIfPresent(String.self, forKey: .username)
        password = try container.decodeIfPresent(String.self, forKey: .password)
        bypassHosts = try container.decodeIfPresent([String].self, forKey: .bypassHosts) ?? []
    }
}

public struct SOCKSSettings: Sendable, Equatable, Codable {
    public var isEnabled: Bool
    public var port: Int?

    public init(isEnabled: Bool = false, port: Int? = nil) {
        self.isEnabled = isEnabled
        self.port = port
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        port = try container.decodeIfPresent(Int.self, forKey: .port)
    }
}

public struct ReverseProxyRule: Identifiable, Sendable, Equatable, Codable {
    public var id: UUID
    public var isEnabled: Bool
    public var listenPort: Int
    public var target: String
    public var preserveHostHeader: Bool

    public init(id: UUID = UUID(), isEnabled: Bool = true, listenPort: Int, target: String, preserveHostHeader: Bool = false) {
        self.id = id
        self.isEnabled = isEnabled
        self.listenPort = listenPort
        self.target = target
        self.preserveHostHeader = preserveHostHeader
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        listenPort = try container.decode(Int.self, forKey: .listenPort)
        target = try container.decode(String.self, forKey: .target)
        preserveHostHeader = try container.decodeIfPresent(Bool.self, forKey: .preserveHostHeader) ?? false
    }
}

public struct ClientCertificate: Identifiable, Sendable, Equatable, Codable {
    public var id: UUID
    public var isEnabled: Bool
    public var hostPattern: String
    public var certificatePath: String
    public var keyPath: String?
    public var password: String?

    public init(id: UUID = UUID(), isEnabled: Bool = true, hostPattern: String, certificatePath: String, keyPath: String? = nil, password: String? = nil) {
        self.id = id
        self.isEnabled = isEnabled
        self.hostPattern = hostPattern
        self.certificatePath = certificatePath
        self.keyPath = keyPath
        self.password = password
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        hostPattern = try container.decode(String.self, forKey: .hostPattern)
        certificatePath = try container.decode(String.self, forKey: .certificatePath)
        keyPath = try container.decodeIfPresent(String.self, forKey: .keyPath)
        password = try container.decodeIfPresent(String.self, forKey: .password)
    }

    public var isPKCS12: Bool {
        let lower = certificatePath.lowercased()
        return lower.hasSuffix(".p12") || lower.hasSuffix(".pfx")
    }

    public var validationIssue: String? {
        if hostPattern.trimmingCharacters(in: .whitespaces).isEmpty { return "Chưa nhập host" }
        if certificatePath.isEmpty { return "Chưa chọn file chứng chỉ" }
        if !isPKCS12, (keyPath ?? "").isEmpty { return "File PEM cần thêm file private key" }
        return nil
    }
}

public struct NetworkSettings: Sendable, Equatable, Codable {
    public var networkConditions: [NetworkConditionRule]
    public var dnsOverrides: [DNSOverride]
    public var externalProxy: ExternalProxy?
    public var socks: SOCKSSettings
    public var reverseProxies: [ReverseProxyRule]
    public var clientCertificates: [ClientCertificate]

    public init(
        networkConditions: [NetworkConditionRule] = [],
        dnsOverrides: [DNSOverride] = [],
        externalProxy: ExternalProxy? = nil,
        socks: SOCKSSettings = SOCKSSettings(),
        reverseProxies: [ReverseProxyRule] = [],
        clientCertificates: [ClientCertificate] = []
    ) {
        self.networkConditions = networkConditions
        self.dnsOverrides = dnsOverrides
        self.externalProxy = externalProxy
        self.socks = socks
        self.reverseProxies = reverseProxies
        self.clientCertificates = clientCertificates
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clientCertificates = try container.decodeIfPresent([ClientCertificate].self, forKey: .clientCertificates) ?? []
        networkConditions = try container.decodeIfPresent([NetworkConditionRule].self, forKey: .networkConditions) ?? []
        dnsOverrides = try container.decodeIfPresent([DNSOverride].self, forKey: .dnsOverrides) ?? []
        externalProxy = try container.decodeIfPresent(ExternalProxy.self, forKey: .externalProxy)
        socks = try container.decodeIfPresent(SOCKSSettings.self, forKey: .socks) ?? SOCKSSettings()
        reverseProxies = try container.decodeIfPresent([ReverseProxyRule].self, forKey: .reverseProxies) ?? []
    }
}
