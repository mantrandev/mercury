import Domain
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Testing
@testable import Presentation

struct CodeSnippetTests {
    static func sampleFlow(port: Int = 8080, body: Data = Data(#"{"name":"Lan \"L\"","note":"a\nb $x"}"#.utf8)) -> Flow {
        Flow(
            request: HTTPRequestHead(method: "POST", url: URL(string: "http://127.0.0.1:\(port)/v1/items?q=a%20b")!, headers: [
                HTTPHeader(name: "Host", value: "127.0.0.1:\(port)"),
                HTTPHeader(name: "Content-Type", value: "application/json"),
                HTTPHeader(name: "X-Token", value: "t'1\"2"),
                HTTPHeader(name: "Accept", value: "a"),
                HTTPHeader(name: "Accept", value: "b"),
                HTTPHeader(name: "Connection", value: "keep-alive"),
                HTTPHeader(name: "Content-Length", value: String(body.count)),
            ]),
            response: nil, startedAt: Date(), duration: .zero, requestBodyBytes: body.count, responseBodyBytes: 0,
            requestBody: body, reason: .plainHTTP
        )
    }

    static let expected: [(CodeLanguage, String)] = [
        (.swift, #"""
import Foundation

var request = URLRequest(url: URL(string: "http://127.0.0.1:8080/v1/items?q=a%20b")!)
request.httpMethod = "POST"
request.addValue("application/json", forHTTPHeaderField: "Content-Type")
request.addValue("t'1\"2", forHTTPHeaderField: "X-Token")
request.addValue("a", forHTTPHeaderField: "Accept")
request.addValue("b", forHTTPHeaderField: "Accept")
request.httpBody = Data("{\"name\":\"Lan \\\"L\\\"\",\"note\":\"a\\nb $x\"}".utf8)

let (data, response) = try await URLSession.shared.data(for: request)
print((response as? HTTPURLResponse)?.statusCode ?? 0)
print(String(decoding: data, as: UTF8.self))
"""#),
        (.python, #"""
import requests

url = "http://127.0.0.1:8080/v1/items?q=a%20b"
headers = {
    "Content-Type": "application/json",
    "X-Token": "t'1\"2",
    "Accept": "a, b",
}
data = "{\"name\":\"Lan \\\"L\\\"\",\"note\":\"a\\nb $x\"}".encode("utf-8")

response = requests.request("POST", url, headers=headers, data=data)
print(response.status_code)
print(response.text)
"""#),
        (.javascript, #"""
const response = await fetch("http://127.0.0.1:8080/v1/items?q=a%20b", {
  method: "POST",
  headers: {
    "Content-Type": "application/json",
    "X-Token": "t'1\"2",
    "Accept": "a, b",
  },
  body: "{\"name\":\"Lan \\\"L\\\"\",\"note\":\"a\\nb $x\"}",
});

console.log(response.status);
console.log(await response.text());
"""#),
        (.kotlin, #"""
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.RequestBody.Companion.toRequestBody

val client = OkHttpClient()
val request = Request.Builder()
    .url("http://127.0.0.1:8080/v1/items?q=a%20b")
    .method("POST", "{\"name\":\"Lan \\\"L\\\"\",\"note\":\"a\\nb \$x\"}".toRequestBody("application/json".toMediaTypeOrNull()))
    .addHeader("Content-Type", "application/json")
    .addHeader("X-Token", "t'1\"2")
    .addHeader("Accept", "a")
    .addHeader("Accept", "b")
    .build()

client.newCall(request).execute().use { response ->
    println(response.code)
    println(response.body?.string())
}
"""#),
        (.go, #"""
package main

import (
	"fmt"
	"io"
	"net/http"
	"strings"
)

func main() {
	req, err := http.NewRequest("POST", "http://127.0.0.1:8080/v1/items?q=a%20b", strings.NewReader("{\"name\":\"Lan \\\"L\\\"\",\"note\":\"a\\nb $x\"}"))
	if err != nil {
		panic(err)
	}
	req.Header.Add("Content-Type", "application/json")
	req.Header.Add("X-Token", "t'1\"2")
	req.Header.Add("Accept", "a")
	req.Header.Add("Accept", "b")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		panic(err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	fmt.Println(resp.StatusCode)
	fmt.Println(string(body))
}
"""#),
        (.httpie, #"""
http --ignore-stdin POST 'http://127.0.0.1:8080/v1/items?q=a%20b' 'Content-Type:application/json' $'X-Token:t\'1"2' 'Accept:a' 'Accept:b' --raw $'{"name":"Lan \\"L\\"","note":"a\\nb $x"}'
"""#),
    ]

    @Test func snapshotsForEveryLanguage() {
        for (language, code) in Self.expected {
            let snippet = CodeSnippetBuilder.make(language, flow: Self.sampleFlow())
            #expect(snippet.code == code, "\(language.title)")
            #expect(snippet.warning == nil)
        }
        #expect(Set(Self.expected.map(\.0)) == Set(CodeLanguage.allCases))
    }

    @Test func binaryBodyBecomesBase64WithWarning() {
        let flow = Self.sampleFlow(body: Data([0, 1, 2, 255]))
        for language in CodeLanguage.allCases {
            let snippet = CodeSnippetBuilder.make(language, flow: flow)
            #expect(snippet.warning == CodeSnippetBuilder.binaryWarning)
            #expect(snippet.code.contains("AAEC/w=="), "\(language.title)")
        }
        #expect(CodeSnippetBuilder.make(.httpie, flow: flow).code.hasPrefix("printf %s 'AAEC/w==' | base64 --decode | http POST "))
        let get = Flow(request: HTTPRequestHead(method: "GET", url: URL(string: "https://a.dev/x")!, headers: []), response: nil, startedAt: Date(), duration: .zero, requestBodyBytes: 0, responseBodyBytes: 0, reason: .decrypted)
        #expect(CodeSnippetBuilder.make(.httpie, flow: get).code == "http --ignore-stdin GET 'https://a.dev/x'")
        #expect(!CodeSnippetBuilder.make(.go, flow: get).code.contains("strings"))
    }
}

struct CodeSnippetLiveTests {
    static func find(_ name: String) -> String? {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let nvm = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.nvm/versions/node"))?.sorted().last.map { home + "/.nvm/versions/node/" + $0 + "/bin" }
        return (paths + [nvm].compactMap { $0 }).map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let python = find("python3")
    static let node = find("node")
    static let goTool = find("go")
    static let httpie = find("http")
    static let hasRequests: Bool = {
        guard let python else { return false }
        return (try? run(python, ["-c", "import requests"]).status) == 0
    }()

    @discardableResult
    static func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["NO_PROXY"] = "*"
        env["no_proxy"] = "*"
        env.removeValue(forKey: "HTTP_PROXY")
        env.removeValue(forKey: "http_proxy")
        env.removeValue(forKey: "ALL_PROXY")
        for (key, value) in environment { env[key] = value }
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func startCapture(_ box: CaptureBox, group: EventLoopGroup) async throws -> Channel {
        try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(CaptureHandler { box.set($0) })
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
    }

    private func value(_ name: String, _ request: CapturedRequest?) -> [String] {
        request?.headers.filter { $0.0.caseInsensitiveCompare(name) == .orderedSame }.map(\.1) ?? []
    }

    private func verify(_ language: CodeLanguage, file: String, command: (String) -> (String, [String])) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let box = CaptureBox()
        let server = try await startCapture(box, group: group)
        let port = try #require(server.localAddress?.port)
        let body = Data(#"{"name":"Lan \"L\"","note":"a\nb $x","vi":"Thiết bị"}"#.utf8)
        let snippet = CodeSnippetBuilder.make(language, flow: CodeSnippetTests.sampleFlow(port: port, body: body))
        let directory = FileManager.default.temporaryDirectory.appending(path: "pw-snippet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: file).path
        try snippet.code.write(toFile: path, atomically: true, encoding: .utf8)
        let (executable, arguments) = command(path)
        let result = try await Task.detached { try Self.run(executable, arguments, environment: ["GOCACHE": directory.appending(path: "gocache").path, "GOPATH": directory.appending(path: "gopath").path, "GOFLAGS": "-modcacherw"]) }.value
        #expect(result.status == 0, "\(language.title): \(result.output)")
        let captured = box.get()
        #expect(captured?.method == "POST", "\(language.title)")
        #expect(captured?.uri == "/v1/items?q=a%20b", "\(language.title)")
        #expect(value("X-Token", captured) == ["t'1\"2"], "\(language.title)")
        #expect(value("Content-Type", captured).first?.hasPrefix("application/json") == true, "\(language.title)")
        #expect(captured?.body == body, "\(language.title)")
        try? server.close().wait()
        try? await group.shutdownGracefully()
        try? FileManager.default.removeItem(at: directory)
    }

    @Test(.enabled(if: node != nil)) func javascriptFetchRuns() async throws {
        try await verify(.javascript, file: "snippet.mjs") { (Self.node!, [$0]) }
    }

    @Test(.enabled(if: goTool != nil)) func goRuns() async throws {
        try await verify(.go, file: "main.go") { (Self.goTool!, ["run", $0]) }
    }

    @Test(.enabled(if: hasRequests)) func pythonRequestsRuns() async throws {
        try await verify(.python, file: "snippet.py") { (Self.python!, [$0]) }
    }

    @Test(.enabled(if: httpie != nil)) func httpieRuns() async throws {
        try await verify(.httpie, file: "snippet.sh") { ("/bin/bash", [$0]) }
    }

    @Test(.enabled(if: python != nil)) func pythonSnippetCompiles() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "pw-snippet-\(UUID().uuidString).py")
        for body in [Data("{}".utf8), Data([0, 1, 255])] {
            try CodeSnippetBuilder.make(.python, flow: CodeSnippetTests.sampleFlow(body: body)).code.write(to: file, atomically: true, encoding: .utf8)
            let result = try Self.run(Self.python!, ["-c", "import ast,sys; ast.parse(open(sys.argv[1]).read())", file.path])
            #expect(result.status == 0, "\(result.output)")
        }
        try? FileManager.default.removeItem(at: file)
    }

    @Test func swiftSnippetTypechecks() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "pw-swift-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "main.swift")
        for body in [Data("{\"a\":\"\\n\"}".utf8), Data([0, 1, 255])] {
            try CodeSnippetBuilder.make(.swift, flow: CodeSnippetTests.sampleFlow(body: body)).code.write(to: file, atomically: true, encoding: .utf8)
            let result = try Self.run("/usr/bin/xcrun", ["swiftc", "-typecheck", file.path])
            #expect(result.status == 0, "\(result.output)")
        }
        try? FileManager.default.removeItem(at: directory)
    }
}
