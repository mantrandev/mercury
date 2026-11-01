import Domain
import Foundation

public enum NetworkSetupParser {
    public static func enabledServices(from output: String) -> [String] {
        output
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.hasPrefix("An asterisk") && !$0.hasPrefix("*") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    public static func endpoint(from output: String) -> ProxyEndpoint {
        var enabled = false
        var host = ""
        var port = 0
        for line in output.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "Enabled": enabled = value == "Yes"
            case "Server": host = value
            case "Port": port = Int(value) ?? 0
            default: break
            }
        }
        return ProxyEndpoint(enabled: enabled, host: host, port: port)
    }

    public static func bypassDomains(from output: String) -> [String] {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(where: { $0.hasPrefix("There aren't any bypass domains") }) { return [] }
        return lines.filter { !$0.isEmpty }
    }
}

public enum NetworkSetupCommands {
    public static let tool = "/usr/sbin/networksetup"

    static func command(_ arguments: [String]) -> String {
        ([tool] + arguments).map(ShellQuoting.quote).joined(separator: " ")
    }

    static func bypassArguments(_ bypass: [String]) -> [String] {
        let cleaned = bypass.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return cleaned.isEmpty ? ["Empty"] : cleaned
    }

    public static func enable(services: [String], host: String, port: Int, bypass: [String]) -> String {
        services.flatMap { service -> [String] in
            [
                command(["-setwebproxy", service, host, String(port)]),
                command(["-setsecurewebproxy", service, host, String(port)]),
                command(["-setproxybypassdomains", service] + bypassArguments(bypass)),
                command(["-setwebproxystate", service, "on"]),
                command(["-setsecurewebproxystate", service, "on"]),
            ]
        }
        .joined(separator: " && ")
    }

    public static func restore(_ state: SystemProxyState) -> String {
        state.services.flatMap { service -> [String] in
            var commands: [String] = []
            commands += endpointCommands(set: "-setwebproxy", toggle: "-setwebproxystate", service: service.service, endpoint: service.http)
            commands += endpointCommands(set: "-setsecurewebproxy", toggle: "-setsecurewebproxystate", service: service.service, endpoint: service.https)
            commands.append(command(["-setproxybypassdomains", service.service] + bypassArguments(service.bypass)))
            return commands
        }
        .joined(separator: " && ")
    }

    static func endpointCommands(set: String, toggle: String, service: String, endpoint: ProxyEndpoint) -> [String] {
        var commands: [String] = []
        if !endpoint.host.isEmpty && endpoint.port > 0 {
            commands.append(command([set, service, endpoint.host, String(endpoint.port)]))
        }
        commands.append(command([toggle, service, endpoint.enabled ? "on" : "off"]))
        return commands
    }
}

public struct NetworkSetupController: SystemProxyController {
    public static let prompt = "proxy_woman cần quyền admin để đổi system proxy."
    private let runner: any CommandRunner

    public init(runner: any CommandRunner = SystemCommandRunner()) {
        self.runner = runner
    }

    public func services() async throws -> [String] {
        let services = NetworkSetupParser.enabledServices(from: try await runner.run(NetworkSetupCommands.tool, ["-listallnetworkservices"]))
        guard !services.isEmpty else { throw SystemProxyError.noNetworkServices }
        return services
    }

    public func currentState() async throws -> SystemProxyState {
        var states: [ServiceProxyState] = []
        for service in try await services() {
            let http = NetworkSetupParser.endpoint(from: try await runner.run(NetworkSetupCommands.tool, ["-getwebproxy", service]))
            let https = NetworkSetupParser.endpoint(from: try await runner.run(NetworkSetupCommands.tool, ["-getsecurewebproxy", service]))
            let bypass = NetworkSetupParser.bypassDomains(from: try await runner.run(NetworkSetupCommands.tool, ["-getproxybypassdomains", service]))
            states.append(ServiceProxyState(service: service, http: http, https: https, bypass: bypass))
        }
        return SystemProxyState(services: states)
    }

    public func enable(host: String, port: Int, bypass: [String]) async throws {
        let command = NetworkSetupCommands.enable(services: try await services(), host: host, port: port, bypass: bypass)
        try await runner.runWithAdministratorPrivileges(command, prompt: Self.prompt)
    }

    public func restore(_ previous: SystemProxyState) async throws {
        guard !previous.services.isEmpty else { return }
        try await runner.runWithAdministratorPrivileges(NetworkSetupCommands.restore(previous), prompt: Self.prompt)
    }
}
