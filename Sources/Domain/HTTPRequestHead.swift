import Foundation

public struct HTTPRequestHead: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [HTTPHeader]
    public var rawURL: String?
    public var httpVersion: String

    public init(method: String, url: URL, headers: [HTTPHeader], rawURL: String? = nil, httpVersion: String = "HTTP/1.1") {
        self.method = method
        self.url = url
        self.headers = headers
        self.rawURL = rawURL
        self.httpVersion = httpVersion
    }
}
