import Foundation

public enum TerminalEnvironment {
    public static func exports(host: String, port: Int, caPath: String, bundlePath: String) -> String {
        let proxy = "http://" + host + ":" + String(port)
        let lines: [(String, String)] = [
            ("HTTP_PROXY", proxy),
            ("HTTPS_PROXY", proxy),
            ("ALL_PROXY", proxy),
            ("http_proxy", proxy),
            ("https_proxy", proxy),
            ("all_proxy", proxy),
            ("NODE_USE_ENV_PROXY", "1"),
            ("NODE_EXTRA_CA_CERTS", caPath),
            ("SSL_CERT_FILE", bundlePath),
            ("REQUESTS_CA_BUNDLE", bundlePath),
            ("CURL_CA_BUNDLE", bundlePath),
        ]
        return lines.map { "export " + $0.0 + "=" + quote($0.1) }.joined(separator: "\n")
    }

    public static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
