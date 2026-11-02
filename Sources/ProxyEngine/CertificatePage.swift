import Domain
import Foundation
import NIOCore
import NIOHTTP1

struct CertificatePage: Sendable {
    static let ruleID = UUID(uuidString: "5C3B7E2A-0C1D-4F57-9A51-70C3E2D1A001")!
    static let ruleName = "Trang cert nội bộ"
    static let host = "pw.cert"
    static let pathPrefix = "/pw-cert"

    let der: Data?
    let pem: String?
    let mobileConfig: Data?

    init(provider: (any LeafCertificateProvider)?) {
        let der = provider.flatMap { try? $0.leafCertificate(for: Self.host).certificateChainDER.last }
        self.der = der
        pem = der.map(Self.pem(from:))
        mobileConfig = der.flatMap(Self.mobileConfig(for:))
    }

    struct Response {
        let status: HTTPResponseStatus
        let contentType: String
        let fileName: String?
        let body: Data
    }

    func response(for rest: String, base: String) -> Response {
        switch rest {
        case "", "/", "/index.html":
            return Response(status: .ok, contentType: "text/html; charset=utf-8", fileName: nil, body: Data(html(base: base).utf8))
        case "/ca.pem":
            guard let pem else { return missing }
            return Response(status: .ok, contentType: "application/x-pem-file", fileName: "proxy_woman-ca.pem", body: Data(pem.utf8))
        case "/ca.crt":
            guard let der else { return missing }
            return Response(status: .ok, contentType: "application/x-x509-ca-cert", fileName: "proxy_woman-ca.crt", body: der)
        case "/ca.mobileconfig":
            guard let mobileConfig else { return missing }
            return Response(status: .ok, contentType: "application/x-apple-aspen-config", fileName: "proxy_woman-ca.mobileconfig", body: mobileConfig)
        default:
            return Response(status: .notFound, contentType: "text/plain; charset=utf-8", fileName: nil, body: Data("Không có trang này. Mở \(base.isEmpty ? "/" : base) để tải chứng chỉ.\n".utf8))
        }
    }

    private var missing: Response {
        Response(status: .notFound, contentType: "text/plain; charset=utf-8", fileName: nil, body: Data("Proxy chưa có CA: bật SSL Proxying rồi thử lại.\n".utf8))
    }

    static func split(path: String, host: String, port: Int?, proxyPort: Int?) -> (base: String, rest: String)? {
        if host.lowercased() == Self.host {
            return ("", path)
        }
        guard path == pathPrefix || path.hasPrefix(pathPrefix + "/"), let port, port == proxyPort else { return nil }
        return (pathPrefix, String(path.dropFirst(pathPrefix.count)))
    }

    private func html(base: String) -> String {
        let downloads = der == nil
            ? "<p class=\"warn\">Proxy chưa có CA. Bật SSL Proxying trong proxy_woman rồi tải lại trang này.</p>"
            : """
            <ul class="links">
              <li><a href="\(base)/ca.crt">ca.crt</a> (DER, dùng cho iOS và Android)</li>
              <li><a href="\(base)/ca.pem">ca.pem</a> (PEM, dùng cho máy tính và công cụ dòng lệnh)</li>
              \(mobileConfig == nil ? "" : "<li><a href=\"\(base)/ca.mobileconfig\">ca.mobileconfig</a> (hồ sơ cấu hình iOS)</li>")
            </ul>
            """
        return """
        <!doctype html>
        <html lang="vi">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>proxy_woman: tải chứng chỉ CA</title>
        <style>
        body { font-family: -apple-system, system-ui, sans-serif; max-width: 640px; margin: 24px auto; padding: 0 16px; line-height: 1.5; color: #1d1d1f; }
        h1 { font-size: 22px; }
        h2 { font-size: 17px; margin-top: 24px; }
        .links a { font-weight: 600; }
        .warn { color: #b3261e; }
        code { background: #f2f2f2; padding: 1px 4px; border-radius: 4px; }
        </style>
        </head>
        <body>
        <h1>Tải chứng chỉ CA của proxy_woman</h1>
        <p>Cài chứng chỉ này để proxy_woman giải mã được HTTPS của thiết bị. Chỉ cài trên thiết bị bạn dùng để debug.</p>
        \(downloads)
        <h2>iOS / iPadOS</h2>
        <ol>
          <li>Mở trang này bằng Safari, chạm <b>ca.mobileconfig</b> hoặc <b>ca.crt</b>, chọn Cho phép.</li>
          <li>Vào Settings &gt; General &gt; VPN &amp; Device Management, chọn hồ sơ proxy_woman và chạm Install.</li>
          <li>Vào Settings &gt; General &gt; About &gt; Certificate Trust Settings, bật tin cậy hoàn toàn cho proxy_woman CA.</li>
        </ol>
        <h2>Android</h2>
        <ol>
          <li>Tải <b>ca.crt</b>.</li>
          <li>Vào Settings &gt; Security &gt; Encryption &amp; credentials &gt; Install a certificate &gt; CA certificate, chọn file vừa tải.</li>
          <li>Từ Android 7, app chỉ tin CA người dùng khi app khai báo trong <code>network_security_config</code>.</li>
        </ol>
        <h2>Gỡ chứng chỉ</h2>
        <p>Xoá hồ sơ hoặc chứng chỉ proxy_woman trong Settings khi không debug nữa.</p>
        </body>
        </html>
        """
    }

    static func pem(from der: Data) -> String {
        let encoded = der.base64EncodedString()
        var lines: [Substring] = []
        var index = encoded.startIndex
        while index < encoded.endIndex {
            let end = encoded.index(index, offsetBy: 64, limitedBy: encoded.endIndex) ?? encoded.endIndex
            lines.append(encoded[index..<end])
            index = end
        }
        return "-----BEGIN CERTIFICATE-----\n" + lines.joined(separator: "\n") + "\n-----END CERTIFICATE-----\n"
    }

    static func mobileConfig(for der: Data) -> Data? {
        let certificatePayload: [String: Any] = [
            "PayloadCertificateFileName": "proxy_woman-ca.cer",
            "PayloadContent": der,
            "PayloadDescription": "Chứng chỉ gốc để proxy_woman giải mã HTTPS",
            "PayloadDisplayName": "proxy_woman CA",
            "PayloadIdentifier": "app.proxywoman.ca.certificate",
            "PayloadType": "com.apple.security.root",
            "PayloadUUID": UUID().uuidString,
            "PayloadVersion": 1,
        ]
        let profile: [String: Any] = [
            "PayloadContent": [certificatePayload],
            "PayloadDescription": "Cài CA của proxy_woman để debug HTTPS",
            "PayloadDisplayName": "proxy_woman CA",
            "PayloadIdentifier": "app.proxywoman.ca",
            "PayloadRemovalDisallowed": false,
            "PayloadType": "Configuration",
            "PayloadUUID": UUID().uuidString,
            "PayloadVersion": 1,
        ]
        return try? PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }
}
