import Domain
import Foundation
import Testing

struct NetworkSettingsTests {
    @Test func emptyJSONGivesDefaults() throws {
        let settings = try JSONDecoder().decode(NetworkSettings.self, from: Data("{}".utf8))
        #expect(settings == NetworkSettings())
        #expect(settings.socks.isEnabled == false)
    }

    @Test func shortJSONDecodesAndRoundTrips() throws {
        let json = """
        {
          "networkConditions": [{"profile": {"downloadKbps": 800, "latencyMs": 100}}],
          "dnsOverrides": [{"hostPattern": "api.test", "address": "127.0.0.1"}],
          "externalProxy": {"kind": "socks5", "host": "10.0.0.1", "port": 1080, "bypassHosts": ["*.local"]},
          "socks": {"isEnabled": true},
          "reverseProxies": [{"listenPort": 8080, "target": "https://example.com"}]
        }
        """
        let settings = try JSONDecoder().decode(NetworkSettings.self, from: Data(json.utf8))
        #expect(settings.networkConditions.first?.matcher == nil)
        #expect(settings.networkConditions.first?.profile.downloadKbps == 800)
        #expect(settings.dnsOverrides.first?.address == "127.0.0.1")
        #expect(settings.externalProxy?.kind == .socks5)
        #expect(settings.socks.isEnabled)
        #expect(settings.reverseProxies.first?.preserveHostHeader == false)
        #expect(try JSONDecoder().decode(NetworkSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func presetsCoverRequestedProfiles() {
        #expect(NetworkProfile.presets.map(\.name) == ["3G", "Edge", "LTE", "100% Loss"])
        #expect(NetworkProfile.fullLoss.packetLossPercent == 100)
    }
}
