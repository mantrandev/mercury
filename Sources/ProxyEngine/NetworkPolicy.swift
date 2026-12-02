import Domain
import Foundation
import NIOSSL
import os

final class NetworkPolicy: Sendable {
    struct Snapshot: Sendable {
        let conditions: [(rule: NetworkConditionRule, matcher: RuleEngine.CompiledMatcher?)]
        let dns: [(pattern: HostPatternList, address: String)]
        let proxy: ExternalProxy?
        let bypass: HostPatternList
        let buckets: BandwidthBuckets
        let identities: ClientIdentities

        func clientTLS(for host: String, alpn: Bool) -> NIOSSLContext? {
            identities.context(for: host, alpn: alpn)
        }

        func bucket(for profile: NetworkProfile, upload: Bool) -> BandwidthBucket? {
            buckets.bucket(for: profile, upload: upload)
        }

        func condition(url: String, method: String) -> NetworkConditionRule? {
            conditions.first { entry in entry.matcher.map { $0.matches(url: url, method: method) } ?? true }?.rule
        }

        func condition(hostURLs: [String]) -> NetworkConditionRule? {
            conditions.first { entry in entry.matcher.map { matcher in hostURLs.contains { matcher.matches(url: $0) } } ?? true }?.rule
        }

        func address(for host: String) -> String? {
            dns.first { $0.pattern.match(host) != nil }?.address
        }

        func externalProxy(for host: String) -> ExternalProxy? {
            guard let proxy, bypass.match(host) == nil else { return nil }
            return proxy
        }
    }

    private let current: OSAllocatedUnfairLock<Snapshot>
    private let settingsBox: OSAllocatedUnfairLock<NetworkSettings>
    private let buckets = BandwidthBuckets()
    private let trustRootsDER: [Data]?

    init(_ settings: NetworkSettings = NetworkSettings(), trustRootsDER: [Data]? = nil) {
        self.trustRootsDER = trustRootsDER
        current = OSAllocatedUnfairLock(initialState: Self.compile(settings, buckets: buckets, previous: nil, trustRootsDER: trustRootsDER))
        settingsBox = OSAllocatedUnfairLock(initialState: settings)
    }

    var clientCertificateIssues: [String] {
        snapshot.identities.issues
    }

    var snapshot: Snapshot {
        current.withLock { $0 }
    }

    var settings: NetworkSettings {
        settingsBox.withLock { $0 }
    }

    func update(_ settings: NetworkSettings) {
        let unchanged = self.settings.clientCertificates == settings.clientCertificates
        let compiled = Self.compile(settings, buckets: buckets, previous: unchanged ? snapshot.identities : nil, trustRootsDER: trustRootsDER)
        current.withLock { $0 = compiled }
        settingsBox.withLock { $0 = settings }
    }

    private static func compile(_ settings: NetworkSettings, buckets: BandwidthBuckets, previous: ClientIdentities?, trustRootsDER: [Data]?) -> Snapshot {
        let proxy = settings.externalProxy.flatMap { $0.isEnabled ? $0 : nil }
        return Snapshot(
            conditions: settings.networkConditions.filter(\.isEnabled).map { (rule: $0, matcher: $0.matcher.map(RuleEngine.CompiledMatcher.init)) },
            dns: settings.dnsOverrides.filter(\.isEnabled).map { (pattern: HostPatternList([$0.hostPattern]), address: $0.address) },
            proxy: proxy,
            bypass: HostPatternList(proxy?.bypassHosts ?? []),
            buckets: buckets,
            identities: previous ?? ClientIdentities(settings.clientCertificates, trustRootsDER: trustRootsDER)
        )
    }
}
