import AppKit
import Domain
import Foundation

@MainActor
public enum FlowClipboard {
    static func put(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public static func curlText(_ records: [FlowRecord]) -> (text: String, warning: String?) {
        let commands = records.filter { !$0.isConnect }.map { CurlBuilder.make($0.flow) }
        let warning = commands.compactMap(\.warning).first ?? (records.contains { $0.isConnect } ? "Bỏ qua dòng CONNECT vì không có request HTTP để chạy lại." : nil)
        return (commands.map(\.command).joined(separator: "\n\n"), warning)
    }

    public static func responseBodyText(_ record: FlowRecord) -> (text: String, warning: String?) {
        let flow = record.flow
        let headers = flow.response?.headers ?? []
        let data = (try? BodyDecoder.decode(flow.responseBody, headers: headers)) ?? flow.responseBody
        if data.isEmpty { return ("", "Response không có body.") }
        if !data.contains(0), let text = String(data: data, encoding: .utf8) { return (text, nil) }
        return (data.base64EncodedString(), "Body nhị phân nên đã copy dạng base64.")
    }

    public static func copy(_ kind: CopyKind, records: [FlowRecord], model: WorkspaceModel) {
        guard !records.isEmpty else { return }
        switch kind {
        case .curl:
            let result = curlText(records)
            if !result.text.isEmpty { put(result.text) }
            model.flash(result.warning ?? "Đã copy cURL.")
        case .url:
            put(records.map(\.displayURL).joined(separator: "\n"))
        case .requestHeaders:
            put(records.map { CurlBuilder.requestHeadersText($0.flow) }.joined(separator: "\n\n"))
        case .responseBody:
            let result = responseBodyText(records[0])
            put(result.text)
            if let warning = result.warning { model.flash(warning) }
        case .code(let language):
            let snippets = records.filter { !$0.isConnect }.map { CodeSnippetBuilder.make(language, flow: $0.flow) }
            guard !snippets.isEmpty else {
                model.flash("Dòng CONNECT không có request HTTP để chuyển thành code.")
                return
            }
            put(snippets.map(\.code).joined(separator: "\n\n"))
            model.flash(snippets.compactMap(\.warning).first ?? "Đã copy dạng " + language.title + ".")
        }
    }
}

public enum CopyKind: Sendable, Equatable {
    case curl, url, requestHeaders, responseBody
    case code(CodeLanguage)
}
