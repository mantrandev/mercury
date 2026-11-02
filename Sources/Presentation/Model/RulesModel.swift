import Domain
import Foundation
import Observation
import os

public enum PatternTestResult: Equatable, Sendable {
    case empty
    case matches
    case noMatch
    case invalid(String)
}

public enum RuleTester {
    public static func test(_ matcher: RuleMatcher, url: String, method: String = "GET") -> PatternTestResult {
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty, !matcher.pattern.isEmpty else { return .empty }
        if let error = validationError(matcher) { return .invalid(error) }
        return matcher.matches(url: url, method: method) ? .matches : .noMatch
    }

    public static func validationError(_ matcher: RuleMatcher) -> String? {
        do {
            _ = try NSRegularExpression(pattern: matcher.regularExpressionPattern)
            return nil
        } catch {
            return "Regex không hợp lệ"
        }
    }

    public static func hostPattern(_ host: String) -> String {
        "*://" + host + "/*"
    }
}

@Observable
@MainActor
public final class RulesModel {
    public static let editableKinds: [RuleKind] = [.mapLocal, .mapRemote, .block]
    private static let logger = Logger(subsystem: "proxy_woman", category: "Rules")

    public private(set) var ruleSet: RuleSet
    public private(set) var lastError: String?
    public var editing: RuleDraft?
    public var editingBreakpoint: BreakpointDraft?
    public var editingScript: ScriptDraft?
    @ObservationIgnored public var selectedURL: () -> String? = { nil }
    @ObservationIgnored public var scriptDryRunner: ScriptDryRunner?

    @ObservationIgnored private let persist: (RuleSet) throws -> Void
    @ObservationIgnored private let apply: (RuleSet) async -> Void
    @ObservationIgnored public let mapLocalDirectory: URL

    public init(ruleSet: RuleSet, mapLocalDirectory: URL, persist: @escaping (RuleSet) throws -> Void, apply: @escaping (RuleSet) async -> Void) {
        self.ruleSet = ruleSet
        self.mapLocalDirectory = mapLocalDirectory
        self.persist = persist
        self.apply = apply
    }

    public func rules(of kind: RuleKind) -> [Rule] {
        ruleSet.rules.filter { $0.action.kind == kind }
    }

    public func isGroupEnabled(_ kind: RuleKind) -> Bool {
        let group = rules(of: kind)
        return !group.isEmpty && group.allSatisfy(\.isEnabled)
    }

    public var activeCount: Int {
        ruleSet.rules.filter(\.isEnabled).count
    }

    public func commit(_ change: (inout RuleSet) -> Void) {
        var next = ruleSet
        change(&next)
        guard next != ruleSet else { return }
        ruleSet = next
        do {
            try persist(next)
            lastError = nil
        } catch {
            lastError = "Không lưu được rules.json: " + error.localizedDescription
            Self.logger.error("save rules failed: \(String(describing: error), privacy: .public)")
        }
        let apply = apply
        Task { await apply(next) }
    }

    public func applyCurrent() async {
        await apply(ruleSet)
    }

    @discardableResult
    public func reloadFromDisk(_ next: RuleSet) -> Bool {
        guard next != ruleSet else { return false }
        ruleSet = next
        lastError = nil
        let apply = apply
        Task { await apply(next) }
        return true
    }

    public func save(_ rule: Rule) {
        commit { set in
            if let index = set.rules.firstIndex(where: { $0.id == rule.id }) {
                set.rules[index] = rule
            } else {
                set.rules.append(rule)
            }
        }
    }

    public func delete(_ id: UUID) {
        commit { $0.rules.removeAll { $0.id == id } }
    }

    public func duplicate(_ id: UUID) {
        commit { set in
            guard let index = set.rules.firstIndex(where: { $0.id == id }) else { return }
            var copy = set.rules[index]
            copy.id = UUID()
            copy.name += " (bản sao)"
            set.rules.insert(copy, at: index + 1)
        }
    }

    public func setEnabled(_ id: UUID, _ enabled: Bool) {
        commit { set in
            guard let index = set.rules.firstIndex(where: { $0.id == id }) else { return }
            set.rules[index].isEnabled = enabled
        }
    }

    public func setGroupEnabled(_ kind: RuleKind, _ enabled: Bool) {
        commit { set in
            for index in set.rules.indices where set.rules[index].action.kind == kind {
                set.rules[index].isEnabled = enabled
            }
        }
    }

    public func move(_ kind: RuleKind, from source: IndexSet, to destination: Int) {
        commit { set in
            var group = set.rules.filter { $0.action.kind == kind }
            group.move(fromOffsets: source, toOffset: destination)
            var iterator = group.makeIterator()
            set.rules = set.rules.map { $0.action.kind == kind ? iterator.next()! : $0 }
        }
    }

    public func setAllowListEnabled(_ enabled: Bool) {
        commit { $0.allowListEnabled = enabled }
    }

    public func addAllowPattern(_ pattern: String) {
        let trimmed = pattern.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        commit { set in
            guard !set.allowList.contains(where: { $0.pattern == trimmed }) else { return }
            set.allowList.append(RuleMatcher(pattern: trimmed))
        }
    }

    public func removeAllowPattern(at index: Int) {
        commit { set in
            guard set.allowList.indices.contains(index) else { return }
            set.allowList.remove(at: index)
        }
    }

    public func beginNew(_ kind: RuleKind, prefill url: String = "", method: String? = nil) {
        var draft = RuleDraft.new(kind, url: url, method: method)
        draft.testURL = testURL(url)
        editing = draft
    }

    public func testURL(_ given: String) -> String {
        given.isEmpty ? (selectedURL() ?? "") : given
    }

    public func beginEdit(_ id: UUID) {
        guard let rule = ruleSet.rules.first(where: { $0.id == id }) else { return }
        var draft = RuleDraft(rule: rule)
        if draft.testURL.isEmpty { draft.testURL = testURL("") }
        editing = draft
    }

    @discardableResult
    public func mapLocal(from record: FlowRecord) throws -> Rule {
        let flow = record.fullFlow
        let headers = flow.response?.headers ?? []
        let body = (try? BodyDecoder.decode(flow.responseBody, headers: headers)) ?? flow.responseBody
        try FileManager.default.createDirectory(at: mapLocalDirectory, withIntermediateDirectories: true)
        let file = mapLocalDirectory.appending(path: Self.fileName(for: record))
        try body.write(to: file, options: .atomic)
        let skipped: Set<String> = ["content-encoding", "content-length", "transfer-encoding", "connection", "date"]
        let rule = Rule(
            name: "Map Local " + record.host + record.pathAndQuery.prefix { $0 != "?" },
            matcher: Self.exactPathMatcher(record),
            action: .mapLocal(MapLocalResponse(
                statusCode: flow.response?.statusCode ?? 200,
                headers: headers.filter { !skipped.contains($0.name.lowercased()) },
                filePath: file.path
            ))
        )
        save(rule)
        return rule
    }

    public var breakpoints: [BreakpointRule] { ruleSet.breakpoints }

    public func saveBreakpoint(_ rule: BreakpointRule) {
        commit { set in
            if let index = set.breakpoints.firstIndex(where: { $0.id == rule.id }) {
                set.breakpoints[index] = rule
            } else {
                set.breakpoints.append(rule)
            }
        }
    }

    public func deleteBreakpoint(_ id: UUID) {
        commit { $0.breakpoints.removeAll { $0.id == id } }
    }

    public func setBreakpointEnabled(_ id: UUID, _ enabled: Bool) {
        commit { set in
            guard let index = set.breakpoints.firstIndex(where: { $0.id == id }) else { return }
            set.breakpoints[index].isEnabled = enabled
        }
    }

    public func duplicateBreakpoint(_ id: UUID) {
        commit { set in
            guard let index = set.breakpoints.firstIndex(where: { $0.id == id }) else { return }
            var copy = set.breakpoints[index]
            copy.id = UUID()
            copy.name += " (bản sao)"
            set.breakpoints.insert(copy, at: index + 1)
        }
    }

    public func setBreakpointsEnabled(_ enabled: Bool) {
        commit { set in
            for index in set.breakpoints.indices { set.breakpoints[index].isEnabled = enabled }
        }
    }

    public func moveBreakpoints(from source: IndexSet, to destination: Int) {
        commit { $0.breakpoints.move(fromOffsets: source, toOffset: destination) }
    }

    public func beginNewBreakpoint(matcher: RuleMatcher = RuleMatcher(pattern: ""), name: String = "Breakpoint", testURL: String = "") {
        editingBreakpoint = BreakpointDraft(rule: BreakpointRule(name: name, matcher: matcher), testURL: self.testURL(testURL))
    }

    public func beginBreakpoint(for record: FlowRecord) {
        beginNewBreakpoint(matcher: Self.exactPathMatcher(record), name: "Breakpoint " + record.host + record.pathAndQuery.prefix { $0 != "?" }, testURL: record.displayURL)
    }

    public func beginEditBreakpoint(_ id: UUID) {
        guard let rule = ruleSet.breakpoints.first(where: { $0.id == id }) else { return }
        editingBreakpoint = BreakpointDraft(rule: rule, testURL: testURL(""))
    }

    public func blockHost(_ host: String) {
        save(Rule(name: "Chặn " + host, matcher: RuleMatcher(pattern: RuleTester.hostPattern(host)), action: .block(.default)))
    }

    public func recordOnlyHost(_ host: String) {
        commit { set in
            set.allowList = [RuleMatcher(pattern: RuleTester.hostPattern(host))]
            set.allowListEnabled = true
        }
    }

    public static func exactPathMatcher(_ record: FlowRecord) -> RuleMatcher {
        let base = NSRegularExpression.escapedPattern(for: urlWithoutQuery(record))
        return RuleMatcher(mode: .regex, pattern: "^" + base + "(?:[?#].*)?$", methods: [record.flow.request.method.uppercased()])
    }

    public static func urlWithoutQuery(_ record: FlowRecord) -> String {
        let url = record.displayURL
        return url.firstIndex(of: "?").map { String(url[..<$0]) } ?? url
    }

    static func fileName(for record: FlowRecord) -> String {
        let base = (record.host + record.pathAndQuery.prefix { $0 != "?" })
            .map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }
        let type = record.flow.response.flatMap { HeaderLookup.value("Content-Type", in: $0.headers) }?.lowercased() ?? ""
        let ext = type.contains("json") ? "json" : type.contains("html") ? "html" : type.hasPrefix("image/png") ? "png" : type.hasPrefix("text/") ? "txt" : "bin"
        return String(String(base).prefix(80)) + "-" + record.id.uuidString.prefix(6).lowercased() + "." + ext
    }
}

public struct RuleDraft: Identifiable, Equatable, Sendable {
    public enum BodySource: String, CaseIterable, Sendable {
        case inline, file, directory
    }

    public var id: UUID
    public var kind: RuleKind
    public var name: String
    public var isEnabled: Bool
    public var mode: RuleMatcher.Mode
    public var pattern: String
    public var methods: Set<String>
    public var includeSubpaths: Bool
    public var testURL: String
    public var statusCode: String
    public var headersText: String
    public var bodySource: BodySource
    public var bodyText: String
    public var bodyData: Data?
    public var filePath: String
    public var directoryPath: String
    public var remoteScheme: String
    public var remoteHost: String
    public var remotePort: String
    public var remotePath: String
    public var remoteQuery: String
    public var preserveHost: Bool
    public var blockDrops: Bool
    public var blockStatus: String

    public static let commonMethods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    static func new(_ kind: RuleKind, url: String, method: String?) -> RuleDraft {
        let title = switch kind {
        case .mapLocal: "Map Local"
        case .mapRemote: "Map Remote"
        case .block: "Chặn"
        case .breakpoint: "Breakpoint"
        case .script: "Script"
        }
        return RuleDraft(
            id: UUID(), kind: kind, name: title + (url.isEmpty ? "" : " " + (URL(string: url)?.host ?? url)), isEnabled: true,
            mode: .wildcard, pattern: url, methods: method.map { [$0.uppercased()] } ?? [], includeSubpaths: true, testURL: url,
            statusCode: "200", headersText: "Content-Type: application/json", bodySource: .inline, bodyText: "", bodyData: nil,
            filePath: "", directoryPath: "", remoteScheme: "", remoteHost: "", remotePort: "", remotePath: "", remoteQuery: "",
            preserveHost: false, blockDrops: false, blockStatus: "403"
        )
    }

    init(id: UUID, kind: RuleKind, name: String, isEnabled: Bool, mode: RuleMatcher.Mode, pattern: String, methods: Set<String>, includeSubpaths: Bool, testURL: String, statusCode: String, headersText: String, bodySource: BodySource, bodyText: String, bodyData: Data?, filePath: String, directoryPath: String, remoteScheme: String, remoteHost: String, remotePort: String, remotePath: String, remoteQuery: String, preserveHost: Bool, blockDrops: Bool, blockStatus: String) {
        self.id = id
        self.kind = kind
        self.name = name
        self.isEnabled = isEnabled
        self.mode = mode
        self.pattern = pattern
        self.methods = methods
        self.includeSubpaths = includeSubpaths
        self.testURL = testURL
        self.statusCode = statusCode
        self.headersText = headersText
        self.bodySource = bodySource
        self.bodyText = bodyText
        self.bodyData = bodyData
        self.filePath = filePath
        self.directoryPath = directoryPath
        self.remoteScheme = remoteScheme
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.remotePath = remotePath
        self.remoteQuery = remoteQuery
        self.preserveHost = preserveHost
        self.blockDrops = blockDrops
        self.blockStatus = blockStatus
    }

    public init(rule: Rule) {
        var draft = RuleDraft.new(rule.action.kind, url: "", method: nil)
        draft.id = rule.id
        draft.name = rule.name
        draft.isEnabled = rule.isEnabled
        draft.mode = rule.matcher.mode
        draft.pattern = rule.matcher.pattern
        draft.methods = Set(rule.matcher.methods.map { $0.uppercased() })
        draft.includeSubpaths = rule.matcher.includeSubpaths
        switch rule.action {
        case .mapLocal(let response):
            draft.statusCode = String(response.statusCode)
            draft.headersText = response.headers.map { $0.name + ": " + $0.value }.joined(separator: "\n")
            if let directory = response.directoryPath {
                draft.bodySource = .directory
                draft.directoryPath = directory
            } else if let file = response.filePath {
                draft.bodySource = .file
                draft.filePath = file
            } else if let body = response.body {
                if let text = String(data: body, encoding: .utf8) {
                    draft.bodyText = text
                } else {
                    draft.bodyData = body
                }
            }
        case .mapRemote(let target):
            draft.remoteScheme = target.scheme ?? ""
            draft.remoteHost = target.host ?? ""
            draft.remotePort = target.port.map(String.init) ?? ""
            draft.remotePath = target.path ?? ""
            draft.remoteQuery = target.query ?? ""
            draft.preserveHost = target.preserveHostHeader
        case .block(let behavior):
            switch behavior {
            case .dropConnection: draft.blockDrops = true
            case .returnStatus(let status): draft.blockStatus = String(status)
            }
        }
        self = draft
    }

    public var matcher: RuleMatcher {
        RuleMatcher(mode: mode, pattern: pattern.trimmingCharacters(in: .whitespaces), methods: RuleDraft.commonMethods.filter(methods.contains), includeSubpaths: includeSubpaths)
    }

    public var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Cần đặt tên" }
        if pattern.trimmingCharacters(in: .whitespaces).isEmpty { return "Cần nhập pattern" }
        if let error = RuleTester.validationError(matcher) { return error }
        switch kind {
        case .mapLocal:
            guard let status = Int(statusCode), (100...599).contains(status) else { return "Status phải từ 100 đến 599" }
            if bodySource == .file && filePath.isEmpty { return "Chọn file body" }
            if bodySource == .directory && directoryPath.isEmpty { return "Chọn thư mục" }
        case .mapRemote:
            if [remoteScheme, remoteHost, remotePort, remotePath, remoteQuery].allSatisfy(\.isEmpty) { return "Nhập ít nhất một trường đích" }
            if !remotePort.isEmpty && Int(remotePort) == nil { return "Port phải là số" }
        case .block:
            if !blockDrops, Int(blockStatus) == nil { return "Status phải là số" }
        case .breakpoint:
            return "Breakpoint sửa ở nhóm Breakpoint"
        case .script:
            return "Script sửa ở nhóm Script"
        }
        return nil
    }

    public var testResult: PatternTestResult {
        RuleTester.test(matcher, url: testURL, method: methods.count == 1 ? methods.first! : (methods.first ?? "GET"))
    }

    public var rule: Rule {
        let action: RuleAction
        switch kind {
        case .mapLocal:
            let headers = headersText.split(whereSeparator: \.isNewline).compactMap { line -> HTTPHeader? in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                return name.isEmpty ? nil : HTTPHeader(name: name, value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            }
            let response = switch bodySource {
            case .inline: MapLocalResponse(statusCode: Int(statusCode) ?? 200, headers: headers, body: bodyData ?? Data(bodyText.utf8))
            case .file: MapLocalResponse(statusCode: Int(statusCode) ?? 200, headers: headers, filePath: filePath)
            case .directory: MapLocalResponse(statusCode: Int(statusCode) ?? 200, headers: headers, directoryPath: directoryPath)
            }
            action = .mapLocal(response)
        case .mapRemote:
            func value(_ text: String) -> String? {
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                return trimmed.isEmpty ? nil : trimmed
            }
            action = .mapRemote(MapRemoteTarget(scheme: value(remoteScheme), host: value(remoteHost), port: Int(remotePort), path: value(remotePath), query: value(remoteQuery), preserveHostHeader: preserveHost))
        case .block, .breakpoint, .script:
            action = .block(blockDrops ? .dropConnection : .returnStatus(Int(blockStatus) ?? 403))
        }
        return Rule(id: id, name: name.trimmingCharacters(in: .whitespaces), isEnabled: isEnabled, matcher: matcher, action: action)
    }
}

public struct BreakpointDraft: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var mode: RuleMatcher.Mode
    public var pattern: String
    public var methods: Set<String>
    public var includeSubpaths: Bool
    public var onRequest: Bool
    public var onResponse: Bool
    public var testURL: String

    public init(rule: BreakpointRule, testURL: String) {
        id = rule.id
        name = rule.name
        isEnabled = rule.isEnabled
        mode = rule.matcher.mode
        pattern = rule.matcher.pattern
        methods = Set(rule.matcher.methods.map { $0.uppercased() })
        includeSubpaths = rule.matcher.includeSubpaths
        onRequest = rule.onRequest
        onResponse = rule.onResponse
        self.testURL = testURL
    }

    public var matcher: RuleMatcher {
        RuleMatcher(mode: mode, pattern: pattern.trimmingCharacters(in: .whitespaces), methods: RuleDraft.commonMethods.filter(methods.contains), includeSubpaths: includeSubpaths)
    }

    public var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Cần đặt tên" }
        if pattern.trimmingCharacters(in: .whitespaces).isEmpty { return "Cần nhập pattern" }
        if let error = RuleTester.validationError(matcher) { return error }
        if !onRequest && !onResponse { return "Chọn ít nhất một pha: request hoặc response" }
        return nil
    }

    public var testResult: PatternTestResult {
        RuleTester.test(matcher, url: testURL, method: methods.first ?? "GET")
    }

    public var rule: BreakpointRule {
        BreakpointRule(id: id, name: name.trimmingCharacters(in: .whitespaces), isEnabled: isEnabled, matcher: matcher, onRequest: onRequest, onResponse: onResponse)
    }
}

public struct BreakpointEditDraft: Equatable, Sendable {
    public var phase: BreakpointPhase
    public var method: String
    public var url: String
    public var statusCode: String
    public var headersText: String
    public var bodyText: String
    public var bodyIsBinary: Bool

    public init(hit: BreakpointHit) {
        phase = hit.phase
        method = hit.request.method
        url = hit.request.url.absoluteString
        statusCode = hit.response.map { String($0.statusCode) } ?? ""
        let headers = hit.phase == .request ? hit.request.headers : (hit.response?.headers ?? [])
        headersText = headers.map { $0.name + ": " + $0.value }.joined(separator: "\n")
        let body = hit.phase == .request ? hit.requestBody : (hit.responseBody ?? Data())
        if !body.contains(0), let text = String(data: body, encoding: .utf8) {
            bodyText = text
            bodyIsBinary = false
        } else {
            bodyText = ""
            bodyIsBinary = true
        }
    }

    public var headers: [HTTPHeader] {
        headersText.split(whereSeparator: \.isNewline).compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : HTTPHeader(name: name, value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
    }

    public var validationError: String? {
        switch phase {
        case .request:
            if method.trimmingCharacters(in: .whitespaces).isEmpty { return "Method không được trống" }
            guard let parsed = URL(string: url), parsed.scheme != nil, parsed.host != nil else { return "URL không hợp lệ" }
        case .response:
            guard let status = Int(statusCode), (100...599).contains(status) else { return "Status phải từ 100 đến 599" }
        }
        return nil
    }

    public var edit: BreakpointEdit {
        let body = bodyIsBinary ? nil : Data(bodyText.utf8)
        switch phase {
        case .request:
            return BreakpointEdit(method: method.trimmingCharacters(in: .whitespaces).uppercased(), url: URL(string: url), headers: headers, body: body)
        case .response:
            return BreakpointEdit(statusCode: Int(statusCode), headers: headers, body: body)
        }
    }
}
