import Domain
import Foundation
import UniformTypeIdentifiers

enum MapLocalLoader {
    static let streamingThreshold = 1024 * 1024

    struct Loaded: Sendable {
        let statusCode: Int
        let headers: [HTTPHeader]
        let body: Data
    }

    struct FileSource: Sendable {
        let statusCode: Int
        let headers: [HTTPHeader]
        let path: String
        let size: Int
    }

    enum Result: Sendable {
        case inline(Loaded)
        case file(FileSource)
    }

    enum Failure: Error {
        case missing(String)
        case outsideDirectory(String)
    }

    static func load(_ response: MapLocalResponse, requestPath: String, matcher: RuleMatcher) throws -> Result {
        if let directory = response.directoryPath {
            let base = URL(fileURLWithPath: directory).standardizedFileURL.resolvingSymlinksInPath()
            let relative = relativePath(requestPath: requestPath, matcher: matcher)
            let file = base.appending(path: relative).standardizedFileURL
            let basePrefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
            guard file.path.hasPrefix(basePrefix) else {
                throw Failure.outsideDirectory(relative)
            }
            if FileManager.default.fileExists(atPath: file.path), !file.resolvingSymlinksInPath().path.hasPrefix(basePrefix) {
                throw Failure.outsideDirectory(relative)
            }
            return try loadFile(file, response: response)
        }
        if let filePath = response.filePath {
            return try loadFile(URL(fileURLWithPath: filePath), response: response)
        }
        return .inline(Loaded(statusCode: response.statusCode, headers: response.headers, body: response.body ?? Data()))
    }

    private static func loadFile(_ url: URL, response: MapLocalResponse) throws -> Result {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue
        else {
            throw Failure.missing(url.path)
        }
        var headers = response.headers
        if !headers.contains(where: { $0.name.caseInsensitiveCompare("content-type") == .orderedSame }) {
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            headers.append(HTTPHeader(name: "content-type", value: mime))
        }
        if size > streamingThreshold {
            return .file(FileSource(statusCode: response.statusCode, headers: headers, path: url.path, size: size))
        }
        guard let data = try? Data(contentsOf: url) else {
            throw Failure.missing(url.path)
        }
        return .inline(Loaded(statusCode: response.statusCode, headers: headers, body: data))
    }

    static func relativePath(requestPath: String, matcher: RuleMatcher) -> String {
        var remainder = requestPath
        if matcher.mode == .wildcard {
            let literal = String(matcher.pattern.prefix { $0 != "*" && $0 != "?" })
            let literalPath: String
            if let schemeEnd = literal.range(of: "://") {
                let afterScheme = literal[schemeEnd.upperBound...]
                literalPath = afterScheme.firstIndex(of: "/").map { String(afterScheme[$0...]) } ?? ""
            } else {
                literalPath = literal.hasPrefix("/") ? literal : ""
            }
            if !literalPath.isEmpty, remainder.lowercased().hasPrefix(literalPath.lowercased()) {
                remainder.removeFirst(literalPath.count)
            }
        }
        while remainder.hasPrefix("/") {
            remainder.removeFirst()
        }
        if remainder.isEmpty || remainder.hasSuffix("/") {
            remainder += "index.html"
        }
        return remainder
    }
}
