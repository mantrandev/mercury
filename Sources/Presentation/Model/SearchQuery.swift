import Foundation

public enum NumericComparison: String, Sendable, Equatable {
    case greater = ">"
    case greaterOrEqual = ">="
    case less = "<"
    case lessOrEqual = "<="
    case equal = "="

    func compare(_ value: Int, _ limit: Int) -> Bool {
        switch self {
        case .greater: value > limit
        case .greaterOrEqual: value >= limit
        case .less: value < limit
        case .lessOrEqual: value <= limit
        case .equal: value == limit
        }
    }
}

struct SearchRegex: @unchecked Sendable {
    let pattern: String
    let regex: NSRegularExpression

    func matches(_ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

enum SearchTerm: Sendable {
    case text(String)
    case host(String)
    case method(String)
    case status(String)
    case header(name: String, value: String?)
    case body(String)
    case regex(SearchRegex)
    case size(NumericComparison, Int)
    case duration(NumericComparison, Int)
    case invalid(String)

    func matches(_ record: FlowRecord) -> Bool {
        switch self {
        case .text(let text):
            return record.searchText.contains(text)
        case .host(let host):
            return record.host.contains(host)
        case .method(let method):
            return record.methodLower == method
        case .status(let pattern):
            return !record.statusText.isEmpty && record.statusText.hasPrefix(pattern)
        case .header(let name, let value):
            let prefix = name + ":"
            return record.headerLines.contains { line in
                guard line.hasPrefix(prefix) else { return false }
                guard let value else { return true }
                return line.dropFirst(prefix.count).contains(value)
            }
        case .body(let text):
            return record.searchableBodyText.contains(text)
        case .regex(let regex):
            return regex.matches(record.displayURL)
        case .size(let comparison, let bytes):
            return comparison.compare(record.flow.responseBodyBytes, bytes)
        case .duration(let comparison, let milliseconds):
            return record.isCompleted && comparison.compare(record.flow.durationMilliseconds, milliseconds)
        case .invalid:
            return false
        }
    }
}

struct SearchQuery: Sendable {
    let terms: [SearchTerm]

    init(_ text: String) {
        terms = Self.tokenize(text).compactMap(Self.parse)
    }

    var issues: [String] {
        terms.compactMap { if case .invalid(let raw) = $0 { raw } else { nil } }
    }

    func matches(_ record: FlowRecord) -> Bool {
        for term in terms where !term.matches(record) { return false }
        return true
    }

    static func tokenize(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quoted = false
        for character in text {
            if character == "\"" {
                quoted.toggle()
            } else if character.isWhitespace && !quoted {
                if !current.isEmpty { result.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func parse(_ raw: String) -> SearchTerm? {
        let lower = raw.lowercased()
        if lower.hasPrefix("regex:") {
            let pattern = String(raw.dropFirst(6))
            guard !pattern.isEmpty else { return nil }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return .invalid(raw) }
            return .regex(SearchRegex(pattern: pattern, regex: regex))
        }
        if let value = lower.value(after: "header:") {
            guard !value.isEmpty else { return nil }
            let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return .invalid(raw) }
            let headerValue = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil
            return .header(name: name, value: headerValue.flatMap { $0.isEmpty ? nil : $0 })
        }
        if let value = lower.value(after: "body:") {
            return value.isEmpty ? nil : .body(value)
        }
        if let value = lower.value(after: "host:") {
            return value.isEmpty ? nil : .host(value)
        }
        if let value = lower.value(after: "method:") {
            return value.isEmpty ? nil : .method(value)
        }
        if let value = lower.value(after: "status:") {
            return value.isEmpty ? nil : .status(value.replacingOccurrences(of: "x", with: ""))
        }
        if let rest = lower.value(after: "size") {
            guard let (comparison, amount) = comparison(rest) else { return .text(lower) }
            guard let bytes = number(amount, units: ["": 1, "b": 1, "k": 1024, "kb": 1024, "m": 1024 * 1024, "mb": 1024 * 1024]) else {
                return amount.isEmpty ? nil : .invalid(raw)
            }
            return .size(comparison, bytes)
        }
        if let rest = lower.value(after: "duration") {
            guard let (comparison, amount) = comparison(rest) else { return .text(lower) }
            guard let milliseconds = number(amount, units: ["": 1, "ms": 1, "s": 1000]) else {
                return amount.isEmpty ? nil : .invalid(raw)
            }
            return .duration(comparison, milliseconds)
        }
        return .text(lower)
    }

    private static func comparison(_ text: String) -> (NumericComparison, String)? {
        for comparison in [NumericComparison.greaterOrEqual, .lessOrEqual, .greater, .less, .equal] where text.hasPrefix(comparison.rawValue) {
            return (comparison, String(text.dropFirst(comparison.rawValue.count)))
        }
        return nil
    }

    private static func number(_ text: String, units: [String: Int]) -> Int? {
        let digits = text.prefix { $0.isNumber || $0 == "." }
        guard !digits.isEmpty, let value = Double(digits), let multiplier = units[String(text.dropFirst(digits.count))] else { return nil }
        return Int((value * Double(multiplier)).rounded())
    }
}

private extension String {
    func value(after prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
