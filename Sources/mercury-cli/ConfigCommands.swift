import Certificates
import Darwin
import Domain
import Foundation
import Persistence

extension MercuryCLI {
    static var configDirectory: URL? {
        ProcessInfo.processInfo.environment["MERCURY_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static var ruleStore: RuleSetStore {
        RuleSetStore(url: configDirectory?.appending(path: "rules.json") ?? RuleSetStore.defaultURL)
    }

    static var networkStore: NetworkSettingsStore {
        NetworkSettingsStore(url: configDirectory?.appending(path: "network.json") ?? NetworkSettingsStore.defaultURL)
    }

    static func runRules(_ arguments: [String]) {
        let store = ruleStore
        switch (arguments.first, arguments.count) {
        case ("list", 1):
            let ruleSet = load { try store.load() }
            for line in ruleLines(ruleSet) {
                writeLine(line, to: .standardOutput)
            }
            if ruleSet.rules.isEmpty && ruleSet.breakpoints.isEmpty && ruleSet.scripts.isEmpty {
                writeLine("chưa có rule nào (\(store.url.path))", to: .standardOutput)
            }
        case ("toggle", 2):
            var ruleSet = load { try store.load() }
            let key = arguments[1]
            let name = toggle(key, in: &ruleSet)
            save { try store.save(ruleSet) }
            writeLine(name, to: .standardOutput)
        case ("export", 2):
            let ruleSet = load { try store.load() }
            write(ruleSet, to: arguments[1])
            writeLine("đã xuất rules ra \(arguments[1])", to: .standardOutput)
        case ("import", 2):
            let ruleSet: RuleSet = read(arguments[1])
            for issue in ruleSet.validationIssues() {
                writeLine("warning: \(issue)", to: .standardError)
            }
            save { try store.save(ruleSet) }
            writeLine("đã nhập \(ruleSet.rules.count) rule, \(ruleSet.breakpoints.count) breakpoint, \(ruleSet.scripts.count) script vào \(store.url.path)", to: .standardOutput)
        default:
            fail(usage, code: 64)
        }
    }

    static func runNetwork(_ arguments: [String]) {
        let store = networkStore
        switch (arguments.first, arguments.count) {
        case ("export", 2):
            let settings = load { try store.load() }
            write(settings, to: arguments[1])
            writeLine("đã xuất network ra \(arguments[1]) (không kèm mật khẩu proxy ngoài)", to: .standardOutput)
        case ("import", 2):
            let settings: NetworkSettings = read(arguments[1])
            save { try store.save(settings) }
            let note = settings.externalProxy?.password == nil ? "" : " (mật khẩu proxy ngoài không được lưu vào file)"
            writeLine("đã nhập network vào \(store.url.path)\(note)", to: .standardOutput)
        default:
            fail(usage, code: 64)
        }
    }

    static func resolvePort(_ arguments: [String]) -> Int {
        var port: Int?
        if !arguments.isEmpty {
            guard arguments.count == 2, arguments[0] == "--port", let value = Int(arguments[1]), (1...65535).contains(value) else {
                fail(usage, code: 64)
            }
            port = value
        }
        let environment = ProcessInfo.processInfo.environment
        return port ?? environment["MERCURY_PORT"].flatMap(Int.init).flatMap { (1...65535).contains($0) ? $0 : nil } ?? 9091
    }

    static func printEnvironment(_ arguments: [String]) {
        let port = resolvePort(arguments)
        do {
            let authority = try CertificateAuthority.loadOrCreate()
            let bundle = try TrustBundle.write(authority: authority)
            let ca = CertificateAuthority.defaultDirectory.appending(path: "ca.pem")
            writeLine(TerminalEnvironment.exports(host: "127.0.0.1", port: port, caPath: ca.path, bundlePath: bundle.path), to: .standardOutput)
        } catch {
            fail("không tạo được CA bundle: \(error)", code: 1)
        }
    }

    static func printProxyHost(_ arguments: [String]) {
        let resolved = resolvePort(arguments)
        let socks = load { try networkStore.load() }.socks
        let socksPort: Int? = socks.isEnabled ? (socks.port.flatMap { $0 == 0 ? nil : $0 } ?? resolved + 1) : nil
        let object: [String: Any] = ["host": "127.0.0.1", "port": resolved, "socksPort": socksPort as Any? ?? NSNull()]
        do {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            writeLine(String(decoding: data, as: UTF8.self), to: .standardOutput)
        } catch {
            fail("không tạo được JSON: \(error)", code: 1)
        }
    }

    static func printInstallInstructions() {
        let text = """
        Các lệnh dưới đây chỉ để bạn tự chạy. mercury không chạy lệnh nào.

        1. Xuất CA:
           mercury ca export ~/mercury-ca.pem

        2. Tin cậy CA trên macOS (cần quyền admin, sửa System keychain):
           sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain ~/mercury-ca.pem

           Gỡ khi không dùng nữa:
           sudo security remove-trusted-cert -d ~/mercury-ca.pem

        3. iOS Simulator đang chạy:
           xcrun simctl keychain booted add-root-cert ~/mercury-ca.pem

        4. Công cụ không dùng keychain:
           export NODE_EXTRA_CA_CERTS=~/mercury-ca.pem
           export SSL_CERT_FILE=~/mercury-ca.pem
           export REQUESTS_CA_BUNDLE=~/mercury-ca.pem
           curl --cacert ~/mercury-ca.pem -x http://127.0.0.1:9091 https://example.com

        5. Thiết bị thật: bật Remote access trong app, đặt proxy của thiết bị trỏ về máy này,
           rồi mở http://mercury.cert/ để tải chứng chỉ và xem hướng dẫn.
        """
        writeLine(text, to: .standardOutput)
    }

    static func ruleLines(_ ruleSet: RuleSet) -> [String] {
        func mark(_ enabled: Bool) -> String { enabled ? "[on] " : "[off]" }
        func describe(_ matcher: RuleMatcher) -> String {
            (matcher.methods.isEmpty ? "" : matcher.methods.joined(separator: ",") + " ") + matcher.pattern
        }
        let rules = ruleSet.rules.map { rule -> String in
            let kind: String = switch rule.action {
            case .mapLocal: "map-local"
            case .mapRemote: "map-remote"
            case .block: "block"
            }
            return "\(mark(rule.isEnabled)) \(rule.id.uuidString)  \(kind)  \(rule.name)  \(describe(rule.matcher))"
        }
        let breakpoints = ruleSet.breakpoints.map {
            "\(mark($0.isEnabled)) \($0.id.uuidString)  breakpoint  \($0.name)  \(describe($0.matcher))"
        }
        let scripts = ruleSet.scripts.map {
            "\(mark($0.isEnabled)) \($0.id.uuidString)  script  \($0.name)  \(describe($0.matcher))"
        }
        return rules + breakpoints + scripts
    }

    static func toggle(_ key: String, in ruleSet: inout RuleSet) -> String {
        let id = UUID(uuidString: key)
        func matches(_ entryID: UUID, _ name: String) -> Bool {
            id.map { $0 == entryID } ?? (name == key)
        }
        let hits = ruleSet.rules.filter { matches($0.id, $0.name) }.count
            + ruleSet.breakpoints.filter { matches($0.id, $0.name) }.count
            + ruleSet.scripts.filter { matches($0.id, $0.name) }.count
        guard hits == 1 else {
            fail(hits == 0 ? "không tìm thấy rule \(key)" : "có \(hits) rule tên \(key), dùng id thay cho tên", code: 1)
        }
        if let index = ruleSet.rules.firstIndex(where: { matches($0.id, $0.name) }) {
            ruleSet.rules[index].isEnabled.toggle()
            return "\(ruleSet.rules[index].name): \(ruleSet.rules[index].isEnabled ? "bật" : "tắt")"
        }
        if let index = ruleSet.breakpoints.firstIndex(where: { matches($0.id, $0.name) }) {
            ruleSet.breakpoints[index].isEnabled.toggle()
            return "\(ruleSet.breakpoints[index].name): \(ruleSet.breakpoints[index].isEnabled ? "bật" : "tắt")"
        }
        let index = ruleSet.scripts.firstIndex { matches($0.id, $0.name) }!
        ruleSet.scripts[index].isEnabled.toggle()
        return "\(ruleSet.scripts[index].name): \(ruleSet.scripts[index].isEnabled ? "bật" : "tắt")"
    }

    static func load<T>(_ work: () throws -> T) -> T {
        do {
            return try work()
        } catch {
            fail("không đọc được cấu hình: \(error)", code: 1)
        }
    }

    static func save(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            fail("không ghi được cấu hình: \(error)", code: 1)
        }
    }

    static func read<T: Decodable>(_ path: String) -> T {
        do {
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        } catch {
            fail("không đọc được \(path): \(error)", code: 1)
        }
    }

    static func write<T: Encodable>(_ value: T, to path: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try encoder.encode(value).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            fail("không ghi được \(path): \(error)", code: 1)
        }
    }
}
