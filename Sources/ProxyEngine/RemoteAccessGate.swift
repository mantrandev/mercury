import Darwin
import Domain
import Foundation
import NIOCore
import os

final class RemoteAccessGate: Sendable {
    struct Verdict: Sendable {
        let ip: String
        let allowed: Bool
    }

    private struct State {
        var settings: RemoteAccessSettings
        var ranges: [IPRange]
        var approved: Set<String> = []
        var denied: Set<String> = []
        var pending: Set<String> = []
    }

    let requests: AsyncStream<RemoteAccessRequest>
    private let continuation: AsyncStream<RemoteAccessRequest>.Continuation
    private let state: OSAllocatedUnfairLock<State>
    private let localCheck = OSAllocatedUnfairLock<@Sendable (String) -> Bool>(initialState: RemoteAccessGate.isLocal)

    init(_ settings: RemoteAccessSettings) {
        (requests, continuation) = AsyncStream.makeStream(of: RemoteAccessRequest.self, bufferingPolicy: .bufferingNewest(64))
        state = OSAllocatedUnfairLock(initialState: State(settings: settings, ranges: settings.allowedClients.compactMap(IPRange.init)))
    }

    var settings: RemoteAccessSettings {
        state.withLock { $0.settings }
    }

    func update(_ settings: RemoteAccessSettings) {
        state.withLock {
            $0.settings = settings
            $0.ranges = settings.allowedClients.compactMap(IPRange.init)
        }
    }

    func approve(_ ip: String) {
        let ip = Self.normalize(ip)
        state.withLock {
            $0.approved.insert(ip)
            $0.denied.remove(ip)
            $0.pending.remove(ip)
        }
    }

    func deny(_ ip: String) {
        let ip = Self.normalize(ip)
        state.withLock {
            $0.denied.insert(ip)
            $0.approved.remove(ip)
            $0.pending.remove(ip)
        }
    }

    func setLocalCheck(_ check: @escaping @Sendable (String) -> Bool) {
        localCheck.withLock { $0 = check }
    }

    func verdict(for address: SocketAddress?) -> Verdict? {
        guard let raw = address?.ipAddress else { return nil }
        let ip = Self.normalize(raw)
        guard !localCheck.withLock({ $0 })(ip) else { return nil }
        let (allowed, ask) = state.withLock { state -> (Bool, Bool) in
            if state.approved.contains(ip) || state.ranges.contains(where: { $0.contains(ip) }) {
                return (true, false)
            }
            let ask = state.settings.isEnabled && state.settings.requireApproval
                && !state.denied.contains(ip) && state.pending.insert(ip).inserted
            return (false, ask)
        }
        if ask {
            continuation.yield(RemoteAccessRequest(ip: ip, requestedAt: Date()))
        }
        return Verdict(ip: ip, allowed: allowed)
    }

    static func normalize(_ ip: String) -> String {
        let lowered = ip.lowercased()
        if lowered.hasPrefix("::ffff:"), IPRange.bytes(of: String(lowered.dropFirst(7)))?.count == 4 {
            return String(lowered.dropFirst(7))
        }
        return lowered
    }

    static func isLocal(_ ip: String) -> Bool {
        if ip.hasPrefix("127.") || ip == "::1" {
            return true
        }
        return localAddresses().contains(ip)
    }

    static func localAddresses() -> Set<String> {
        var result: Set<String> = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return result }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            result.insert(normalize(text.split(separator: "%").first.map(String.init) ?? text))
        }
        return result
    }
}

struct IPRange: Sendable {
    let network: [UInt8]
    let prefix: Int

    init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "/", maxSplits: 1).map(String.init)
        guard let first = parts.first, let bytes = Self.bytes(of: RemoteAccessGate.normalize(first)) else { return nil }
        let maxPrefix = bytes.count * 8
        let prefix = parts.count == 2 ? Int(parts[1]) : maxPrefix
        guard let prefix, (0...maxPrefix).contains(prefix) else { return nil }
        network = bytes
        self.prefix = prefix
    }

    func contains(_ ip: String) -> Bool {
        guard let bytes = Self.bytes(of: ip), bytes.count == network.count else { return false }
        var remaining = prefix
        for index in 0..<bytes.count where remaining > 0 {
            let bits = min(remaining, 8)
            let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - bits))
            if bytes[index] & mask != network[index] & mask {
                return false
            }
            remaining -= bits
        }
        return true
    }

    static func bytes(of ip: String) -> [UInt8]? {
        var v4 = in_addr()
        if inet_pton(AF_INET, ip, &v4) == 1 {
            return withUnsafeBytes(of: &v4) { Array($0) }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, ip, &v6) == 1 {
            return withUnsafeBytes(of: &v6) { Array($0) }
        }
        return nil
    }
}
