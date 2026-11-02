import Domain
import Foundation

public struct RemoteAccessStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/proxy_woman/remote-access.json")
    }

    public func load() throws -> RemoteAccessSettings {
        guard FileManager.default.fileExists(atPath: url.path) else { return RemoteAccessSettings() }
        return try JSONDecoder().decode(RemoteAccessSettings.self, from: Data(contentsOf: url))
    }

    public func save(_ settings: RemoteAccessSettings) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(settings).write(to: url, options: .atomic)
    }
}
