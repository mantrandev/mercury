struct HostPatternList: Sendable {
    let patterns: [String]

    init(_ patterns: [String]) {
        self.patterns = patterns.map { $0.lowercased() }.filter { !$0.isEmpty }
    }

    var isEmpty: Bool {
        patterns.isEmpty
    }

    func match(_ host: String) -> String? {
        let host = host.lowercased()
        return patterns.first { pattern in
            if pattern == "*" {
                return true
            }
            if pattern.hasPrefix("*.") {
                return host.hasSuffix(pattern.dropFirst())
            }
            return host == pattern
        }
    }
}
