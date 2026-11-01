import Foundation

public struct HTTPRequestHead: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [HTTPHeader]
    public var rawURL: String?

    public init(method: String, url: URL, headers: [HTTPHeader], rawURL: String? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.rawURL = rawURL
    }
}
