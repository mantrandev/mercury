import Foundation
import SystemProxy
import Testing

struct SimulatorToolTests {
    static let fixture = #"""
{
  "devices": {
    "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
      {
        "dataPathSize": 18337792,
        "udid": "E3795B8F-9DC3-4A74-A2B6-F304126347E2",
        "lastUsedAt": "2026-11-01T09:25:05Z",
        "isAvailable": true,
        "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
        "state": "Booted",
        "name": "iPhone 18 Pro"
      },
      {
        "dataPathSize": 18337792,
        "udid": "22ACC74D-83BE-4054-88E1-7A8E3382275A",
        "isAvailable": true,
        "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max",
        "state": "Shutdown",
        "name": "iPhone 18 Pro Max"
      }
    ],
    "com.apple.CoreSimulator.SimRuntime.iOS-26-5": []
  }
}
"""#

    @Test func parsesRealSimctlJSON() throws {
        let devices = try SimulatorList.parse(Data(Self.fixture.utf8))
        #expect(devices.count == 2)
        #expect(devices[0] == SimulatorDevice(udid: "E3795B8F-9DC3-4A74-A2B6-F304126347E2", name: "iPhone 18 Pro", runtime: "iOS 27.0", state: "Booted"))
        #expect(devices[1].state == "Shutdown")
        #expect(SimulatorList.runtimeName("com.apple.CoreSimulator.SimRuntime.watchOS-11-2") == "watchOS 11.2")
    }

    @Test func liveSimctlListIsParseable() async throws {
        let output = try await SystemCommandRunner().run(SimulatorTool.xcrun, ["simctl", "list", "devices", "-j"])
        let all = try SimulatorList.parse(Data(output.utf8))
        let booted = try await SimulatorTool().bootedDevices()
        #expect(booted.allSatisfy { $0.state == "Booted" })
        #expect(Set(booted.map(\.udid)).isSubset(of: Set(all.map(\.udid))))
    }

    @Test func buildsCommandsWithFakeRunner() async throws {
        let fake = FakeRunner(outputs: ["simctl|list|devices|booted|-j": Self.fixture])
        let tool = SimulatorTool(runner: fake)
        let booted = try await tool.bootedDevices()
        #expect(booted.map(\.name) == ["iPhone 18 Pro"])
        try await tool.installRootCertificate(udid: "E3795B8F-9DC3-4A74-A2B6-F304126347E2", caFile: URL(fileURLWithPath: "/tmp/pw ca/ca.pem"))
        #expect(await fake.plain == [
            ["/usr/bin/xcrun", "simctl", "list", "devices", "booted", "-j"],
            ["/usr/bin/xcrun", "simctl", "keychain", "E3795B8F-9DC3-4A74-A2B6-F304126347E2", "add-root-cert", "/tmp/pw ca/ca.pem"],
        ])
        #expect(await fake.privileged.isEmpty)
    }

    @Test func lanAddressesSkipLoopbackAndLinkLocal() {
        let addresses = LANAddress.ipv4Addresses()
        #expect(addresses.allSatisfy { !$0.address.hasPrefix("127.") && !$0.address.hasPrefix("169.254.") })
        #expect(addresses.allSatisfy { $0.address.split(separator: ".").count == 4 })
    }
}
