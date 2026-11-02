import Darwin
import Domain
import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import os
import X509

final class TLSInterceptor: Sendable {
    static let contextCacheCapacity = 512

    private let patternList: OSAllocatedUnfairLock<HostPatternList>
    let upstreamContext: NIOSSLContext
    let upstreamContextALPN: NIOSSLContext
    let customRoots: [Certificate]?
    private let certificates: any LeafCertificateProvider
    private let serverContexts = OSAllocatedUnfairLock(initialState: LRUCache<String, NIOSSLContext>(capacity: contextCacheCapacity))

    init(configuration: SSLProxyingConfiguration) throws {
        patternList = OSAllocatedUnfairLock(initialState: HostPatternList(configuration.hostPatterns))
        certificates = configuration.certificates
        var client = TLSConfiguration.makeClientConfiguration()
        client.applicationProtocols = ["http/1.1"]
        if let roots = configuration.upstreamTrustRootsDER {
            client.trustRoots = .certificates(try roots.map { try NIOSSLCertificate(bytes: Array($0), format: .der) })
            customRoots = try roots.map { try Certificate(derEncoded: Array($0)) }
        } else {
            customRoots = nil
        }
        upstreamContext = try NIOSSLContext(configuration: client)
        var alpnClient = client
        alpnClient.applicationProtocols = ["h2", "http/1.1"]
        upstreamContextALPN = try NIOSSLContext(configuration: alpnClient)
    }

    var patterns: HostPatternList {
        patternList.withLock { $0 }
    }

    func updatePatterns(_ patterns: [String]) {
        patternList.withLock { $0 = HostPatternList(patterns) }
    }

    func serverContext(for host: String, on eventLoop: EventLoop) -> EventLoopFuture<NIOSSLContext> {
        let key = host.lowercased()
        if let cached = serverContexts.withLock({ $0.value(for: key) }) {
            return eventLoop.makeSucceededFuture(cached)
        }
        return NIOThreadPool.singleton.runIfActive(eventLoop: eventLoop) {
            try self.makeServerContext(for: key)
        }
    }

    private func makeServerContext(for key: String) throws -> NIOSSLContext {
        let leaf = try certificates.leafCertificate(for: key)
        var server = TLSConfiguration.makeServerConfiguration(
            certificateChain: try leaf.certificateChainDER.map { .certificate(try NIOSSLCertificate(bytes: Array($0), format: .der)) },
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(leaf.privateKeyDER), format: .der))
        )
        server.applicationProtocols = ["h2", "http/1.1"]
        let created = try NIOSSLContext(configuration: server)
        return serverContexts.withLock { cache in
            if let existing = cache.value(for: key) {
                return existing
            }
            cache.insert(created, for: key)
            return created
        }
    }

    static func isIPAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }

    static func isTLSError(_ error: Error) -> Bool {
        error is NIOSSLError || error is BoringSSLError || error is NIOSSLExtraError || error is UpstreamTLSFailure
    }
}
