import Domain
import Foundation
import JavaScriptCore
import os

public struct ScriptMessage: Sendable, Equatable {
    public var method: String?
    public var url: String?
    public var status: Int?
    public var headers: [HTTPHeader]
    public var body: Data

    public init(method: String? = nil, url: String? = nil, status: Int? = nil, headers: [HTTPHeader], body: Data = Data()) {
        self.method = method
        self.url = url
        self.status = status
        self.headers = headers
        self.body = body
    }
}

public struct ScriptRunResult: Sendable {
    public var message: ScriptMessage?
    public var changed: [String]
    public var logs: [String]
    public var error: String?
    public var ran: Bool
    public var hasOnResponse: Bool

    public init(
        message: ScriptMessage? = nil,
        changed: [String] = [],
        logs: [String] = [],
        error: String? = nil,
        ran: Bool = false,
        hasOnResponse: Bool = false
    ) {
        self.hasOnResponse = hasOnResponse
        self.message = message
        self.changed = changed
        self.logs = logs
        self.error = error
        self.ran = ran
    }
}

@_silgen_name("JSContextGroupSetExecutionTimeLimit")
private func setExecutionTimeLimit(
    _ group: JSContextGroupRef,
    _ limit: Double,
    _ callback: (@convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool)?,
    _ context: UnsafeMutableRawPointer?
)

public final class ScriptHost: @unchecked Sendable {
    public static let maxLogLines = 200
    public static let maxLogLineLength = 2000

    private final class LogSink {
        var lines: [String] = []

        func append(_ line: String) {
            guard lines.count < ScriptHost.maxLogLines else { return }
            lines.append(String(line.prefix(ScriptHost.maxLogLineLength)))
        }
    }

    private final class Worker: @unchecked Sendable {
        let source: String
        let queue: DispatchQueue
        var context: JSContext?
        let sink = LogSink()

        init(source: String, label: String) {
            self.source = source
            queue = DispatchQueue(label: label)
        }
    }

    private let timeout: TimeInterval
    private let workers = OSAllocatedUnfairLock(initialState: [UUID: Worker]())
    private let limiter: DispatchSemaphore

    public init(timeout: TimeInterval = 1, maxConcurrentScripts: Int = ProcessInfo.processInfo.activeProcessorCount) {
        self.timeout = timeout
        limiter = DispatchSemaphore(value: max(2, maxConcurrentScripts))
    }

    private func worker(for rule: ScriptRule) -> Worker {
        workers.withLock { workers in
            if let existing = workers[rule.id], existing.source == rule.source {
                return existing
            }
            let created = Worker(source: rule.source, label: "proxy_woman.scripting.\(rule.id.uuidString)")
            workers[rule.id] = created
            return created
        }
    }

    private func submit(_ rule: ScriptRule, _ work: @escaping @Sendable (Worker) -> ScriptRunResult, completion: @escaping @Sendable (ScriptRunResult) -> Void) {
        let worker = worker(for: rule)
        let limiter = limiter
        worker.queue.async {
            limiter.wait()
            let result = work(worker)
            limiter.signal()
            completion(result)
        }
    }

    public func onRequest(_ rule: ScriptRule, request: ScriptMessage, completion: @escaping @Sendable (ScriptRunResult) -> Void) {
        submit(rule, { worker in
            self.run(rule, worker: worker, function: "onRequest", messages: [request], editable: 0, isResponse: false)
        }, completion: completion)
    }

    public func onResponse(
        _ rule: ScriptRule,
        request: ScriptMessage,
        response: ScriptMessage,
        completion: @escaping @Sendable (ScriptRunResult) -> Void
    ) {
        submit(rule, { worker in
            self.run(rule, worker: worker, function: "onResponse", messages: [request, response], editable: 1, isResponse: true)
        }, completion: completion)
    }

    private func run(_ rule: ScriptRule, worker: Worker, function name: String, messages: [ScriptMessage], editable: Int, isResponse: Bool) -> ScriptRunResult {
        let context: JSContext
        worker.sink.lines.removeAll()
        do {
            context = try prepare(rule, worker: worker)
        } catch {
            worker.context = nil
            return ScriptRunResult(logs: worker.sink.lines, error: "\(error)", ran: true)
        }
        let entry = worker
        let hasOnResponse = Self.isFunction("onResponse", in: context)
        guard Self.isFunction(name, in: context), let function = context.objectForKeyedSubscript(name) else {
            return ScriptRunResult(logs: entry.sink.lines, hasOnResponse: hasOnResponse)
        }
        let info = JSValue(newObjectIn: context)
        info?.setObject(rule.name, forKeyedSubscript: "ruleName")
        info?.setObject(rule.id.uuidString, forKeyedSubscript: "ruleID")
        let values = messages.enumerated().map { index, message in
            makeObject(message, in: context, isResponse: isResponse && index == 1)
        }
        let started = Date()
        let returned = function.call(withArguments: [info as Any] + values)
        if let exception = context.exception {
            context.exception = nil
            let elapsed = Date().timeIntervalSince(started)
            let message = elapsed >= timeout
                ? "script chạy quá \(Self.describe(timeout)), đã bị dừng"
                : Self.describe(exception: exception)
            if elapsed >= timeout {
                worker.context = nil
            }
            return ScriptRunResult(logs: entry.sink.lines, error: message, ran: true, hasOnResponse: hasOnResponse)
        }
        let target = (returned?.isObject == true) ? returned! : values[editable]
        let original = messages[editable]
        let (updated, changed) = read(target, original: original, in: context, isResponse: isResponse)
        return ScriptRunResult(message: updated, changed: changed, logs: entry.sink.lines, ran: true, hasOnResponse: hasOnResponse)
    }

    private struct ScriptFailure: Error, CustomStringConvertible {
        let description: String
    }

    private func prepare(_ rule: ScriptRule, worker: Worker) throws -> JSContext {
        if let context = worker.context {
            return context
        }
        guard let context = JSContext() else { throw ScriptFailure(description: "không tạo được JSContext") }
        setExecutionTimeLimit(JSContextGetGroup(context.jsGlobalContextRef), timeout, { _, _ in true }, nil)
        let sink = worker.sink
        let console = JSValue(newObjectIn: context)
        for level in ["log", "info", "warn", "error", "debug"] {
            let logger: @convention(block) () -> Void = {
                let parts = (JSContext.currentArguments() as? [JSValue] ?? []).map { value -> String in
                    if value.isObject, let json = JSContext.current()?.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [value]), json.isString {
                        return json.toString()
                    }
                    return value.toString() ?? ""
                }
                sink.append((level == "log" ? "" : "[\(level)] ") + parts.joined(separator: " "))
            }
            console?.setObject(logger, forKeyedSubscript: level as NSString)
        }
        context.setObject(console, forKeyedSubscript: "console" as NSString)
        let started = Date()
        context.evaluateScript(rule.source, withSourceURL: URL(string: "script://\(rule.id.uuidString)"))
        if let exception = context.exception {
            let message = Date().timeIntervalSince(started) >= timeout
                ? "script chạy quá \(Self.describe(timeout)), đã bị dừng"
                : Self.describe(exception: exception)
            throw ScriptFailure(description: message)
        }
        worker.context = context
        return context
    }

    private func makeObject(_ message: ScriptMessage, in context: JSContext, isResponse: Bool) -> JSValue {
        let object = JSValue(newObjectIn: context)!
        if isResponse {
            object.setObject(message.status ?? 200, forKeyedSubscript: "status")
        } else {
            object.setObject(message.method ?? "GET", forKeyedSubscript: "method")
            object.setObject(message.url ?? "", forKeyedSubscript: "url")
        }
        let headers = JSValue(newObjectIn: context)!
        for (name, values) in Self.grouped(message.headers) {
            if values.count == 1 {
                headers.setObject(values[0], forKeyedSubscript: name as NSString)
            } else {
                headers.setObject(values, forKeyedSubscript: name as NSString)
            }
        }
        object.setObject(headers, forKeyedSubscript: "headers")
        if let text = String(data: message.body, encoding: .utf8) {
            object.setObject(text, forKeyedSubscript: "body")
        } else {
            object.setObject(NSNull(), forKeyedSubscript: "body")
        }
        object.setObject(message.body.base64EncodedString(), forKeyedSubscript: "bodyBase64")
        return object
    }

    private func read(_ object: JSValue, original: ScriptMessage, in context: JSContext, isResponse: Bool) -> (ScriptMessage, [String]) {
        var updated = original
        var changed: [String] = []
        if isResponse {
            if let status = object.objectForKeyedSubscript("status"), status.isNumber {
                let code = Int(status.toInt32())
                if code != original.status, (100...999).contains(code) {
                    updated.status = code
                    changed.append("status")
                }
            }
        } else {
            if let method = object.objectForKeyedSubscript("method"), method.isString, let text = method.toString(), !text.isEmpty,
               text != original.method {
                updated.method = text.uppercased()
                changed.append("method")
            }
            if let url = object.objectForKeyedSubscript("url"), url.isString, let text = url.toString(), text != original.url {
                updated.url = text
                changed.append("URL")
            }
        }
        if let headers = object.objectForKeyedSubscript("headers"), headers.isObject,
           let keys = context.objectForKeyedSubscript("Object")?.invokeMethod("keys", withArguments: [headers])?.toArray() as? [String] {
            let edited: [(name: String, values: [String])] = keys.compactMap { key in
                guard let value = headers.objectForKeyedSubscript(key), !value.isUndefined, !value.isNull else { return nil }
                if value.isArray {
                    let items = (value.toArray() ?? []).compactMap { item -> String? in
                        item is NSNull ? nil : "\(item)"
                    }
                    return items.isEmpty ? nil : (key, items)
                }
                return (key, [value.toString() ?? ""])
            }
            let list = Self.rebuild(original: original.headers, edited: edited)
            if list != original.headers {
                updated.headers = list
                changed.append("header")
            }
        }
        let originalBase64 = original.body.base64EncodedString()
        let originalText = String(data: original.body, encoding: .utf8)
        var newBody: Data?
        if let base64 = object.objectForKeyedSubscript("bodyBase64"), base64.isString, let text = base64.toString(), text != originalBase64 {
            newBody = Data(base64Encoded: text) ?? Data()
        } else if let body = object.objectForKeyedSubscript("body") {
            if body.isString, let text = body.toString(), text != originalText {
                newBody = Data(text.utf8)
            } else if body.isObject, let json = context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [body]), json.isString,
                      let text = json.toString(), text != originalText {
                newBody = Data(text.utf8)
            }
        }
        if let newBody, newBody != original.body {
            updated.body = newBody
            changed.append("body")
        }
        return (updated, changed)
    }

    static func grouped(_ headers: [HTTPHeader]) -> [(name: String, values: [String])] {
        var result: [(name: String, values: [String])] = []
        for header in headers {
            if let index = result.firstIndex(where: { $0.name == header.name }) {
                result[index].values.append(header.value)
            } else {
                result.append((header.name, [header.value]))
            }
        }
        return result
    }

    static func rebuild(original: [HTTPHeader], edited: [(name: String, values: [String])]) -> [HTTPHeader] {
        let originalGroups = grouped(original)
        var emitted: Set<String> = []
        var result: [HTTPHeader] = []
        for header in original {
            guard let entry = edited.first(where: { $0.name == header.name }) else { continue }
            let unchanged = originalGroups.first { $0.name == header.name }?.values == entry.values
            if unchanged {
                result.append(header)
            } else if emitted.insert(header.name).inserted {
                result += entry.values.map { HTTPHeader(name: header.name, value: $0) }
            }
        }
        let originalNames = Set(original.map(\.name))
        for entry in edited where !originalNames.contains(entry.name) {
            result += entry.values.map { HTTPHeader(name: entry.name, value: $0) }
        }
        return result
    }

    private static func isFunction(_ name: String, in context: JSContext) -> Bool {
        guard let value = context.objectForKeyedSubscript(name), value.isObject else { return false }
        return context.evaluateScript("(function (f) { return typeof f === 'function' })")?.call(withArguments: [value])?.toBool() == true
    }

    private static func describe(exception: JSValue) -> String {
        let text = exception.toString() ?? "lỗi JavaScript"
        if let line = exception.objectForKeyedSubscript("line"), line.isNumber {
            return "\(text), dòng \(line.toInt32())"
        }
        return text
    }

    private static func describe(_ seconds: TimeInterval) -> String {
        seconds == seconds.rounded() ? "\(Int(seconds))s" : "\(seconds)s"
    }
}
