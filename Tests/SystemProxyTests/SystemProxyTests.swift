import Domain
import Foundation
import Network
import SystemProxy
import Testing

actor FakeRunner: CommandRunner {
    var outputs: [String: String]
    private(set) var privileged: [String] = []
    private(set) var plain: [[String]] = []
    var cancelPrivileged = false

    init(outputs: [String: String]) {
        self.outputs = outputs
    }

    func run(_ executable: String, _ arguments: [String]) async throws -> String {
        plain.append([executable] + arguments)
        return outputs[arguments.joined(separator: "|")] ?? ""
    }

    func runWithAdministratorPrivileges(_ shellCommand: String, prompt: String) async throws {
        if cancelPrivileged { throw SystemProxyError.cancelled }
        privileged.append(shellCommand)
    }

    func setCancel(_ value: Bool) {
        cancelPrivileged = value
    }
}

enum Samples {
    static let services = """
    An asterisk (*) denotes that a network service is disabled.
    USB 10/100 LAN
    *Old VPN
    Wi-Fi
    Bob's iPhone
    """

    static let proxyman = """
    Enabled: Yes
    Server: 127.0.0.1
    Port: 9090
    Authenticated Proxy Enabled: 0
    """

    static let disabled = """
    Enabled: No
    Server: 
    Port: 0
    Authenticated Proxy Enabled: 0
    """

    static let bypass = """
    *.local
    169.254/16
    """

    static let noBypass = "There aren't any bypass domains set on Wi-Fi.\n"
}

struct ParserTests {
    @Test func servicesSkipHeaderAndDisabled() {
        #expect(NetworkSetupParser.enabledServices(from: Samples.services) == ["USB 10/100 LAN", "Wi-Fi", "Bob's iPhone"])
    }

    @Test func endpointFromRealOutput() {
        #expect(NetworkSetupParser.endpoint(from: Samples.proxyman) == ProxyEndpoint(enabled: true, host: "127.0.0.1", port: 9090))
        #expect(NetworkSetupParser.endpoint(from: Samples.disabled) == ProxyEndpoint(enabled: false, host: "", port: 0))
    }

    @Test func bypassFromRealOutput() {
        #expect(NetworkSetupParser.bypassDomains(from: Samples.bypass) == ["*.local", "169.254/16"])
        #expect(NetworkSetupParser.bypassDomains(from: Samples.noBypass).isEmpty)
    }
}

struct CommandTests {
    @Test func quotingHandlesSpacesAndApostrophes() {
        #expect(ShellQuoting.quote("USB 10/100 LAN") == "'USB 10/100 LAN'")
        #expect(ShellQuoting.quote("Bob's iPhone") == "'Bob'\\''s iPhone'")
        #expect(ShellQuoting.quote("*.local") == "'*.local'")
        #expect(AppleScriptQuoting.escape("a \"b\" \\c") == "a \\\"b\\\" \\\\c")
    }

    @Test func enableCommandCoversEveryServiceInOneChain() {
        let command = NetworkSetupCommands.enable(services: ["Wi-Fi", "Bob's iPhone"], host: "127.0.0.1", port: 9091, bypass: ["*.local", "169.254/16"])
        let parts = command.components(separatedBy: " && ")
        #expect(parts.count == 10)
        #expect(parts[0] == "'/usr/sbin/networksetup' '-setwebproxy' 'Wi-Fi' '127.0.0.1' '9091'")
        #expect(parts[1] == "'/usr/sbin/networksetup' '-setsecurewebproxy' 'Wi-Fi' '127.0.0.1' '9091'")
        #expect(parts[2] == "'/usr/sbin/networksetup' '-setproxybypassdomains' 'Wi-Fi' '*.local' '169.254/16'")
        #expect(parts[3] == "'/usr/sbin/networksetup' '-setwebproxystate' 'Wi-Fi' 'on'")
        #expect(parts[4] == "'/usr/sbin/networksetup' '-setsecurewebproxystate' 'Wi-Fi' 'on'")
        #expect(parts[5] == "'/usr/sbin/networksetup' '-setwebproxy' 'Bob'\\''s iPhone' '127.0.0.1' '9091'")
    }

    @Test func restoreCommandRestoresHostsStatesAndEmptyBypass() {
        let state = SystemProxyState(services: [
            ServiceProxyState(service: "Wi-Fi", http: ProxyEndpoint(enabled: true, host: "10.0.0.2", port: 3128), https: .disabled, bypass: []),
        ])
        let parts = NetworkSetupCommands.restore(state).components(separatedBy: " && ")
        #expect(parts == [
            "'/usr/sbin/networksetup' '-setwebproxy' 'Wi-Fi' '10.0.0.2' '3128'",
            "'/usr/sbin/networksetup' '-setwebproxystate' 'Wi-Fi' 'on'",
            "'/usr/sbin/networksetup' '-setsecurewebproxystate' 'Wi-Fi' 'off'",
            "'/usr/sbin/networksetup' '-setproxybypassdomains' 'Wi-Fi' 'Empty'",
        ])
    }
}

struct ControllerTests {
    private func runner() -> FakeRunner {
        FakeRunner(outputs: [
            "-listallnetworkservices": Samples.services,
            "-getwebproxy|USB 10/100 LAN": Samples.proxyman,
            "-getsecurewebproxy|USB 10/100 LAN": Samples.proxyman,
            "-getproxybypassdomains|USB 10/100 LAN": Samples.bypass,
            "-getwebproxy|Wi-Fi": Samples.disabled,
            "-getsecurewebproxy|Wi-Fi": Samples.disabled,
            "-getproxybypassdomains|Wi-Fi": Samples.noBypass,
            "-getwebproxy|Bob's iPhone": Samples.disabled,
            "-getsecurewebproxy|Bob's iPhone": Samples.disabled,
            "-getproxybypassdomains|Bob's iPhone": Samples.noBypass,
        ])
    }

    @Test func currentStateReadsEveryEnabledService() async throws {
        let controller = NetworkSetupController(runner: runner())
        let state = try await controller.currentState()
        #expect(state.services.map(\.service) == ["USB 10/100 LAN", "Wi-Fi", "Bob's iPhone"])
        #expect(state.services[0].http == ProxyEndpoint(enabled: true, host: "127.0.0.1", port: 9090))
        #expect(state.services[0].bypass == ["*.local", "169.254/16"])
        #expect(state.services[1].https.enabled == false)
        #expect(!state.points(toHost: "127.0.0.1", port: 9091))
    }

    @Test func enableRunsOnePrivilegedCommand() async throws {
        let fake = runner()
        let controller = NetworkSetupController(runner: fake)
        try await controller.enable(host: "127.0.0.1", port: 9091, bypass: ["*.local"])
        let commands = await fake.privileged
        #expect(commands.count == 1)
        #expect(commands[0].components(separatedBy: " && ").count == 15)
        #expect(commands[0].contains("'Bob'\\''s iPhone'"))
    }

    @Test func cancelledPasswordPromptSurfacesAsCancelled() async {
        let fake = runner()
        await fake.setCancel(true)
        let controller = NetworkSetupController(runner: fake)
        await #expect(throws: SystemProxyError.cancelled) {
            try await controller.enable(host: "127.0.0.1", port: 9091, bypass: [])
        }
    }

    @Test func trustCommandsUseLoginKeychainWithoutSudo() async throws {
        let fake = FakeRunner(outputs: [:])
        let tool = CertificateTrustTool(runner: fake, loginKeychain: URL(fileURLWithPath: "/Users/x/Library/Keychains/login.keychain-db"))
        let ca = URL(fileURLWithPath: "/Users/x/Library/Application Support/proxy_woman/ca.pem")
        try await tool.trust(caFile: ca)
        try await tool.untrust(caFile: ca)
        let calls = await fake.plain
        #expect(calls == [
            ["/usr/bin/security", "add-trusted-cert", "-r", "trustRoot", "-k", "/Users/x/Library/Keychains/login.keychain-db", "/Users/x/Library/Application Support/proxy_woman/ca.pem"],
            ["/usr/bin/security", "remove-trusted-cert", "/Users/x/Library/Application Support/proxy_woman/ca.pem"],
        ])
        #expect(await fake.privileged.isEmpty)
    }
}

struct EndpointProbeTests {
    @Test func closedPortIsUnreachable() async {
        #expect(await EndpointProbe.isReachable(host: "127.0.0.1", port: 1) == false)
    }

    @Test func listeningPortIsReachable() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in connection.cancel() }
        let queue = DispatchQueue(label: "probe-test")
        listener.start(queue: queue)
        var port: UInt16 = 0
        for _ in 0..<100 {
            if let value = listener.port?.rawValue, value != 0 { port = value; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(port != 0)
        #expect(await EndpointProbe.isReachable(host: "127.0.0.1", port: Int(port)))
        listener.cancel()
    }

    @Test func restoreOfDeadEndpointOnlyTurnsProxyOff() {
        let state = SystemProxyState(services: [ServiceProxyState(service: "Wi-Fi", http: .disabled, https: .disabled, bypass: ["*.local"])])
        #expect(NetworkSetupCommands.restore(state).components(separatedBy: " && ") == [
            "'/usr/sbin/networksetup' '-setwebproxystate' 'Wi-Fi' 'off'",
            "'/usr/sbin/networksetup' '-setsecurewebproxystate' 'Wi-Fi' 'off'",
            "'/usr/sbin/networksetup' '-setproxybypassdomains' 'Wi-Fi' '*.local'",
        ])
    }
}
