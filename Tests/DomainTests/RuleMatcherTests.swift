import Domain
import Foundation
import Testing

struct RuleMatcherTests {
    @Test(arguments: [
        ("https://api.example.com/v1", true, "https://api.example.com/v1/users?id=1", true),
        ("https://api.example.com/v1", false, "https://api.example.com/v1/users", false),
        ("https://api.example.com/v1", false, "https://api.example.com/v1", true),
        ("https://*.example.com/*", true, "https://cdn.example.com/a.png", true),
        ("https://*.example.com/*", true, "http://cdn.example.com/a.png", false),
        ("HTTPS://API.example.com/v1", true, "https://api.example.com/v1/x", true),
        ("https://api.example.com/v?", false, "https://api.example.com/v2", true),
    ])
    func wildcard(pattern: String, subpaths: Bool, url: String, expected: Bool) {
        let matcher = RuleMatcher(pattern: pattern, includeSubpaths: subpaths)
        #expect(matcher.matches(url: url, method: "GET") == expected)
    }

    @Test func regexSearchesFullURL() {
        let matcher = RuleMatcher(mode: .regex, pattern: #"/users/\d+$"#)
        #expect(matcher.matches(url: "http://a.test/users/42", method: "GET"))
        #expect(!matcher.matches(url: "http://a.test/users/me", method: "GET"))
    }

    @Test func methodFilter() {
        let matcher = RuleMatcher(pattern: "http://a.test/*", methods: ["post"])
        #expect(matcher.matches(url: "http://a.test/x", method: "POST"))
        #expect(!matcher.matches(url: "http://a.test/x", method: "GET"))
    }

    @Test func ruleSetDecodesFromShortJSON() throws {
        let json = """
        {
          "rules": [
            {"name": "mock", "matcher": {"pattern": "http://a.test/api"}, "action": {"mapLocal": {"body": "e30=", "headers": [{"name": "content-type", "value": "application/json"}]}}},
            {"name": "staging", "isEnabled": false, "matcher": {"mode": "regex", "pattern": "prod"}, "action": {"mapRemote": {"host": "staging.test", "preserveHostHeader": true}}},
            {"name": "ads", "matcher": {"pattern": "https://ads.test"}, "action": {"block": {"dropConnection": true}}},
            {"name": "deny", "matcher": {"pattern": "https://x.test"}, "action": {"block": {}}}
          ],
          "allowList": [{"pattern": "http://a.test"}],
          "allowListEnabled": true
        }
        """
        let ruleSet = try JSONDecoder().decode(RuleSet.self, from: Data(json.utf8))
        #expect(ruleSet.rules.map(\.action.kind) == [.mapLocal, .mapRemote, .block, .block])
        #expect(ruleSet.rules[0].action == .mapLocal(MapLocalResponse(headers: [HTTPHeader(name: "content-type", value: "application/json")], body: Data("{}".utf8))))
        #expect(ruleSet.rules[1].isEnabled == false)
        #expect(ruleSet.rules[2].action == .block(.dropConnection))
        #expect(ruleSet.rules[3].action == .block(.returnStatus(403)))
        #expect(ruleSet.allowListEnabled)
        let roundTrip = try JSONDecoder().decode(RuleSet.self, from: JSONEncoder().encode(ruleSet))
        #expect(roundTrip == ruleSet)
    }
}

struct RuleMatcherHardeningTests {
    @Test func wildcardStarInHostDoesNotCrossSlash() {
        let matcher = RuleMatcher(pattern: "http://*.wild.test/*")
        #expect(matcher.matches(url: "http://a.wild.test/x", method: "GET"))
        #expect(!matcher.matches(url: "http://evil.test/?.wild.test/", method: "GET"))
        #expect(!matcher.matches(url: "http://evil.test/.wild.test/x", method: "GET"))
    }

    @Test func wildcardWithoutSchemeStillSpansWholeURL() {
        #expect(RuleMatcher(pattern: "*/api/*").matches(url: "https://x.test/api/v1", method: "GET"))
    }

    @Test func regexIsCaseInsensitive() {
        let matcher = RuleMatcher(mode: .regex, pattern: #"^http://re\.test/item/[0-9]+$"#)
        #expect(matcher.matches(url: "http://re.test/ITEM/123", method: "GET"))
    }

    @Test func invalidRulesAreReported() {
        let ruleSet = RuleSet(rules: [
            Rule(name: "bad-status", matcher: RuleMatcher(pattern: "http://a.test"), action: .mapLocal(MapLocalResponse(statusCode: 999))),
            Rule(name: "crlf", matcher: RuleMatcher(pattern: "http://a.test"), action: .mapLocal(MapLocalResponse(headers: [HTTPHeader(name: "a", value: "b\r\nInjected: yes")]))),
            Rule(name: "regex", matcher: RuleMatcher(mode: .regex, pattern: "(["), action: .block(.default)),
            Rule(name: "ok", matcher: RuleMatcher(pattern: "http://a.test"), action: .block(.returnStatus(204))),
        ])
        let issues = ruleSet.validationIssues()
        #expect(issues.count == 3)
        #expect(issues.allSatisfy { !$0.contains("rule ok") })
    }

    @Test func mapLocalAcceptsPlainBodyText() throws {
        let json = #"{"statusCode": 200, "bodyText": "xin chào"}"#
        let response = try JSONDecoder().decode(MapLocalResponse.self, from: Data(json.utf8))
        #expect(response.body == Data("xin chào".utf8))
    }
}
