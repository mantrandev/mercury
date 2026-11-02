import Domain
import Foundation
import NIOCore
import NIOHTTP1

extension HTTPProxyHandler {
    func serveCertificatePage(_ page: CertificatePage, exchange: Exchange, context: ChannelHandlerContext) -> Bool {
        let head = exchange.request.head
        guard head.method == .GET || head.method == .HEAD else { return false }
        let location: (base: String, rest: String)
        if head.uri.hasPrefix("/") {
            let path = String(head.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            guard path == CertificatePage.pathPrefix || path.hasPrefix(CertificatePage.pathPrefix + "/") else { return false }
            location = (CertificatePage.pathPrefix, String(path.dropFirst(CertificatePage.pathPrefix.count)))
            let host = head.headers.first(name: "host") ?? "localhost"
            exchange.rawURL = "http://\(host)\(head.uri)"
            exchange.url = ProxyTarget.displayURL(for: exchange.rawURL)
        } else {
            guard let components = URLComponents(string: head.uri), components.scheme?.lowercased() == "http", let host = components.host,
                  let found = CertificatePage.split(
                      path: components.percentEncodedPath,
                      host: host,
                      port: components.port ?? 80,
                      proxyPort: context.channel.localAddress?.port
                  )
            else { return false }
            location = found
        }
        let response = page.response(for: location.rest, base: location.base)
        exchange.stages.append(PipelineStage(kind: .detectProtocol, outcome: .passed, detail: "HTTP/\(head.version.major).\(head.version.minor)"))
        exchange.stages.append(PipelineStage(kind: .interceptors, outcome: .passed, detail: CertificatePage.ruleName))
        exchange.stages.append(PipelineStage(kind: .upstream, outcome: .skipped, detail: "trang nội bộ, không gọi server"))
        exchange.appliedRules.append(AppliedRule(
            ruleID: CertificatePage.ruleID,
            ruleName: CertificatePage.ruleName,
            kind: .mapLocal,
            summary: "Trả trang tải chứng chỉ CA"
        ))
        events.yield(.started(exchange.flow(connectionID: connectionID, response: nil, reason: .plainHTTP, completed: false)))
        var headers = HTTPHeaders([
            ("content-type", response.contentType),
            ("content-length", String(response.body.count)),
            ("cache-control", "no-store"),
        ])
        if let fileName = response.fileName {
            headers.add(name: "content-disposition", value: "attachment; filename=\"\(fileName)\"")
        }
        let responseHead = NIOHTTP1.HTTPResponseHead(version: .http1_1, status: response.status, headers: headers)
        respond(with: NIOHTTPClientResponseFull(head: responseHead, body: ByteBuffer(bytes: response.body)), to: exchange, skipBreakpoint: true, context: context)
        return true
    }
}
