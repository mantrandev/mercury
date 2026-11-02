import Domain
import Foundation

public struct ScriptDraft: Identifiable, Equatable, Sendable {
    public static let template = #"""
function onRequest(context, request) {
  // Chạy trước khi request đi tới server.
  // request.method, request.url, request.headers, request.body (chuỗi)

  // Ví dụ: thêm header
  request.headers["X-Debug"] = "1";

  // Ví dụ: sửa body JSON
  // const body = JSON.parse(request.body || "{}");
  // body.coupon = "FALL26";
  // request.body = JSON.stringify(body);

  console.log("onRequest", request.method, request.url);
  return request;
}

function onResponse(context, request, response) {
  // Chạy khi có response, trước khi trả cho client.
  // response.statusCode, response.headers, response.body (chuỗi)

  // Ví dụ: đổi một trường trong JSON
  // const body = JSON.parse(response.body);
  // body.paid = true;
  // response.body = JSON.stringify(body);

  // Ví dụ: xoá header
  delete response.headers["Cache-Control"];

  console.log("onResponse", response.statusCode);
  return response;
}
"""#

    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var mode: RuleMatcher.Mode
    public var pattern: String
    public var methods: Set<String>
    public var includeSubpaths: Bool
    public var source: String
    public var testURL: String

    public init(rule: ScriptRule, testURL: String) {
        id = rule.id
        name = rule.name
        isEnabled = rule.isEnabled
        mode = rule.matcher.mode
        pattern = rule.matcher.pattern
        methods = Set(rule.matcher.methods.map { $0.uppercased() })
        includeSubpaths = rule.matcher.includeSubpaths
        source = rule.source
        self.testURL = testURL
    }

    public var matcher: RuleMatcher {
        RuleMatcher(mode: mode, pattern: pattern.trimmingCharacters(in: .whitespaces), methods: RuleDraft.commonMethods.filter(methods.contains), includeSubpaths: includeSubpaths)
    }

    public var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Cần đặt tên" }
        if pattern.trimmingCharacters(in: .whitespaces).isEmpty { return "Cần nhập pattern" }
        if let error = RuleTester.validationError(matcher) { return error }
        if !source.contains("onRequest") && !source.contains("onResponse") { return "Script cần hàm onRequest hoặc onResponse" }
        return nil
    }

    public var testResult: PatternTestResult {
        RuleTester.test(matcher, url: testURL, method: methods.first ?? "GET")
    }

    public var rule: ScriptRule {
        ScriptRule(id: id, name: name.trimmingCharacters(in: .whitespaces), isEnabled: isEnabled, matcher: matcher, source: source)
    }
}

extension RulesModel {
    public var scripts: [ScriptRule] { ruleSet.scripts }

    public func saveScript(_ rule: ScriptRule) {
        commit { set in
            if let index = set.scripts.firstIndex(where: { $0.id == rule.id }) {
                set.scripts[index] = rule
            } else {
                set.scripts.append(rule)
            }
        }
    }

    public func deleteScript(_ id: UUID) {
        commit { $0.scripts.removeAll { $0.id == id } }
    }

    public func setScriptEnabled(_ id: UUID, _ enabled: Bool) {
        commit { set in
            guard let index = set.scripts.firstIndex(where: { $0.id == id }) else { return }
            set.scripts[index].isEnabled = enabled
        }
    }

    public func setScriptsEnabled(_ enabled: Bool) {
        commit { set in
            for index in set.scripts.indices { set.scripts[index].isEnabled = enabled }
        }
    }

    public func duplicateScript(_ id: UUID) {
        commit { set in
            guard let index = set.scripts.firstIndex(where: { $0.id == id }) else { return }
            var copy = set.scripts[index]
            copy.id = UUID()
            copy.name += " (bản sao)"
            set.scripts.insert(copy, at: index + 1)
        }
    }

    public func moveScripts(from source: IndexSet, to destination: Int) {
        commit { $0.scripts.move(fromOffsets: source, toOffset: destination) }
    }

    public func beginNewScript(matcher: RuleMatcher = RuleMatcher(pattern: ""), name: String = "Script", testURL: String = "") {
        editingScript = ScriptDraft(rule: ScriptRule(name: name, matcher: matcher, source: ScriptDraft.template), testURL: self.testURL(testURL))
    }

    public func beginScript(for record: FlowRecord) {
        beginNewScript(matcher: Self.exactPathMatcher(record), name: "Script " + record.host + record.pathAndQuery.prefix { $0 != "?" }, testURL: record.displayURL)
    }

    public func beginEditScript(_ id: UUID) {
        guard let rule = ruleSet.scripts.first(where: { $0.id == id }) else { return }
        editingScript = ScriptDraft(rule: rule, testURL: testURL(""))
    }
}

public enum JSTokenKind: Equatable, Sendable {
    case keyword
    case string
    case comment
    case number
}

public struct JSToken: Equatable, Sendable {
    public var kind: JSTokenKind
    public var range: Range<Int>
}

public enum JSHighlighter {
    static let keywords: Set<String> = [
        "async", "await", "break", "case", "catch", "class", "const", "continue", "default", "delete", "do", "else",
        "export", "false", "finally", "for", "function", "if", "import", "in", "instanceof", "let", "new", "null",
        "of", "return", "switch", "this", "throw", "true", "try", "typeof", "undefined", "var", "void", "while",
    ]

    public static func tokens(_ source: String) -> [JSToken] {
        let chars = Array(source.utf16)
        var result: [JSToken] = []
        var index = 0
        func isIdentifier(_ c: UInt16) -> Bool {
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x24
        }
        while index < chars.count {
            let c = chars[index]
            let next = index + 1 < chars.count ? chars[index + 1] : 0
            if c == 0x2F && next == 0x2F {
                var end = index
                while end < chars.count && chars[end] != 0x0A { end += 1 }
                result.append(JSToken(kind: .comment, range: index..<end))
                index = end
            } else if c == 0x2F && next == 0x2A {
                var end = index + 2
                while end + 1 < chars.count && !(chars[end] == 0x2A && chars[end + 1] == 0x2F) { end += 1 }
                end = min(chars.count, end + 2)
                result.append(JSToken(kind: .comment, range: index..<end))
                index = end
            } else if c == 0x22 || c == 0x27 || c == 0x60 {
                var end = index + 1
                while end < chars.count {
                    if chars[end] == 0x5C {
                        end += 2
                        continue
                    }
                    if chars[end] == c {
                        end += 1
                        break
                    }
                    if chars[end] == 0x0A && c != 0x60 { break }
                    end += 1
                }
                end = min(chars.count, end)
                result.append(JSToken(kind: .string, range: index..<end))
                index = end
            } else if c >= 0x30 && c <= 0x39 && (index == 0 || !isIdentifier(chars[index - 1])) {
                var end = index
                while end < chars.count && (isIdentifier(chars[end]) || chars[end] == 0x2E) { end += 1 }
                result.append(JSToken(kind: .number, range: index..<end))
                index = end
            } else if isIdentifier(c) {
                var end = index
                while end < chars.count && isIdentifier(chars[end]) { end += 1 }
                let word = String(utf16CodeUnits: Array(chars[index..<end]), count: end - index)
                if keywords.contains(word) { result.append(JSToken(kind: .keyword, range: index..<end)) }
                index = end
            } else {
                index += 1
            }
        }
        return result
    }
}
