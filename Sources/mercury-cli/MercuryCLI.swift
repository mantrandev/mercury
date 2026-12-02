import Darwin
import Domain
import Certificates
import Foundation
import ProxyEngine

@main
struct MercuryCLI {
    struct StartOptions {
        var port: Int
        var sslHosts: [String]
        var rulesPath: String?
        var network = NetworkSettings()
        var remote = RemoteAccessSettings()
    }

    static let usage = """
    usage: mercury start --port <n> [--ssl-host <pattern>]... [--ssl-all] [--rules <file.json>]
                        [--throttle <3g|edge|lte|loss|down:up:latency:loss>[@<url-pattern>]]...
                        [--dns <host-pattern>=<ip>]... [--upstream-proxy <http|socks5>://[user:pass@]host:port]
                        [--bypass <host-pattern>]... [--socks] [--socks-port <n>] [--reverse <port>=<http(s)://target>]...
                        [--reverse-keep-host] [--remote] [--allow <ip|cidr>]...
                        [--client-cert <host-pattern>=<file.p12>|<cert.pem>:<key.pem>]...
           Mật khẩu proxy ngoài có thể đặt qua biến môi trường MERCURY_UPSTREAM_PROXY_PASSWORD để không lộ trên dòng lệnh.
           Mật khẩu của file client certificate đặt qua biến môi trường MERCURY_CLIENT_CERT_PASSWORD.
           mercury ca export <path>
           mercury ca install-instructions
           mercury rules list
           mercury rules toggle <id|name>
           mercury rules export|import <file.json>
           mercury network export|import <file.json>
           mercury proxy-host [--port <n>]
           mercury env [--port <n>]

    "mercury env" in ra các lệnh export để một cửa sổ terminal đi qua proxy. Dùng: eval "$(mercury env)"

    rules/network đọc và ghi trong ~/Library/Application Support/Mercury (đổi thư mục bằng MERCURY_CONFIG_DIR).
    App Mercury đang chạy theo dõi rules.json và network.json, nên tự nạp lại khi file đổi.
    Một tiến trình "mercury start" đang chạy thì KHÔNG tự nạp lại, phải khởi động lại.
    """

    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "start":
            guard let options = parseStart(arguments.dropFirst()) else { fail(usage, code: 64) }
            await start(options)
        case "ca":
            if arguments.count == 2, arguments[1] == "install-instructions" {
                printInstallInstructions()
                return
            }
            guard arguments.count == 3, arguments[1] == "export" else { fail(usage, code: 64) }
            exportCA(to: arguments[2])
        case "rules":
            runRules(Array(arguments.dropFirst()))
        case "network":
            runNetwork(Array(arguments.dropFirst()))
        case "proxy-host":
            printProxyHost(Array(arguments.dropFirst()))
        case "env":
            printEnvironment(Array(arguments.dropFirst()))
        default:
            fail(usage, code: 64)
        }
    }

    static func start(_ options: StartOptions) async {
        var sslProxying: SSLProxyingConfiguration?
        if !options.sslHosts.isEmpty {
            do {
                sslProxying = SSLProxyingConfiguration(hostPatterns: options.sslHosts, certificates: try CertificateAuthority.loadOrCreate())
            } catch {
                fail("failed to load CA: \(error)", code: 1)
            }
        }
        var ruleSet = RuleSet()
        if let rulesPath = options.rulesPath {
            do {
                ruleSet = try JSONDecoder().decode(RuleSet.self, from: Data(contentsOf: URL(fileURLWithPath: rulesPath)))
            } catch {
                fail("failed to load rules: \(error)", code: 1)
            }
        }
        let server = NIOProxyServer(sslProxying: sslProxying, rules: ruleSet, network: options.network, remoteAccess: options.remote)
        let boundPort: Int
        do {
            boundPort = try await server.start(host: "127.0.0.1", port: options.port)
        } catch {
            fail("failed to start: \(error)", code: 1)
        }
        writeLine("listening on 127.0.0.1:\(boundPort)", to: .standardOutput)
        if ruleSet.breakpoints.contains(where: \.isEnabled) {
            writeLine("warning: breakpoint không hỗ trợ trong CLI, request khớp sẽ đi tiếp không sửa", to: .standardError)
            Task {
                for await hit in server.breakpointHits {
                    await server.resolveBreakpoint(hit.id, .continueUnchanged)
                }
            }
        }
        for issue in ruleSet.validationIssues() {
            writeLine("warning: bỏ qua \(issue)", to: .standardError)
        }
        if !ruleSet.rules.isEmpty || ruleSet.allowListEnabled {
            writeLine("rules: \(ruleSet.rules.filter { $0.isEnabled && $0.validationIssue == nil }.count) enabled, allow list \(ruleSet.allowListEnabled ? "on" : "off")", to: .standardOutput)
        }
        for line in await networkSummary(options.network, server: server) {
            writeLine(line, to: .standardOutput)
        }
        if options.remote.isEnabled {
            let allowed = options.remote.allowedClients.isEmpty ? "chưa có" : options.remote.allowedClients.joined(separator: ", ")
            writeLine("remote: nghe 0.0.0.0:\(boundPort), thiết bị được phép: \(allowed), trang cert: http://mercury.cert/", to: .standardOutput)
            Task {
                for await request in server.remoteAccessRequests {
                    writeLine("remote: thiết bị \(request.ip) xin dùng proxy, đã từ chối (thêm --allow \(request.ip) để cho phép)", to: .standardError)
                }
            }
        }
        if !ruleSet.scripts.isEmpty {
            writeLine("scripts: \(ruleSet.scripts.filter { $0.isEnabled && $0.validationIssue == nil }.count) enabled", to: .standardOutput)
        }
        if !options.sslHosts.isEmpty {
            writeLine("ssl proxying: \(options.sslHosts.joined(separator: ", "))", to: .standardOutput)
        }

        let signalSources = [SIGINT, SIGTERM].map { signalNumber in
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                Task { try? await server.stop() }
            }
            source.resume()
            return source
        }

        for await event in server.events {
            if case .completed(let flow) = event {
                writeLine(line(for: flow), to: .standardOutput)
            }
        }
        signalSources.forEach { $0.cancel() }
    }

    static func networkSummary(_ network: NetworkSettings, server: NIOProxyServer) async -> [String] {
        var lines: [String] = []
        for rule in network.networkConditions {
            let profile = rule.profile
            let speed = "\(profile.downloadKbps.map(String.init) ?? "∞")/\(profile.uploadKbps.map(String.init) ?? "∞") kbps"
            lines.append("throttle \(profile.name): \(speed), \(profile.latencyMs)ms, \(profile.packetLossPercent)% loss, \(rule.matcher?.pattern ?? "mọi request")")
        }
        for entry in network.dnsOverrides {
            lines.append("dns: \(entry.hostPattern) → \(entry.address)")
        }
        if let proxy = network.externalProxy {
            let bypass = proxy.bypassHosts.isEmpty ? "" : ", bypass \(proxy.bypassHosts.joined(separator: ", "))"
            lines.append("upstream proxy: \(proxy.kind.rawValue)://\(proxy.host):\(proxy.port)\(proxy.username == nil ? "" : " (auth)")\(bypass)")
        }
        if network.socks.isEnabled {
            if let port = await server.socksPort {
                lines.append("socks5 on 127.0.0.1:\(port)")
            } else {
                lines.append("socks5: không mở được cổng")
            }
        }
        for rule in network.reverseProxies {
            if let port = await server.reverseProxyPort(for: rule.id) {
                lines.append("reverse 127.0.0.1:\(port) → \(rule.target)")
            } else {
                lines.append("reverse \(rule.listenPort) → \(rule.target): không mở được cổng")
            }
        }
        return lines
    }

    static func parseThrottle(_ value: String) -> NetworkConditionRule? {
        let parts = value.split(separator: "@", maxSplits: 1).map(String.init)
        guard let spec = parts.first else { return nil }
        let profile: NetworkProfile
        switch spec.lowercased() {
        case "3g":
            profile = .threeG
        case "edge":
            profile = .edge
        case "lte":
            profile = .lte
        case "loss":
            profile = .fullLoss
        default:
            let fields = spec.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { return nil }
            func rate(_ text: String) -> Int?? {
                if text.isEmpty { return .some(nil) }
                guard let number = Int(text), number > 0 else { return nil }
                return .some(number)
            }
            guard let down = rate(fields[0]), let up = rate(fields[1]),
                  let latency = Int(fields[2].isEmpty ? "0" : fields[2]), latency >= 0,
                  let loss = Double(fields[3].isEmpty ? "0" : fields[3]), (0...100).contains(loss) else { return nil }
            profile = NetworkProfile(name: spec, downloadKbps: down, uploadKbps: up, latencyMs: latency, packetLossPercent: loss)
        }
        let matcher = parts.count == 2 && !parts[1].isEmpty ? RuleMatcher(pattern: parts[1]) : nil
        return NetworkConditionRule(name: profile.name, matcher: matcher, profile: profile)
    }

    static func parseUpstreamProxy(_ value: String) -> ExternalProxy? {
        guard let components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty, let port = components.port, (1...65535).contains(port) else { return nil }
        let kind: ExternalProxyKind
        switch scheme {
        case "http":
            kind = .http
        case "socks5", "socks5h":
            kind = .socks5
        default:
            return nil
        }
        let password = components.password ?? (components.user == nil ? nil : ProcessInfo.processInfo.environment["MERCURY_UPSTREAM_PROXY_PASSWORD"])
        return ExternalProxy(kind: kind, host: host, port: port, username: components.user, password: password)
    }

    static func exportCA(to path: String) {
        do {
            let authority = try CertificateAuthority.loadOrCreate()
            let url = URL(fileURLWithPath: path)
            try authority.certificatePEM.write(to: url, atomically: true, encoding: .utf8)
            writeLine("wrote CA certificate to \(url.path)", to: .standardOutput)
        } catch {
            fail("failed to export CA: \(error)", code: 1)
        }
    }

    static func parseStart(_ arguments: ArraySlice<String>) -> StartOptions? {
        var port: Int?
        var sslHosts: [String] = []
        var rulesPath: String?
        var network = NetworkSettings()
        var bypass: [String] = []
        var remote = RemoteAccessSettings()
        var keepHost = false
        var remaining = arguments[...]
        while let flag = remaining.popFirst() {
            switch flag {
            case "--port":
                guard let value = remaining.popFirst(), let parsed = Int(value), (0...65535).contains(parsed) else { return nil }
                port = parsed
            case "--ssl-host":
                guard let value = remaining.popFirst(), !value.isEmpty else { return nil }
                sslHosts.append(value)
            case "--ssl-all":
                sslHosts.append("*")
            case "--rules":
                guard let value = remaining.popFirst(), !value.isEmpty else { return nil }
                rulesPath = value
            case "--throttle":
                guard let value = remaining.popFirst(), let rule = parseThrottle(value) else { return nil }
                network.networkConditions.append(rule)
            case "--dns":
                guard let value = remaining.popFirst() else { return nil }
                let pair = value.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty else { return nil }
                network.dnsOverrides.append(DNSOverride(hostPattern: pair[0], address: pair[1]))
            case "--client-cert":
                guard let value = remaining.popFirst() else { return nil }
                let pair = value.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty else { return nil }
                let files = pair[1].split(separator: ":", maxSplits: 1).map(String.init)
                let certificate = ClientCertificate(
                    hostPattern: pair[0],
                    certificatePath: files[0],
                    keyPath: files.count == 2 ? files[1] : nil,
                    password: ProcessInfo.processInfo.environment["MERCURY_CLIENT_CERT_PASSWORD"]
                )
                if let issue = ClientCertificateValidator.issue(certificate) { fail("client certificate \(pair[0]): \(issue)", code: 64) }
                network.clientCertificates.append(certificate)
            case "--upstream-proxy":
                guard let value = remaining.popFirst(), let proxy = parseUpstreamProxy(value) else { return nil }
                network.externalProxy = proxy
            case "--bypass":
                guard let value = remaining.popFirst(), !value.isEmpty else { return nil }
                bypass.append(value)
            case "--reverse-keep-host":
                keepHost = true
            case "--remote":
                remote.isEnabled = true
            case "--allow":
                guard let value = remaining.popFirst(), !value.isEmpty else { return nil }
                remote.allowedClients.append(value)
            case "--socks":
                network.socks.isEnabled = true
            case "--socks-port":
                guard let value = remaining.popFirst(), let parsed = Int(value), (0...65535).contains(parsed) else { return nil }
                network.socks = SOCKSSettings(isEnabled: true, port: parsed)
            case "--reverse":
                guard let value = remaining.popFirst() else { return nil }
                let pair = value.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2, let listen = Int(pair[0]), (0...65535).contains(listen) else { return nil }
                let rule = ReverseProxyRule(listenPort: listen, target: pair[1])
                guard let url = URL(string: rule.target), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
                network.reverseProxies.append(rule)
            default:
                return nil
            }
        }
        if keepHost {
            for index in network.reverseProxies.indices {
                network.reverseProxies[index].preserveHostHeader = true
            }
        }
        if !bypass.isEmpty {
            guard network.externalProxy != nil else { return nil }
            network.externalProxy?.bypassHosts = bypass
        }
        return port.map { StartOptions(port: $0, sslHosts: sslHosts, rulesPath: rulesPath, network: network, remote: remote) }
    }

    static func fail(_ message: String, code: Int32) -> Never {
        writeLine(message, to: .standardError)
        exit(code)
    }

    static func line(for flow: Flow) -> String {
        let status = flow.response.map { String($0.statusCode) } ?? "-"
        let target = flow.request.rawURL ?? flow.request.url.absoluteString
        let bytes = flow.reason == .tunneledNotInSSLList
            ? "\(flow.requestBodyBytes)B up \(flow.responseBodyBytes)B down"
            : "\(flow.responseBodyBytes)B"
        var line = "\(flow.request.method) \(target) \(status) \(flow.durationMilliseconds)ms \(bytes)"
        switch flow.reason {
        case .decrypted:
            line += " decrypted"
        case .tunneledNotInSSLList:
            line += " tunnel"
        default:
            break
        }
        if let client = flow.client {
            line += " [\(client.name) \(client.pid)]"
        }
        let logs = flow.scriptLogs.map { "\n  console: \($0)" }.joined()
        return (flow.failure.map { "\(line) error: \($0)" } ?? line) + logs
    }

    static func writeLine(_ text: String, to handle: FileHandle) {
        handle.write(Data((text + "\n").utf8))
    }
}
