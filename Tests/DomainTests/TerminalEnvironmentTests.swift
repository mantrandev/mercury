import Domain
import Testing

struct TerminalEnvironmentTests {
    @Test func exportsProxyAndCertificateVariables() {
        let text = TerminalEnvironment.exports(host: "127.0.0.1", port: 9091, caPath: "/tmp/ca.pem", bundlePath: "/tmp/ca-bundle.pem")
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.contains("export HTTPS_PROXY='http://127.0.0.1:9091'"))
        #expect(lines.contains("export https_proxy='http://127.0.0.1:9091'"))
        #expect(lines.contains("export NODE_USE_ENV_PROXY='1'"))
        #expect(lines.contains("export NODE_EXTRA_CA_CERTS='/tmp/ca.pem'"))
        #expect(lines.contains("export SSL_CERT_FILE='/tmp/ca-bundle.pem'"))
        #expect(lines.contains("export REQUESTS_CA_BUNDLE='/tmp/ca-bundle.pem'"))
        #expect(lines.allSatisfy { $0.hasPrefix("export ") })
    }

    @Test func quotesPathsWithSpacesAndQuotes() {
        #expect(TerminalEnvironment.quote("/Users/a b/it's.pem") == "'/Users/a b/it'\\''s.pem'")
    }
}
