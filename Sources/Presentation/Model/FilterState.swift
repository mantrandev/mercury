import Foundation

public enum StatusFilter: String, Sendable, CaseIterable, Codable {
    case s2xx, s3xx, s4xx, s5xx, error
}

public enum PipelineFilter: String, Sendable, CaseIterable, Codable {
    case modified, tunnel, decrypted
}

public enum SidebarScope: Hashable, Sendable, Codable {
    case all
    case pinned
    case errors
    case tunnels
    case domain(String)
    case host(String)
    case app(String)
    case appDomain(String, String)
}

public enum FilterToken: Hashable, Sendable, Identifiable, Codable {
    case scheme(FlowScheme)
    case httpProtocol(HTTPProtocol)
    case content(ContentKind)
    case status(StatusFilter)
    case pipeline(PipelineFilter)
    case scope(SidebarScope)

    public var id: Self { self }

    enum Category: Hashable {
        case scheme, httpProtocol, content, status, pipeline, scope
    }

    var category: Category {
        switch self {
        case .scheme: .scheme
        case .httpProtocol: .httpProtocol
        case .content: .content
        case .status: .status
        case .pipeline: .pipeline
        case .scope: .scope
        }
    }

    public var label: String {
        switch self {
        case .scheme(let scheme): scheme == .http ? "HTTP" : (scheme == .https ? "HTTPS" : "WS")
        case .httpProtocol(let version): version.rawValue
        case .content(.json): "JSON"
        case .content(.form): "Form"
        case .content(.image): "Ảnh"
        case .content(.other): "Khác"
        case .status(.error): "Lỗi"
        case .status(let status): String(status.rawValue.dropFirst())
        case .pipeline(.tunnel): "Tunnel"
        case .pipeline(.decrypted): "Đã giải mã"
        case .pipeline(.modified): "Đã sửa"
        case .scope(.all): "Tất cả"
        case .scope(.pinned): "đã ghim"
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
        case .scheme(.websocket): record.isWebSocket
        case .scheme(let scheme): record.scheme == scheme
        case .httpProtocol(let version): record.httpProtocol == version
        case .content(let kind): record.contentKind == kind
        case .status(.s2xx): record.statusClass == .success
        case .status(.s3xx): record.statusClass == .redirect
        case .status(.s4xx): record.statusClass == .clientError
        case .status(.s5xx): record.statusClass == .serverError
        case .status(.error): record.isError
        case .pipeline(.tunnel): record.isTunnel
        case .pipeline(.decrypted): record.isDecrypted
        case .pipeline(.modified): record.isModified
        case .scope(.all): true
        case .scope(.pinned): record.annotation.pinned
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
    public var searchText: String {
        didSet {
            if searchText != oldValue { query = SearchQuery(searchText) }
        }
    }
    private(set) var query: SearchQuery

    public init(tokens: [FilterToken] = [], searchText: String = "") {
        self.tokens = tokens
        self.searchText = searchText
        query = SearchQuery(searchText)
    }

    public static func == (lhs: FilterState, rhs: FilterState) -> Bool {
        lhs.tokens == rhs.tokens && lhs.searchText == rhs.searchText
    }

    public var isActive: Bool { !tokens.isEmpty || !query.terms.isEmpty }

    public var activeCount: Int {
        tokens.count + query.terms.count
    }

    public var searchIssues: [String] { query.issues }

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
        if !tokens.isEmpty {
            var groups: [FilterToken.Category: Bool] = [:]
            for token in tokens {
                groups[token.category] = (groups[token.category] ?? false) || token.matches(record)
            }
            guard groups.values.allSatisfy({ $0 }) else { return false }
        }
        return query.matches(record)
    }
}
