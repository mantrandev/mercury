import Foundation

public enum StatusFilter: String, Sendable, CaseIterable {
    case s2xx, s3xx, s4xx, s5xx, error
}

public enum PipelineFilter: String, Sendable, CaseIterable {
    case tunnel, decrypted
}

public enum SidebarScope: Hashable, Sendable {
    case all
    case errors
    case tunnels
    case domain(String)
    case host(String)
    case app(String)
    case appDomain(String, String)
}

public enum FilterToken: Hashable, Sendable, Identifiable {
    case scheme(FlowScheme)
    case content(ContentKind)
    case status(StatusFilter)
    case pipeline(PipelineFilter)
    case scope(SidebarScope)

    public var id: Self { self }

    enum Category: Hashable {
        case scheme, content, status, pipeline, scope
    }

    var category: Category {
        switch self {
        case .scheme: .scheme
        case .content: .content
        case .status: .status
        case .pipeline: .pipeline
        case .scope: .scope
        }
    }

    public var label: String {
        switch self {
        case .scheme(let scheme): scheme == .http ? "HTTP" : "HTTPS"
        case .content(.json): "JSON"
        case .content(.form): "Form"
        case .content(.image): "Ảnh"
        case .content(.other): "Khác"
        case .status(.error): "Lỗi"
        case .status(let status): String(status.rawValue.dropFirst())
        case .pipeline(.tunnel): "Tunnel"
        case .pipeline(.decrypted): "Đã giải mã"
        case .scope(.all): "Tất cả"
        case .scope(.errors): "cần chú ý: lỗi"
        case .scope(.tunnels): "cần chú ý: tunnel"
        case .scope(.domain(let domain)): "domain:\(domain)"
        case .scope(.host(let host)): "host:\(host)"
        case .scope(.app(let app)): "app:\(app)"
        case .scope(.appDomain(let app, let domain)): "app:\(app) domain:\(domain)"
        }
    }

    func matches(_ record: FlowRecord) -> Bool {
        switch self {
        case .scheme(let scheme): record.scheme == scheme
        case .content(let kind): record.contentKind == kind
        case .status(.s2xx): record.statusClass == .success
        case .status(.s3xx): record.statusClass == .redirect
        case .status(.s4xx): record.statusClass == .clientError
        case .status(.s5xx): record.statusClass == .serverError
        case .status(.error): record.isError
        case .pipeline(.tunnel): record.isTunnel
        case .pipeline(.decrypted): record.isDecrypted
        case .scope(.all): true
        case .scope(.errors): record.isError || record.statusClass == .serverError
        case .scope(.tunnels): record.isTunnel
        case .scope(.domain(let domain)): record.rootDomain == domain
        case .scope(.host(let host)): record.host == host
        case .scope(.app(let app)): record.appKey == app
        case .scope(.appDomain(let app, let domain)): record.appKey == app && record.rootDomain == domain
        }
    }
}

public struct FilterState: Equatable, Sendable {
    public var tokens: [FilterToken]
    public var searchText: String

    public init(tokens: [FilterToken] = [], searchText: String = "") {
        self.tokens = tokens
        self.searchText = searchText
    }

    public var isActive: Bool { !tokens.isEmpty || !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    public var activeCount: Int {
        tokens.count + searchText.split(whereSeparator: \.isWhitespace).count
    }

    public func contains(_ token: FilterToken) -> Bool { tokens.contains(token) }

    public mutating func toggle(_ token: FilterToken) {
        if let index = tokens.firstIndex(of: token) {
            tokens.remove(at: index)
        } else {
            tokens.append(token)
        }
    }

    public var scheme: FlowScheme? {
        get {
            tokens.lazy.compactMap { if case .scheme(let scheme) = $0 { scheme } else { nil } }.first
        }
        set {
            tokens.removeAll { $0.category == .scheme }
            if let newValue { tokens.append(.scheme(newValue)) }
        }
    }

    public var scope: SidebarScope {
        get {
            tokens.lazy.compactMap { if case .scope(let scope) = $0 { scope } else { nil } }.first ?? .all
        }
        set {
            tokens.removeAll { $0.category == .scope }
            if newValue != .all { tokens.insert(.scope(newValue), at: 0) }
        }
    }

    public mutating func clear() {
        tokens.removeAll()
        searchText = ""
    }

    public func matches(_ record: FlowRecord) -> Bool {
        var groups: [FilterToken.Category: Bool] = [:]
        for token in tokens {
            groups[token.category] = (groups[token.category] ?? false) || token.matches(record)
        }
        guard groups.values.allSatisfy({ $0 }) else { return false }
        for term in searchText.lowercased().split(whereSeparator: \.isWhitespace) {
            guard Self.term(term, matches: record) else { return false }
        }
        return true
    }

    private static func term(_ term: Substring, matches record: FlowRecord) -> Bool {
        if let value = term.value(after: "host:") {
            return record.host.contains(value)
        }
        if let value = term.value(after: "method:") {
            return record.methodLower == value
        }
        if let value = term.value(after: "status:") {
            guard !record.statusText.isEmpty else { return false }
            let pattern = value.replacingOccurrences(of: "x", with: "")
            return record.statusText.hasPrefix(pattern)
        }
        return record.searchText.contains(term)
    }
}

private extension Substring {
    func value(after prefix: String) -> String? {
        guard hasPrefix(prefix), count > prefix.count else { return nil }
        return String(dropFirst(prefix.count))
    }
}
