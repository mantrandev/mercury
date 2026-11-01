import Foundation

public struct ClientApp: Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public var bundleIdentifier: String?
    public var bundlePath: String?
    public var executablePath: String?

    public init(pid: Int32, name: String, bundleIdentifier: String? = nil, bundlePath: String? = nil, executablePath: String? = nil) {
        self.pid = pid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
        self.executablePath = executablePath
    }
}
