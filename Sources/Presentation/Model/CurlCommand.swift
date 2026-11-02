import Domain
import Foundation

public struct CurlCommand: Equatable, Sendable {
    public var command: String
    public var bodyFile: URL?
    public var warning: String?
}

public enum CurlBuilder {
    static let skippedHeaders: Set<String> = [
        "connection", "keep-alive", "proxy-connection", "proxy-authenticate", "proxy-authorization",
        "te", "trailer", "transfer-encoding", "upgrade", "content-length",
    ]

    public static func make(_ flow: Flow, bodyDirectory: URL? = FileManager.default.temporaryDirectory) -> CurlCommand {
        let method = flow.request.method.uppercased()
        var parts = ["curl"]
        var warning: String?
        var bodyFile: URL?
        if method == "HEAD" {
            parts.append("--head")
        } else if method != "GET" || !flow.requestBody.isEmpty {
            parts.append("-X " + quote(method))
        }
        for header in flow.request.headers where !skippedHeaders.contains(header.name.lowercased()) {
            parts.append("-H " + quote(header.name + ": " + header.value))
        }
        let body = flow.requestBody
        if !body.isEmpty {
            if let text = String(data: body, encoding: .utf8), !body.contains(0) {
                parts.append("--data-binary " + quote(text))
            } else if let bodyDirectory {
                let file = bodyDirectory.appending(path: "proxy_woman-body-" + flow.id.uuidString.prefix(8).lowercased() + ".bin")
                do {
                    try FileManager.default.createDirectory(at: bodyDirectory, withIntermediateDirectories: true)
                    try body.write(to: file, options: .atomic)
                    parts.append("--data-binary " + quote("@" + file.path))
                    bodyFile = file
                } catch {
                    warning = "Không ghi được body nhị phân ra file tạm. Lệnh không có body."
                }
            } else {
                warning = "Body nhị phân không đưa vào lệnh."
            }
        }
        if flow.bodyTruncated {
            warning = (warning.map { $0 + " " } ?? "") + "Body đã bị cắt khi ghi, lệnh có thể không giống request gốc."
        }
        parts.append(quote(flow.request.url.absoluteString))
        return CurlCommand(command: parts.joined(separator: " \\\n  "), bodyFile: bodyFile, warning: warning)
    }

    public static func quote(_ text: String) -> String {
        let needsANSI = text.unicodeScalars.contains { $0 == "'" || $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }
        guard needsANSI else { return "'" + text + "'" }
        var result = "$'"
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "'": result += "\\'"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    result += String(format: "\\x%02x", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "'"
    }

    public static func requestHeadersText(_ flow: Flow) -> String {
        flow.request.headers.map { $0.name + ": " + $0.value }.joined(separator: "\n")
    }
}
