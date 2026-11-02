import Domain
import Foundation

public struct RuleSetStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/proxy_woman/rules.json")
    }

    public static var mapLocalDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/proxy_woman/map-local", directoryHint: .isDirectory)
    }

    public func load() throws -> RuleSet {
        guard FileManager.default.fileExists(atPath: url.path) else { return RuleSet() }
        return try JSONDecoder().decode(RuleSet.self, from: Data(contentsOf: url))
    }

    public func save(_ ruleSet: RuleSet) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(ruleSet).write(to: url, options: .atomic)
    }
}
