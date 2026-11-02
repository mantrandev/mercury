import Darwin
import Domain
import Foundation
import NIOCore
import NIOPosix
import os

final class ClientAppResolver: Sendable {
    static let portCacheLifetime: TimeInterval = 3
    static let recentPidLimit = 16

    private struct PortKey: Hashable {
        let client: UInt16
        let proxy: UInt16
    }

    struct BundleInfo: Sendable, Equatable {
        let name: String
        let bundleIdentifier: String?
        let bundlePath: String?
    }

    private struct State {
        var ports: [PortKey: (pid: pid_t, seen: Date)] = [:]
        var recentPids: [pid_t] = []
        var bundles = LRUCache<String, BundleInfo>(capacity: 256)
        var fullScans = 0
        var processInspections = 0
    }

    var scanStats: (fullScans: Int, processInspections: Int) {
        state.withLock { ($0.fullScans, $0.processInspections) }
    }

    private static let logger = Logger(subsystem: "proxy_woman", category: "ClientAppResolver")
    private let state = OSAllocatedUnfairLock(initialState: State())

    func resolve(clientPort: Int, proxyPort: Int, on eventLoop: EventLoop) -> EventLoopFuture<ClientApp?> {
        NIOThreadPool.singleton.runIfActive(eventLoop: eventLoop) {
            self.lookup(clientPort: UInt16(truncatingIfNeeded: clientPort), proxyPort: UInt16(truncatingIfNeeded: proxyPort))
        }
    }

    func lookup(clientPort: UInt16, proxyPort: UInt16) -> ClientApp? {
        guard let pid = findPid(key: PortKey(client: clientPort, proxy: proxyPort)) else {
            Self.logger.debug("no process found for client port \(clientPort)")
            return nil
        }
        return app(for: pid)
    }

    private func findPid(key: PortKey) -> pid_t? {
        let now = Date()
        let cached = state.withLock { state -> pid_t? in
            state.ports = state.ports.filter { now.timeIntervalSince($0.value.seen) < Self.portCacheLifetime }
            return state.ports[key]?.pid
        }
        if let cached {
            return cached
        }
        for pid in state.withLock({ $0.recentPids }) where record(pid: pid, proxyPort: key.proxy, now: now).contains(key.client) {
            remember(pid)
            return pid
        }
        var found: pid_t?
        state.withLock { $0.fullScans += 1 }
        for pid in Self.allPids() where record(pid: pid, proxyPort: key.proxy, now: now).contains(key.client) {
            found = pid
        }
        if let found {
            remember(found)
        }
        return found
    }

    private func record(pid: pid_t, proxyPort: UInt16, now: Date) -> [UInt16] {
        state.withLock { $0.processInspections += 1 }
        let ports = Self.clientPorts(of: pid, connectedTo: proxyPort)
        guard !ports.isEmpty else { return [] }
        state.withLock { state in
            for port in ports {
                state.ports[PortKey(client: port, proxy: proxyPort)] = (pid, now)
            }
        }
        return ports
    }

    private func remember(_ pid: pid_t) {
        state.withLock { state in
            state.recentPids.removeAll { $0 == pid }
            state.recentPids.insert(pid, at: 0)
            if state.recentPids.count > Self.recentPidLimit {
                state.recentPids.removeLast()
            }
        }
    }

    private func app(for pid: pid_t) -> ClientApp {
        guard let path = Self.executablePath(of: pid) else {
            return ClientApp(pid: pid, name: Self.processName(of: pid) ?? "pid \(pid)")
        }
        let info = state.withLock { $0.bundles.value(for: path) } ?? {
            let computed = Self.bundleInfo(forExecutable: path)
            state.withLock { $0.bundles.insert(computed, for: path) }
            return computed
        }()
        return ClientApp(
            pid: pid,
            name: info.name,
            bundleIdentifier: info.bundleIdentifier,
            bundlePath: info.bundlePath,
            executablePath: path
        )
    }

    private static func allPids() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        return pids.prefix(Int(max(count, 0))).filter { $0 > 0 }
    }

    private static func clientPorts(of pid: pid_t, connectedTo proxyPort: UInt16) -> [UInt16] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let filled = fds.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        var ports: [UInt16] = []
        for fd in fds.prefix(Int(max(filled, 0)) / MemoryLayout<proc_fdinfo>.stride)
        where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let read = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
            guard read == Int32(MemoryLayout<socket_fdinfo>.size), info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let endpoints = info.psi.soi_proto.pri_tcp.tcpsi_ini
            let local = UInt16(bigEndian: UInt16(truncatingIfNeeded: endpoints.insi_lport))
            let foreign = UInt16(bigEndian: UInt16(truncatingIfNeeded: endpoints.insi_fport))
            if foreign == proxyPort && local != proxyPort {
                ports.append(local)
            }
        }
        return ports
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return Self.string(fromNullTerminated: buffer)
    }

    private static func processName(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return Self.string(fromNullTerminated: buffer)
    }

    private static func string(fromNullTerminated buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func bundleInfo(forExecutable path: String) -> BundleInfo {
        let components = URL(fileURLWithPath: path).pathComponents
        let appIndices = components.indices.filter { components[$0].hasSuffix(".app") }
        guard let outer = appIndices.first, let inner = appIndices.last else {
            return BundleInfo(name: URL(fileURLWithPath: path).lastPathComponent, bundleIdentifier: nil, bundlePath: nil)
        }
        let bundlePath = NSString.path(withComponents: Array(components[...outer]))
        let plistURL = URL(fileURLWithPath: bundlePath).appending(path: "Contents/Info.plist")
        let plist = (try? Data(contentsOf: plistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        return BundleInfo(
            name: String(components[inner].dropLast(".app".count)),
            bundleIdentifier: plist?["CFBundleIdentifier"] as? String,
            bundlePath: bundlePath
        )
    }
}
