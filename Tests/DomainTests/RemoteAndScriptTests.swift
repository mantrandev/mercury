import Domain
import Foundation
import Testing

struct RemoteAndScriptTests {
    @Test func remoteAccessDefaults() throws {
        let settings = try JSONDecoder().decode(RemoteAccessSettings.self, from: Data("{}".utf8))
        #expect(settings == RemoteAccessSettings())
        #expect(settings.isEnabled == false && settings.allowedClients.isEmpty && settings.requireApproval)
    }

    @Test func oldRuleSetDecodesWithoutScripts() throws {
        let ruleSet = try JSONDecoder().decode(RuleSet.self, from: Data(#"{"rules": []}"#.utf8))
        #expect(ruleSet.scripts.isEmpty)
    }

    @Test func scriptRuleRoundTrips() throws {
        let json = #"{"scripts": [{"matcher": {"pattern": "https://api.test/*"}, "source": "function onRequest(c, r) { return r }"}]}"#
        let ruleSet = try JSONDecoder().decode(RuleSet.self, from: Data(json.utf8))
        let script = try #require(ruleSet.scripts.first)
        #expect(script.isEnabled && script.name == "Script")
        let again = try JSONDecoder().decode(RuleSet.self, from: JSONEncoder().encode(ruleSet))
        #expect(again == ruleSet)
    }
}
