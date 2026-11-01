import Foundation

public struct ProxyEndpoint: Sendable, Equatable, Codable {
    public var enabled: Bool
    public var host: String
    public var port: Int

    public init(enabled: Bool, host: String, port: Int) {
        self.enabled = enabled
        self.host = host
        self.port = port
    }

    public static let disabled = ProxyEndpoint(enabled: false, host: "", port: 0)

    public func points(toHost host: String, port: Int) -> Bool {
        enabled && self.port == port && Self.sameHost(self.host, host)
    }

    static func sameHost(_ lhs: String, _ rhs: String) -> Bool {
        let loopback: Set<String> = ["127.0.0.1", "localhost", "::1"]
        let a = lhs.lowercased()
        let b = rhs.lowercased()
        return a == b || (loopback.contains(a) && loopback.contains(b))
    }
}

public struct ServiceProxyState: Sendable, Equatable, Codable {
    public var service: String
    public var http: ProxyEndpoint
    public var https: ProxyEndpoint
    public var bypass: [String]

    public init(service: String, http: ProxyEndpoint, https: ProxyEndpoint, bypass: [String]) {
        self.service = service
        self.http = http
        self.https = https
        self.bypass = bypass
    }
}

public struct SystemProxyState: Sendable, Equatable, Codable {
    public var services: [ServiceProxyState]

    public init(services: [ServiceProxyState]) {
        self.services = services
    }

    public func points(toHost host: String, port: Int) -> Bool {
        !services.isEmpty && services.allSatisfy {
            $0.http.points(toHost: host, port: port) && $0.https.points(toHost: host, port: port)
        }
    }

    public func withoutEndpoints(pointingToHost host: String, port: Int) -> SystemProxyState {
        SystemProxyState(services: services.map { service in
            var copy = service
            if copy.http.points(toHost: host, port: port) { copy.http.enabled = false }
            if copy.https.points(toHost: host, port: port) { copy.https.enabled = false }
            return copy
        })
    }
}

public protocol SystemProxyController: Sendable {
    func currentState() async throws -> SystemProxyState
    func enable(host: String, port: Int, bypass: [String]) async throws
    func restore(_ previous: SystemProxyState) async throws
}
