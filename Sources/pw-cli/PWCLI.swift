import Darwin
import Domain
import Certificates
import Foundation
import ProxyEngine

@main
struct PWCLI {
    struct StartOptions {
        var port: Int
        var sslHosts: [String]
        var rulesPath: String?
    }

    static let usage = """
    usage: pw-cli start --port <n> [--ssl-host <pattern>]... [--ssl-all] [--rules <file.json>]
           pw-cli ca export <path>
    """

    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "start":
            guard let options = parseStart(arguments.dropFirst()) else { fail(usage, code: 64) }
            await start(options)
        case "ca":
            guard arguments.count == 3, arguments[1] == "export" else { fail(usage, code: 64) }
            exportCA(to: arguments[2])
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
        let server = NIOProxyServer(sslProxying: sslProxying, rules: ruleSet)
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
            default:
                return nil
            }
        }
        return port.map { StartOptions(port: $0, sslHosts: sslHosts, rulesPath: rulesPath) }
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
        return flow.failure.map { "\(line) error: \($0)" } ?? line
    }

    static func writeLine(_ text: String, to handle: FileHandle) {
        handle.write(Data((text + "\n").utf8))
    }
}
