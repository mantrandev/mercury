import Foundation

public struct RuleMatcher: Sendable, Equatable, Codable {
    public enum Mode: String, Sendable, Codable {
        case wildcard
        case regex
    }

    public var mode: Mode
    public var pattern: String
    public var methods: [String]
    public var includeSubpaths: Bool

    public init(mode: Mode = .wildcard, pattern: String, methods: [String] = [], includeSubpaths: Bool = true) {
        self.mode = mode
        self.pattern = pattern
        self.methods = methods
        self.includeSubpaths = includeSubpaths
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decodeIfPresent(Mode.self, forKey: .mode) ?? .wildcard
        pattern = try container.decode(String.self, forKey: .pattern)
        methods = try container.decodeIfPresent([String].self, forKey: .methods) ?? []
        includeSubpaths = try container.decodeIfPresent(Bool.self, forKey: .includeSubpaths) ?? true
    }

    public var regularExpressionPattern: String {
        switch mode {
        case .regex:
            return pattern
        case .wildcard:
            var expression = "^"
            let hostRange = Self.hostRange(in: pattern)
            for index in pattern.indices {
                let character = pattern[index]
                let inHost = hostRange?.contains(index) ?? false
                switch character {
                case "*": expression += inHost ? "[^/?#]*" : ".*"
                case "?": expression += inHost ? "[^/?#]" : "."
                default: expression += NSRegularExpression.escapedPattern(for: String(character))
                }
            }
            if includeSubpaths && !pattern.hasSuffix("*") {
                expression += "(?:[/?#].*)?"
            }
            return expression + "$"
        }
    }

    private static func hostRange(in pattern: String) -> Range<String.Index>? {
        guard let schemeEnd = pattern.range(of: "://") else { return nil }
        let hostEnd = pattern[schemeEnd.upperBound...].firstIndex { "/?#".contains($0) } ?? pattern.endIndex
        return schemeEnd.upperBound..<hostEnd
    }

    public var validationIssue: String? {
        if pattern.isEmpty {
            return "pattern rỗng"
        }
        if (try? NSRegularExpression(pattern: regularExpressionPattern, options: [.caseInsensitive])) == nil {
            return "pattern không hợp lệ: \(pattern)"
        }
        return nil
    }

    public func accepts(method: String) -> Bool {
        methods.isEmpty || methods.contains { $0.caseInsensitiveCompare(method) == .orderedSame }
    }

    public func matches(url: String, method: String) -> Bool {
        guard accepts(method: method),
              let expression = try? NSRegularExpression(pattern: regularExpressionPattern, options: [.caseInsensitive])
        else { return false }
        return expression.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }
}

public struct MapLocalResponse: Sendable, Equatable, Codable {
    public var statusCode: Int
    public var headers: [HTTPHeader]
    public var body: Data?
    public var filePath: String?
    public var directoryPath: String?

    public init(statusCode: Int = 200, headers: [HTTPHeader] = [], body: Data? = nil, filePath: String? = nil, directoryPath: String? = nil) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.filePath = filePath
        self.directoryPath = directoryPath
    }

    private enum CodingKeys: String, CodingKey {
        case statusCode
        case headers
        case body
        case bodyText
        case filePath
        case directoryPath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusCode = try container.decodeIfPresent(Int.self, forKey: .statusCode) ?? 200
        headers = try container.decodeIfPresent([HTTPHeader].self, forKey: .headers) ?? []
        body = try container.decodeIfPresent(Data.self, forKey: .body)
            ?? container.decodeIfPresent(String.self, forKey: .bodyText).map { Data($0.utf8) }
        filePath = try container.decodeIfPresent(String.self, forKey: .filePath)
        directoryPath = try container.decodeIfPresent(String.self, forKey: .directoryPath)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statusCode, forKey: .statusCode)
        try container.encode(headers, forKey: .headers)
        try container.encodeIfPresent(body, forKey: .body)
        try container.encodeIfPresent(filePath, forKey: .filePath)
        try container.encodeIfPresent(directoryPath, forKey: .directoryPath)
    }
}

public struct MapRemoteTarget: Sendable, Equatable, Codable {
    public var scheme: String?
    public var host: String?
    public var port: Int?
    public var path: String?
    public var query: String?
    public var preserveHostHeader: Bool

    public init(
        scheme: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        path: String? = nil,
        query: String? = nil,
        preserveHostHeader: Bool = false
    ) {
        self.scheme = scheme
        self.host = host
        self.port = port
        self.path = path
        self.query = query
        self.preserveHostHeader = preserveHostHeader
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scheme = try container.decodeIfPresent(String.self, forKey: .scheme)
        host = try container.decodeIfPresent(String.self, forKey: .host)
        port = try container.decodeIfPresent(Int.self, forKey: .port)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        query = try container.decodeIfPresent(String.self, forKey: .query)
        preserveHostHeader = try container.decodeIfPresent(Bool.self, forKey: .preserveHostHeader) ?? false
    }
}

public enum BlockBehavior: Sendable, Equatable, Codable {
    case returnStatus(Int)
    case dropConnection

    public static let `default` = BlockBehavior.returnStatus(403)

    private enum CodingKeys: String, CodingKey {
        case returnStatus
        case dropConnection
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let status = try container.decodeIfPresent(Int.self, forKey: .returnStatus) {
            self = .returnStatus(status)
        } else if try container.decodeIfPresent(Bool.self, forKey: .dropConnection) == true {
            self = .dropConnection
        } else {
            self = .default
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .returnStatus(let status):
            try container.encode(status, forKey: .returnStatus)
        case .dropConnection:
            try container.encode(true, forKey: .dropConnection)
        }
    }
}

public enum RuleKind: String, Sendable, Codable, CaseIterable {
    case mapLocal
    case mapRemote
    case block
    case breakpoint
    case script
}

public enum RuleAction: Sendable, Equatable, Codable {
    case mapLocal(MapLocalResponse)
    case mapRemote(MapRemoteTarget)
    case block(BlockBehavior)

    public var validationIssue: String? {
        func badStatus(_ status: Int) -> Bool { !(100...599).contains(status) }
        func badHeaders(_ headers: [HTTPHeader]) -> Bool {
            headers.contains { header in
                header.name.isEmpty || (header.name + header.value).unicodeScalars.contains { $0 == "\r" || $0 == "\n" }
            }
        }
        switch self {
        case .mapLocal(let response):
            if badStatus(response.statusCode) { return "status \(response.statusCode) ngoài khoảng 100–599" }
            if badHeaders(response.headers) { return "header rỗng tên hoặc chứa xuống dòng" }
        case .mapRemote(let target):
            if let scheme = target.scheme?.lowercased(), scheme != "http", scheme != "https" { return "scheme \(scheme) không hỗ trợ" }
            if let port = target.port, !(1...65535).contains(port) { return "port \(port) không hợp lệ" }
            if let host = target.host, host.isEmpty || host.contains(where: { "/?# ".contains($0) }) { return "host không hợp lệ" }
        case .block(.returnStatus(let status)):
            if badStatus(status) { return "status \(status) ngoài khoảng 100–599" }
        case .block(.dropConnection):
            break
        }
        return nil
    }

    public var kind: RuleKind {
        switch self {
        case .mapLocal: .mapLocal
        case .mapRemote: .mapRemote
        case .block: .block
        }
    }

    private enum CodingKeys: String, CodingKey {
        case mapLocal
        case mapRemote
        case block
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let response = try container.decodeIfPresent(MapLocalResponse.self, forKey: .mapLocal) {
            self = .mapLocal(response)
        } else if let target = try container.decodeIfPresent(MapRemoteTarget.self, forKey: .mapRemote) {
            self = .mapRemote(target)
        } else if let behavior = try container.decodeIfPresent(BlockBehavior.self, forKey: .block) {
            self = .block(behavior)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "expected mapLocal, mapRemote or block"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .mapLocal(let response):
            try container.encode(response, forKey: .mapLocal)
        case .mapRemote(let target):
            try container.encode(target, forKey: .mapRemote)
        case .block(let behavior):
            try container.encode(behavior, forKey: .block)
        }
    }
}

public struct Rule: Identifiable, Sendable, Equatable, Codable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var matcher: RuleMatcher
    public var action: RuleAction

    public init(id: UUID = UUID(), name: String, isEnabled: Bool = true, matcher: RuleMatcher, action: RuleAction) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.matcher = matcher
        self.action = action
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        matcher = try container.decode(RuleMatcher.self, forKey: .matcher)
        action = try container.decode(RuleAction.self, forKey: .action)
    }
}

extension Rule {
    public var validationIssue: String? {
        matcher.validationIssue ?? action.validationIssue
    }
}

extension BreakpointRule {
    public var validationIssue: String? {
        matcher.validationIssue
    }
}

public struct RuleSet: Sendable, Equatable, Codable {
    public func validationIssues() -> [String] {
        rules.compactMap { rule in rule.validationIssue.map { "rule \(rule.name): \($0)" } }
            + breakpoints.compactMap { rule in rule.validationIssue.map { "breakpoint \(rule.name): \($0)" } }
            + allowList.compactMap { matcher in matcher.validationIssue.map { "allow list: \($0)" } }
            + scripts.compactMap { rule in rule.validationIssue.map { "script \(rule.name): \($0)" } }
    }

    public var rules: [Rule]
    public var allowList: [RuleMatcher]
    public var allowListEnabled: Bool
    public var breakpoints: [BreakpointRule]
    public var scripts: [ScriptRule]

    public init(rules: [Rule] = [], allowList: [RuleMatcher] = [], allowListEnabled: Bool = false, breakpoints: [BreakpointRule] = [], scripts: [ScriptRule] = []) {
        self.rules = rules
        self.allowList = allowList
        self.allowListEnabled = allowListEnabled
        self.breakpoints = breakpoints
        self.scripts = scripts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rules = try container.decodeIfPresent([Rule].self, forKey: .rules) ?? []
        allowList = try container.decodeIfPresent([RuleMatcher].self, forKey: .allowList) ?? []
        allowListEnabled = try container.decodeIfPresent(Bool.self, forKey: .allowListEnabled) ?? false
        breakpoints = try container.decodeIfPresent([BreakpointRule].self, forKey: .breakpoints) ?? []
        scripts = try container.decodeIfPresent([ScriptRule].self, forKey: .scripts) ?? []
    }
}

public struct AppliedRule: Sendable, Equatable, Codable {
    public var ruleID: UUID
    public var ruleName: String
    public var kind: RuleKind
    public var summary: String
    public var breakpointPhase: BreakpointPhase?

    public init(ruleID: UUID, ruleName: String, kind: RuleKind, summary: String, breakpointPhase: BreakpointPhase? = nil) {
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.kind = kind
        self.summary = summary
        self.breakpointPhase = breakpointPhase
    }
}
