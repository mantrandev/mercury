import Domain
import Foundation

public struct SessionItem: Sendable, Equatable {
    public var flow: Flow
    public var decodedResponse: Data?
    public var annotation: FlowAnnotation

    public init(flow: Flow, decodedResponse: Data? = nil, annotation: FlowAnnotation = FlowAnnotation()) {
        self.flow = flow
        self.decodedResponse = decodedResponse
        self.annotation = annotation
    }
}

public struct SessionArchiver: Sendable {
    public var encode: @Sendable ([SessionItem]) throws -> Data
    public var decode: @Sendable (Data) throws -> [SessionItem]

    public init(encode: @escaping @Sendable ([SessionItem]) throws -> Data, decode: @escaping @Sendable (Data) throws -> [SessionItem]) {
        self.encode = encode
        self.decode = decode
    }
}

public enum ExportScope: Sendable {
    case all
    case selected
    case filtered
}

public enum RecentSessions {
    public static let key = "mercury.recentSessions"
    public static let limit = 8

    public static func parse(_ text: String) -> [URL] {
        text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    }

    public static func list(_ defaults: UserDefaults = .standard) -> [URL] {
        parse(defaults.string(forKey: key) ?? "")
    }

    public static func add(_ url: URL, _ defaults: UserDefaults = .standard) {
        var paths = list(defaults).map(\.path)
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        defaults.set(paths.prefix(limit).joined(separator: "\n"), forKey: key)
    }

    public static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
