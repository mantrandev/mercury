import AppKit
import Domain

final class FlowCellView: NSTableCellView {
    private var column: FlowColumn = .number
    private var record: FlowRecord?

    override var isFlipped: Bool { true }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if oldValue != backgroundStyle { needsDisplay = true } }
    }

    func configure(column: FlowColumn, record: FlowRecord) {
        self.column = column
        self.record = record
        toolTip = FlowCellRenderer.tooltip(column, record)
        setAccessibilityLabel(FlowCellRenderer.accessibilityText(column, record))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let record else { return }
        FlowCellRenderer.draw(column, record, in: bounds, inverted: backgroundStyle == .emphasized)
    }
}

@MainActor
enum AppIconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(for client: ClientApp) -> NSImage? {
        ClientDisplay.iconPath(client).flatMap(icon(path:))
    }

    static func icon(path: String) -> NSImage? {
        if let cached = icons[path] { return cached }
        if icons.count >= 256 { icons.removeAll(keepingCapacity: true) }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 16, height: 16)
        icons[path] = icon
        return icon
    }
}

@MainActor
enum FlowCellRenderer {
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let textFont = NSFont.systemFont(ofSize: 12)
    static let monoFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let methodFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
    static let reasonFont = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 12), toHaveTrait: .italicFontMask)
    static let badgeFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
    static let emptyValue = "–"

    static func tooltip(_ column: FlowColumn, _ record: FlowRecord) -> String? {
        switch column {
        case .glyph: [PWSemantic.tlsGlyph(record)?.tooltip, PWSemantic.ruleGlyph(record)?.tooltip].compactMap { $0 }.joined(separator: "\n")
        case .status: PWSemantic.status(record).tooltip
        case .url:
            if let reason = PWSemantic.pathReason(record) { reason }
            else if record.isTunnel { record.displayURL + " · " + PWSemantic.reasonSummary(record.flow) }
            else { record.displayURL }
        case .client: record.remoteIP.map(ClientDisplay.deviceName) ?? record.flow.client.map { $0.name + " (pid " + String($0.pid) + ")" }
        case .comment: record.annotation.comment
        case .number: record.annotation.pinned ? "Đã ghim" : nil
        default: nil
        }
    }

    static func accessibilityText(_ column: FlowColumn, _ record: FlowRecord) -> String {
        switch column {
        case .number: String(record.number)
        case .glyph: PWSemantic.tlsGlyph(record)?.tooltip ?? "HTTP"
        case .method: record.flow.request.method
        case .httpProtocol: record.flow.request.httpVersion
        case .status: PWSemantic.status(record).label
        case .url: record.displayURL
        case .client: record.appName ?? "Không rõ"
        case .comment: record.annotation.comment ?? ""
        case .time: timeText(record)
        case .size: sizeText(record)
        }
    }

    static func rowAccessibilityLabel(_ record: FlowRecord) -> String {
        let presentation = PWSemantic.status(record)
        var parts = ["Flow " + String(record.number)]
        if record.annotation.pinned { parts.append("đã ghim") }
        parts.append(record.flow.request.method.uppercased())
        if record.isConnect {
            parts.append("tunnel tới " + record.host + ":" + String(record.port ?? 443))
        } else {
            parts.append(record.host)
            if !record.pathAndQuery.isEmpty && record.pathAndQuery != "/" { parts.append("đường dẫn " + record.pathAndQuery) }
        }
        var status = "trạng thái " + presentation.label
        if presentation.tooltip != presentation.label && !presentation.tooltip.isEmpty { status += ", " + presentation.tooltip }
        parts.append(status)
        if let reason = PWSemantic.pathReason(record) { parts.append("lý do: " + reason) }
        if record.isCompleted && !record.isConnect { parts.append(timeText(record)) }
        if let name = record.appName { parts.append("từ " + name) }
        if let mark = record.annotation.mark { parts.append("đánh dấu " + mark.title) }
        if let comment = record.annotation.comment { parts.append("ghi chú: " + comment) }
        return parts.joined(separator: ", ")
    }

    static func timeText(_ record: FlowRecord) -> String {
        guard record.isCompleted else { return emptyValue }
        return DurationFormat.string(milliseconds: record.flow.durationMilliseconds)
    }

    static func sizeText(_ record: FlowRecord) -> String {
        if record.isWebSocket { return String(record.flow.webSocketMessages.count) + " msg" }
        if record.isConnect || (record.flow.response == nil && record.flow.responseBodyBytes == 0) { return emptyValue }
        return ByteFormat.string(record.flow.responseBodyBytes)
    }

    static func draw(_ column: FlowColumn, _ record: FlowRecord, in bounds: NSRect, inverted: Bool) {
        func color(_ base: NSColor) -> NSColor { inverted ? .white : base }
        let dim = inverted ? NSColor.white.withAlphaComponent(0.75) : PWNSColor.textTertiary
        switch column {
        case .number:
            if record.annotation.pinned {
                drawSymbol("pin.fill", size: 9, color: inverted ? .white : PWNSColor.accentText, centeredIn: NSRect(x: bounds.minX, y: bounds.minY, width: 12, height: bounds.height))
            }
            drawText(string(String(record.number), numberFont, dim), in: bounds, alignment: .right)
        case .comment:
            drawText(string(record.annotation.comment ?? "", textFont, color(PWNSColor.textSecondary)), in: bounds, alignment: .left)
        case .glyph:
            let half = bounds.width / 2
            if let glyph = PWSemantic.tlsGlyph(record) {
                drawSymbol(glyph.symbol, size: 11, color: color(glyph.color), centeredIn: NSRect(x: bounds.minX, y: bounds.minY, width: half, height: bounds.height))
            }
            if let rule = PWSemantic.ruleGlyph(record) {
                drawSymbol(rule.symbol, size: 11, color: color(rule.color), centeredIn: NSRect(x: bounds.minX + half, y: bounds.minY, width: half, height: bounds.height))
            }
        case .method:
            drawText(string(record.flow.request.method.uppercased(), methodFont, color(PWSemantic.methodColor(record.flow.request.method))), in: bounds, alignment: .left)
        case .httpProtocol:
            let tint = record.httpProtocol == .h2 ? color(PWNSColor.textSecondary) : dim
            drawText(string(record.httpProtocol.rawValue, monoFont, tint), in: bounds, alignment: .left)
        case .status:
            let presentation = PWSemantic.status(record)
            if presentation.plainInTable {
                let label = presentation.tableLabel ?? presentation.label
                let font = presentation.tableLabel == nil ? monoFont : textFont
                drawText(string(label, font, color(PWNSColor.textSecondary)), in: bounds, alignment: .left)
            } else {
                drawBadge(text: presentation.label, symbol: presentation.symbol, style: presentation.style, in: bounds, minWidth: 44, inverted: inverted)
            }
        case .url:
            drawText(urlString(record, inverted: inverted), in: bounds, alignment: .left, truncation: record.isConnect ? .byTruncatingTail : .byTruncatingMiddle)
        case .client:
            drawClient(record, in: bounds, inverted: inverted)
        case .time:
            let slow = record.isCompleted && !record.isTunnel && !record.isWebSocket && record.flow.durationMilliseconds >= 1000
            let text = NSMutableAttributedString()
            if !record.isCompleted {
                text.append(string(emptyValue, numberFont, dim))
            } else {
                let tint = color(slow ? PWNSColor.warning : PWNSColor.textPrimary)
                if slow {
                    text.append(symbolString("tortoise.fill", size: 9, color: tint))
                    text.append(string(" ", numberFont, tint))
                }
                text.append(string(timeText(record), numberFont, tint))
            }
            drawText(text, in: bounds, alignment: .right)
        case .size:
            let value = sizeText(record)
            var rect = bounds
            rect.size.width = max(0, rect.width - 8)
            drawText(string(value, numberFont, value == emptyValue ? dim : color(PWNSColor.textPrimary)), in: rect, alignment: .right)
        }
    }

    static func urlString(_ record: FlowRecord, inverted: Bool) -> NSAttributedString {
        let primary = inverted ? NSColor.white : PWNSColor.textPrimary
        let dim = inverted ? NSColor.white.withAlphaComponent(0.75) : PWNSColor.textTertiary
        let text = NSMutableAttributedString()
        if record.isConnect {
            text.append(string(record.host, monoFont, primary))
            text.append(string(":" + String(record.port ?? 443), monoFont, dim))
            if let reason = PWSemantic.pathReason(record) {
                let tint = inverted ? NSColor.white : (record.isError ? PWNSColor.error : PWNSColor.textSecondary)
                text.append(string("  " + reason, reasonFont, tint))
            }
            return text
        }
        var rest = Substring(record.displayURL)
        if let range = rest.range(of: "://") {
            text.append(string(String(rest[..<range.upperBound]), monoFont, dim))
            rest = rest[range.upperBound...]
        }
        let queryStart = rest.firstIndex(of: "?") ?? rest.endIndex
        text.append(string(String(rest[..<queryStart]), monoFont, primary))
        text.append(string(String(rest[queryStart...]), monoFont, dim))
        return text
    }

    static func drawClient(_ record: FlowRecord, in bounds: NSRect, inverted: Bool) {
        let iconRect = NSRect(x: bounds.minX, y: bounds.midY - 8, width: 16, height: 16)
        let textRect = NSRect(x: bounds.minX + 22, y: bounds.minY, width: max(0, bounds.width - 22), height: bounds.height)
        if let ip = record.remoteIP {
            drawSymbol("iphone", size: 13, color: inverted ? .white : PWNSColor.textSecondary, centeredIn: iconRect)
            drawText(string(ClientDisplay.deviceName(ip), textFont, inverted ? .white : PWNSColor.textSecondary), in: textRect, alignment: .left)
        } else if let client = record.flow.client {
            if let icon = AppIconCache.icon(for: client) {
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                drawSymbol("app", size: 13, color: inverted ? .white : PWNSColor.textTertiary, centeredIn: iconRect)
            }
            drawText(string(ClientDisplay.name(client), textFont, inverted ? .white : PWNSColor.textSecondary), in: textRect, alignment: .left)
        } else {
            drawSymbol("questionmark.app", size: 13, color: inverted ? .white : PWNSColor.textTertiary, centeredIn: iconRect)
            drawText(string("Không rõ", textFont, inverted ? NSColor.white.withAlphaComponent(0.75) : PWNSColor.textTertiary), in: textRect, alignment: .left)
        }
    }

    static func string(_ text: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    static func symbolImage(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    static func symbolString(_ name: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        guard let image = symbolImage(name, size: size, color: color) else { return NSAttributedString() }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: -1, width: image.size.width, height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    static func drawSymbol(_ name: String, size: CGFloat, color: NSColor, centeredIn rect: NSRect) {
        guard let image = symbolImage(name, size: size, color: color) else { return }
        let origin = NSPoint(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2)
        image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    static func drawText(_ text: NSAttributedString, in rect: NSRect, alignment: NSTextAlignment, truncation: NSLineBreakMode = .byTruncatingTail) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = truncation
        let styled = NSMutableAttributedString(attributedString: text)
        styled.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: styled.length))
        let height = ceil(styled.boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: rect.height), options: [.usesLineFragmentOrigin]).height)
        let target = NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        styled.draw(with: target, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func badgeLabel(text: String, symbol: String?, color: NSColor) -> NSAttributedString {
        let label = NSMutableAttributedString()
        if let symbol {
            label.append(symbolString(symbol, size: 8, color: color))
            label.append(string(" ", badgeFont, color))
        }
        label.append(string(text, badgeFont, color))
        return label
    }

    static func badgeWidth(text: String, symbol: String?, minWidth: CGFloat) -> CGFloat {
        max(minWidth, ceil(badgeLabel(text: text, symbol: symbol, color: .black).size().width) + 10)
    }

    static func plainStatusWidth(_ presentation: StatusPresentation) -> CGFloat {
        let label = presentation.tableLabel ?? presentation.label
        return ceil(string(label, presentation.tableLabel == nil ? monoFont : textFont, .black).size().width)
    }

    static func drawBadge(text: String, symbol: String?, style: BadgeStyle, in rect: NSRect, minWidth: CGFloat, inverted: Bool) {
        let foreground = inverted ? NSColor.white : style.foreground
        let label = badgeLabel(text: text, symbol: symbol, color: foreground)
        let width = min(badgeWidth(text: text, symbol: symbol, minWidth: minWidth), rect.width)
        let badge = NSRect(x: rect.minX, y: rect.midY - 8, width: width, height: 16)
        let path = NSBezierPath(roundedRect: badge, xRadius: PWRadius.badge, yRadius: PWRadius.badge)
        if inverted {
            NSColor.white.withAlphaComponent(0.14).setFill()
            path.fill()
        } else if let background = style.background {
            background.setFill()
            path.fill()
        }
        drawText(label, in: NSRect(x: badge.minX + 4, y: badge.minY, width: badge.width - 8, height: badge.height), alignment: .center)
    }
}
