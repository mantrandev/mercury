import Foundation

public struct HTTPResponseHead: Sendable, Equatable {
    public var statusCode: Int
    public var headers: [HTTPHeader]

    public init(statusCode: Int, headers: [HTTPHeader]) {
        self.statusCode = statusCode
        self.headers = headers
    }
}
