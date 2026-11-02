import Foundation

struct ProxyTarget: Equatable {
    private static let uriCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?[]@!$&'()*+,;=%"
    )

    let host: String
    let port: Int
    let authority: String
    let originForm: String

    init(host: String, port: Int, authority: String, originForm: String) {
        self.host = host
        self.port = port
        self.authority = authority
        self.originForm = originForm
    }

    init?(absoluteURI uri: String) {
        let lowered = uri.prefix(8).lowercased()
        guard let scheme = ["http://", "ws://"].first(where: { lowered.hasPrefix($0) }) else { return nil }
        let rest = uri.dropFirst(scheme.count)
        let authorityEnd = rest.firstIndex { "/?#".contains($0) } ?? rest.endIndex
        var authorityText = rest[..<authorityEnd]
        var origin = rest[authorityEnd...]
        if let fragment = origin.firstIndex(of: "#") {
            origin = origin[..<fragment]
        }
        if let userInfoEnd = authorityText.lastIndex(of: "@") {
            authorityText = authorityText[authorityText.index(after: userInfoEnd)...]
        }
        guard let parsed = Self.parseAuthority(authorityText, defaultPort: 80),
              let originForm = Self.originForm(origin)
        else { return nil }
        self.init(host: parsed.host, port: parsed.port, authority: parsed.authority, originForm: originForm)
    }

    static func redactingUserInfo(_ uri: String) -> String {
        guard let schemeEnd = uri.range(of: "://") else { return uri }
        let rest = uri[schemeEnd.upperBound...]
        let authorityEnd = rest.firstIndex { "/?#".contains($0) } ?? rest.endIndex
        guard let userInfoEnd = rest[..<authorityEnd].lastIndex(of: "@") else { return uri }
        return String(uri[..<schemeEnd.upperBound]) + rest[rest.index(after: userInfoEnd)...]
    }

    static func displayURL(for raw: String) -> URL {
        URL(string: raw, encodingInvalidCharacters: false) ?? URL(string: raw) ?? URL(string: "/")!
    }

    static func originForm(_ origin: Substring) -> String? {
        let raw = origin.isEmpty ? "/" : (origin.hasPrefix("?") ? "/\(origin)" : String(origin))
        return raw.addingPercentEncoding(withAllowedCharacters: uriCharacters)
    }

    static func parseAuthority(_ authority: Substring, defaultPort: Int) -> (host: String, port: Int, authority: String)? {
        let host: Substring
        let portText: Substring
        let isIPv6 = authority.hasPrefix("[")
        if isIPv6 {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = authority[authority.index(after: authority.startIndex)..<close]
            let afterHost = authority[authority.index(after: close)...]
            guard afterHost.isEmpty || afterHost.hasPrefix(":") else { return nil }
            portText = afterHost.dropFirst()
        } else if let colon = authority.lastIndex(of: ":") {
            host = authority[..<colon]
            portText = authority[authority.index(after: colon)...]
        } else {
            host = authority
            portText = ""
        }
        guard !host.isEmpty else { return nil }

        let port: Int
        if portText.isEmpty {
            port = defaultPort
        } else {
            guard portText.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let parsed = Int(portText), (1...65535).contains(parsed)
            else { return nil }
            port = parsed
        }
        let hostForHeader = isIPv6 ? "[\(host)]" : String(host)
        return (String(host), port, port == defaultPort ? hostForHeader : "\(hostForHeader):\(port)")
    }
}
