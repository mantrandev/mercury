import Foundation

public protocol ProxyServer: Sendable {
    var events: AsyncStream<FlowEvent> { get }
    func start(host: String, port: Int) async throws -> Int
    func stop() async throws
    func updateSSLHostPatterns(_ patterns: [String]) async
}

extension ProxyServer {
    public func updateSSLHostPatterns(_ patterns: [String]) async {}
}
