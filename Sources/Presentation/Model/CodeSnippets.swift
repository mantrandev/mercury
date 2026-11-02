import Domain
import Foundation

public enum CodeLanguage: String, CaseIterable, Identifiable, Sendable {
    case swift
    case python
    case javascript
    case kotlin
    case go
    case httpie

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .swift: "Swift (URLSession)"
        case .python: "Python (requests)"
        case .javascript: "JavaScript (fetch)"
        case .kotlin: "Kotlin (OkHttp)"
        case .go: "Go (net/http)"
        case .httpie: "HTTPie"
        }
    }
}

public struct CodeSnippet: Equatable, Sendable {
    public var code: String
    public var warning: String?
}

public enum CodeSnippetBuilder {
    static let binaryWarning = "Body nhị phân, đã chuyển sang base64 trong code."

    struct Request {
        var method: String
        var url: String
        var headers: [(name: String, value: String)]
        var text: String?
        var base64: String?

        var mergedHeaders: [(name: String, value: String)] {
            var order: [String] = []
            var values: [String: (name: String, values: [String])] = [:]
            for header in headers {
                let key = header.name.lowercased()
                if values[key] == nil {
                    order.append(key)
                    values[key] = (header.name, [])
                }
                values[key]?.values.append(header.value)
            }
            return order.compactMap { key in
                values[key].map { ($0.name, $0.values.joined(separator: key == "cookie" ? "; " : ", ")) }
            }
        }

        var hasBody: Bool { text != nil || base64 != nil }
    }

    static func request(_ flow: Flow) -> Request {
        let url = flow.request.rawURL.flatMap { $0.hasPrefix("http") ? $0 : nil } ?? flow.request.url.absoluteString
        let headers = flow.request.headers
            .filter { !CurlBuilder.skippedHeaders.contains($0.name.lowercased()) && $0.name.lowercased() != "host" && !$0.name.hasPrefix(":") }
            .map { ($0.name, $0.value) }
        let body = flow.requestBody
        var request = Request(method: flow.request.method.uppercased(), url: url, headers: headers)
        if !body.isEmpty {
            if !body.contains(0), let text = String(data: body, encoding: .utf8) {
                request.text = text
            } else {
                request.base64 = body.base64EncodedString()
            }
        }
        return request
    }

    public static func make(_ language: CodeLanguage, flow: Flow) -> CodeSnippet {
        let request = request(flow)
        let warning = request.base64 == nil ? nil : binaryWarning
        let code = switch language {
        case .swift: swift(request)
        case .python: python(request)
        case .javascript: javascript(request)
        case .kotlin: kotlin(request)
        case .go: go(request)
        case .httpie: httpie(request)
        }
        return CodeSnippet(code: code, warning: warning)
    }

    static func jsonString(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    static func swiftString(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\0": result += "\\0"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    result += "\\u{" + String(scalar.value, radix: 16) + "}"
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    static func kotlinString(_ text: String) -> String {
        jsonString(text).replacingOccurrences(of: "$", with: "\\$")
    }

    static func swift(_ request: Request) -> String {
        var lines = ["import Foundation", ""]
        lines.append("var request = URLRequest(url: URL(string: " + swiftString(request.url) + ")!)")
        lines.append("request.httpMethod = " + swiftString(request.method))
        for header in request.headers {
            lines.append("request.addValue(" + swiftString(header.value) + ", forHTTPHeaderField: " + swiftString(header.name) + ")")
        }
        if let text = request.text {
            lines.append("request.httpBody = Data(" + swiftString(text) + ".utf8)")
        } else if let base64 = request.base64 {
            lines.append("request.httpBody = Data(base64Encoded: " + swiftString(base64) + ")")
        }
        lines += [
            "",
            "let (data, response) = try await URLSession.shared.data(for: request)",
            "print((response as? HTTPURLResponse)?.statusCode ?? 0)",
            "print(String(decoding: data, as: UTF8.self))",
        ]
        return lines.joined(separator: "\n")
    }

    static func python(_ request: Request) -> String {
        var lines = request.base64 == nil ? ["import requests", ""] : ["import base64", "import requests", ""]
        lines.append("url = " + jsonString(request.url))
        lines.append("headers = {")
        for header in request.mergedHeaders {
            lines.append("    " + jsonString(header.name) + ": " + jsonString(header.value) + ",")
        }
        lines.append("}")
        var call = "response = requests.request(" + jsonString(request.method) + ", url, headers=headers"
        if let text = request.text {
            lines.append("data = " + jsonString(text) + ".encode(\"utf-8\")")
            call += ", data=data"
        } else if let base64 = request.base64 {
            lines.append("data = base64.b64decode(" + jsonString(base64) + ")")
            call += ", data=data"
        }
        lines += ["", call + ")", "print(response.status_code)", "print(response.text)"]
        return lines.joined(separator: "\n")
    }

    static func javascript(_ request: Request) -> String {
        var lines: [String] = []
        if let base64 = request.base64 {
            lines.append("const body = Uint8Array.from(atob(" + jsonString(base64) + "), (c) => c.charCodeAt(0));")
            lines.append("")
        }
        lines.append("const response = await fetch(" + jsonString(request.url) + ", {")
        lines.append("  method: " + jsonString(request.method) + ",")
        lines.append("  headers: {")
        for header in request.mergedHeaders {
            lines.append("    " + jsonString(header.name) + ": " + jsonString(header.value) + ",")
        }
        lines.append("  },")
        if let text = request.text {
            lines.append("  body: " + jsonString(text) + ",")
        } else if request.base64 != nil {
            lines.append("  body,")
        }
        lines += ["});", "", "console.log(response.status);", "console.log(await response.text());"]
        return lines.joined(separator: "\n")
    }

    static func kotlin(_ request: Request) -> String {
        var lines = ["import okhttp3.OkHttpClient", "import okhttp3.Request"]
        if request.text != nil { lines.append("import okhttp3.RequestBody.Companion.toRequestBody") }
        if request.base64 != nil {
            lines.append("import okhttp3.RequestBody.Companion.toRequestBody")
            lines.append("import java.util.Base64")
        }
        lines.append("")
        lines.append("val client = OkHttpClient()")
        let contentType = request.headers.first { $0.name.lowercased() == "content-type" }?.value
        let mediaType = contentType.map { kotlinString($0) + ".toMediaTypeOrNull()" } ?? "null"
        if contentType != nil, request.hasBody {
            lines.insert("import okhttp3.MediaType.Companion.toMediaTypeOrNull", at: 2)
        }
        var body = "null"
        if let text = request.text {
            body = kotlinString(text) + ".toRequestBody(" + mediaType + ")"
        } else if let base64 = request.base64 {
            body = "Base64.getDecoder().decode(" + kotlinString(base64) + ").toRequestBody(" + mediaType + ")"
        }
        lines.append("val request = Request.Builder()")
        lines.append("    .url(" + kotlinString(request.url) + ")")
        lines.append("    .method(" + kotlinString(request.method) + ", " + body + ")")
        for header in request.headers {
            lines.append("    .addHeader(" + kotlinString(header.name) + ", " + kotlinString(header.value) + ")")
        }
        lines.append("    .build()")
        lines += [
            "",
            "client.newCall(request).execute().use { response ->",
            "    println(response.code)",
            "    println(response.body?.string())",
            "}",
        ]
        return lines.joined(separator: "\n")
    }

    static func go(_ request: Request) -> String {
        var imports = ["\"fmt\"", "\"io\"", "\"net/http\""]
        if request.text != nil { imports.append("\"strings\"") }
        if request.base64 != nil { imports += ["\"bytes\"", "\"encoding/base64\""] }
        var lines = ["package main", "", "import ("]
        lines += imports.sorted().map { "\t" + $0 }
        lines += [")", "", "func main() {"]
        var bodyExpression = "nil"
        if let text = request.text {
            bodyExpression = "strings.NewReader(" + jsonString(text) + ")"
        } else if let base64 = request.base64 {
            lines.append("\tpayload, _ := base64.StdEncoding.DecodeString(" + jsonString(base64) + ")")
            bodyExpression = "bytes.NewReader(payload)"
        }
        lines.append("\treq, err := http.NewRequest(" + jsonString(request.method) + ", " + jsonString(request.url) + ", " + bodyExpression + ")")
        lines.append("\tif err != nil {")
        lines.append("\t\tpanic(err)")
        lines.append("\t}")
        for header in request.headers {
            lines.append("\treq.Header.Add(" + jsonString(header.name) + ", " + jsonString(header.value) + ")")
        }
        lines += [
            "\tresp, err := http.DefaultClient.Do(req)",
            "\tif err != nil {",
            "\t\tpanic(err)",
            "\t}",
            "\tdefer resp.Body.Close()",
            "\tbody, _ := io.ReadAll(resp.Body)",
            "\tfmt.Println(resp.StatusCode)",
            "\tfmt.Println(string(body))",
            "}",
        ]
        return lines.joined(separator: "\n")
    }

    static func httpie(_ request: Request) -> String {
        var parts = ["http"]
        if request.text != nil { parts.append("--ignore-stdin") }
        parts.append(request.method)
        parts.append(CurlBuilder.quote(request.url))
        for header in request.headers {
            parts.append(CurlBuilder.quote(header.name + ":" + header.value))
        }
        if let text = request.text {
            parts.append("--raw")
            parts.append(CurlBuilder.quote(text))
        } else if request.base64 == nil {
            parts.insert("--ignore-stdin", at: 1)
        }
        let command = parts.joined(separator: " ")
        if let base64 = request.base64 {
            return "printf %s " + CurlBuilder.quote(base64) + " | base64 --decode | " + command
        }
        return command
    }
}
