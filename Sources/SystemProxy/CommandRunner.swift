import AppKit
import Foundation

public enum SystemProxyError: Error, Equatable, Sendable {
    case cancelled
    case commandFailed(String)
    case noNetworkServices
}

public protocol CommandRunner: Sendable {
    func run(_ executable: String, _ arguments: [String]) async throws -> String
    func runWithAdministratorPrivileges(_ shellCommand: String, prompt: String) async throws
}

public struct SystemCommandRunner: CommandRunner {
    public init() {}

    public func run(_ executable: String, _ arguments: [String]) async throws -> String {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let errorData = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw SystemProxyError.commandFailed(String(decoding: errorData + data, as: UTF8.self))
            }
            return String(decoding: data, as: UTF8.self)
        }.value
    }

    public func runWithAdministratorPrivileges(_ shellCommand: String, prompt: String) async throws {
        let source = "do shell script \"" + AppleScriptQuoting.escape(shellCommand) + "\" with prompt \"" + AppleScriptQuoting.escape(prompt) + "\" with administrator privileges"
        let failure: SystemProxyError? = await MainActor.run {
            var errorInfo: NSDictionary?
            guard let script = NSAppleScript(source: source) else { return .commandFailed("không tạo được AppleScript") }
            script.executeAndReturnError(&errorInfo)
            guard let errorInfo else { return nil }
            if (errorInfo[NSAppleScript.errorNumber] as? Int) == -128 { return .cancelled }
            return .commandFailed(errorInfo[NSAppleScript.errorMessage] as? String ?? "lỗi AppleScript")
        }
        if let failure { throw failure }
    }
}

public enum AppleScriptQuoting {
    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

public enum ShellQuoting {
    public static func quote(_ argument: String) -> String {
        "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
