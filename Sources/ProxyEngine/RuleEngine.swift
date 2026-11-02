import Domain
import Foundation
import os

final class RuleEngine: Sendable {
    struct CompiledMatcher: @unchecked Sendable {
        let matcher: RuleMatcher
        let expression: NSRegularExpression?

        init(_ matcher: RuleMatcher) {
            self.matcher = matcher
            expression = try? NSRegularExpression(pattern: matcher.regularExpressionPattern, options: [.caseInsensitive])
        }

        func matches(url: String) -> Bool {
            guard let expression else { return false }
            return expression.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
        }

        func matches(url: String, method: String) -> Bool {
            matcher.accepts(method: method) && matches(url: url)
        }
    }

    struct Snapshot: Sendable {
        let rules: [(rule: Rule, matcher: CompiledMatcher)]
        let breakpoints: [(rule: BreakpointRule, matcher: CompiledMatcher)]
        let allowList: [CompiledMatcher]
        let allowListActive: Bool
        var scripts: [(rule: ScriptRule, matcher: CompiledMatcher)] = []

        func firstScript(url: String, method: String) -> ScriptRule? {
            scripts.first { $0.matcher.matches(url: url, method: method) }?.rule
        }

        func firstRule(url: String, method: String) -> Rule? {
            rules.first { $0.matcher.matches(url: url, method: method) }?.rule
        }

        func firstBreakpoint(url: String, method: String, phase: BreakpointPhase) -> BreakpointRule? {
            breakpoints.first { entry in
                (phase == .request ? entry.rule.onRequest : entry.rule.onResponse) && entry.matcher.matches(url: url, method: method)
            }?.rule
        }

        func firstHostBlockRule(hostURLs: [String]) -> Rule? {
            guard let anyPath = hostURLs.first.map({ ($0.hasSuffix("/") ? $0 : $0 + "/") + "pw-any-path" }) else { return nil }
            return rules.first { entry in
                guard case .block = entry.rule.action, entry.rule.matcher.methods.isEmpty else { return false }
                return entry.matcher.matches(url: anyPath)
            }?.rule
        }

        func firstHostRule(hostURLs: [String]) -> Rule? {
            rules.first { entry in hostURLs.contains { entry.matcher.matches(url: $0) } }?.rule
        }

        func allows(url: String, method: String) -> Bool {
            !allowListActive || allowList.contains { $0.matches(url: url, method: method) }
        }

        func allowsHost(hostURLs: [String]) -> Bool {
            !allowListActive || allowList.contains { matcher in hostURLs.contains { matcher.matches(url: $0) } }
        }
    }

    private static let logger = Logger(subsystem: "proxy_woman", category: "RuleEngine")
    private let current: OSAllocatedUnfairLock<Snapshot>

    init(_ ruleSet: RuleSet = RuleSet()) {
        current = OSAllocatedUnfairLock(initialState: Self.compile(ruleSet))
    }

    var snapshot: Snapshot {
        current.withLock { $0 }
    }

    func update(_ ruleSet: RuleSet) {
        let compiled = Self.compile(ruleSet)
        current.withLock { $0 = compiled }
    }

    static func hostURLs(host: String, port: Int) -> [String] {
        let bracketed = host.contains(":") ? "[\(host)]" : host
        if port == 443 {
            return ["https://\(bracketed)/", "https://\(bracketed)", "https://\(bracketed):443/", "https://\(bracketed):443"]
        }
        return ["https://\(bracketed):\(port)/", "https://\(bracketed):\(port)"]
    }

    private static func compile(_ ruleSet: RuleSet) -> Snapshot {
        for issue in ruleSet.validationIssues() {
            logger.error("skipping invalid entry: \(issue, privacy: .public)")
        }
        let rules = ruleSet.rules.filter { $0.isEnabled && $0.validationIssue == nil }.map { rule in
            (rule: rule, matcher: CompiledMatcher(rule.matcher))
        }
        return Snapshot(
            rules: rules,
            breakpoints: ruleSet.breakpoints.filter { $0.isEnabled && $0.validationIssue == nil }.map { (rule: $0, matcher: CompiledMatcher($0.matcher)) },
            allowList: ruleSet.allowList.filter { $0.validationIssue == nil }.map(CompiledMatcher.init),
            allowListActive: ruleSet.allowListEnabled && !ruleSet.allowList.isEmpty,
            scripts: ruleSet.scripts.filter { $0.isEnabled && $0.validationIssue == nil }.map { (rule: $0, matcher: CompiledMatcher($0.matcher)) }
        )
    }
}
