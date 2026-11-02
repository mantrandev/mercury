import Darwin
import Foundation

public struct SimulatorDevice: Equatable, Sendable, Identifiable {
    public var id: String { udid }
    public var udid: String
    public var name: String
    public var runtime: String
    public var state: String

    public init(udid: String, name: String, runtime: String, state: String) {
        self.udid = udid
        self.name = name
        self.runtime = runtime
        self.state = state
    }
}

public enum SimulatorList {
    private struct Payload: Decodable {
        struct Device: Decodable {
            var udid: String
            var name: String
            var state: String?
            var isAvailable: Bool?
        }

        var devices: [String: [Device]]
    }

    public static func runtimeName(_ identifier: String) -> String {
        let last = identifier.split(separator: ".").last.map(String.init) ?? identifier
        let parts = last.split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return last }
        return String(platform) + " " + parts.dropFirst().joined(separator: ".")
    }

    public static func parse(_ data: Data) throws -> [SimulatorDevice] {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return payload.devices.keys.sorted(by: >).flatMap { runtime in
            (payload.devices[runtime] ?? [])
                .filter { $0.isAvailable ?? true }
                .map { SimulatorDevice(udid: $0.udid, name: $0.name, runtime: runtimeName(runtime), state: $0.state ?? "") }
        }
    }
}

public struct SimulatorTool: Sendable {
    public static let xcrun = "/usr/bin/xcrun"
    let runner: any CommandRunner

    public init(runner: any CommandRunner = SystemCommandRunner()) {
        self.runner = runner
    }

    public static func listBootedArguments() -> [String] {
        ["simctl", "list", "devices", "booted", "-j"]
    }

    public static func installArguments(udid: String, caFile: URL) -> [String] {
        ["simctl", "keychain", udid, "add-root-cert", caFile.path]
    }

    public func bootedDevices() async throws -> [SimulatorDevice] {
        let output = try await runner.run(Self.xcrun, Self.listBootedArguments())
        return try SimulatorList.parse(Data(output.utf8)).filter { $0.state == "Booted" }
    }

    public func installRootCertificate(udid: String, caFile: URL) async throws {
        _ = try await runner.run(Self.xcrun, Self.installArguments(udid: udid, caFile: caFile))
    }
}

public enum LANAddress {
    public static func ipv4Addresses() -> [(interface: String, address: String)] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        var result: [(String, String)] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !text.hasPrefix("169.254.") else { continue }
            result.append((name, text))
        }
        return result.sorted { rank($0.0) < rank($1.0) || (rank($0.0) == rank($1.0) && $0.0 < $1.0) }
    }

    static func rank(_ interface: String) -> Int {
        if interface.hasPrefix("en") { return 0 }
        if interface.hasPrefix("bridge") { return 2 }
        if interface.hasPrefix("utun") || interface.hasPrefix("ipsec") { return 3 }
        return 1
    }

    public static func primary() -> String? {
        ipv4Addresses().first?.address
    }
}

public struct AndroidDevice: Equatable, Sendable, Identifiable {
    public var id: String { serial }
    public var serial: String
    public var state: String

    public init(serial: String, state: String) {
        self.serial = serial
        self.state = state
    }

    public var isEmulator: Bool { serial.hasPrefix("emulator-") }
}

public enum AndroidDeviceList {
    public static func parse(_ output: String) -> [AndroidDevice] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !text.hasPrefix("List of devices"), !text.hasPrefix("*") else { return nil }
            let parts = text.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard parts.count >= 2 else { return nil }
            return AndroidDevice(serial: parts[0], state: parts[1])
        }
    }
}

public struct AndroidTool: Sendable {
    public static let emulatorHostAddress = "10.0.2.2"
    public static let candidatePaths = [
        "/opt/homebrew/bin/adb",
        "/usr/local/bin/adb",
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Android/sdk/platform-tools/adb").path,
    ]

    public let adbPath: String
    let runner: any CommandRunner

    public init(adbPath: String, runner: any CommandRunner = SystemCommandRunner()) {
        self.adbPath = adbPath
        self.runner = runner
    }

    public static func locate(candidates: [String] = candidatePaths, fileManager: FileManager = .default) -> String? {
        candidates.first { fileManager.isExecutableFile(atPath: $0) }
    }

    public static func setProxyArguments(serial: String, port: Int?) -> [String] {
        ["-s", serial, "shell", "settings", "put", "global", "http_proxy", port.map { emulatorHostAddress + ":" + String($0) } ?? ":0"]
    }

    public func devices() async throws -> [AndroidDevice] {
        AndroidDeviceList.parse(try await runner.run(adbPath, ["devices"]))
    }

    public func setProxy(serial: String, port: Int?) async throws {
        _ = try await runner.run(adbPath, Self.setProxyArguments(serial: serial, port: port))
    }
}
