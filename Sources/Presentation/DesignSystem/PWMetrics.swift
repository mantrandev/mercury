import SwiftUI

enum PWSpace {
    static let half: CGFloat = 2
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s6: CGFloat = 24
}

enum PWRadius {
    static let badge: CGFloat = 4
    static let control: CGFloat = 6
    static let card: CGFloat = 10
}

enum PWFont {
    static let tableHost = Font.system(size: 12, weight: .medium)
    static let tablePath = Font.system(size: 12, design: .monospaced)
    static let tableNumber = Font.system(size: 12).monospacedDigit()
    static let badge = Font.system(size: 10, weight: .semibold, design: .monospaced)
    static let badgeLarge = Font.system(size: 11, weight: .semibold, design: .monospaced)
    static let urlBar = Font.system(size: 13, design: .monospaced)
    static let headerKey = Font.system(size: 12, design: .monospaced)
    static let headerValue = Font.system(size: 12, design: .monospaced)
    static let body = Font.system(size: 12, design: .monospaced)
    static let stepName = Font.system(size: 12, weight: .medium)
    static let stepHandler = Font.system(size: 10, design: .monospaced)
    static let stepDetail = Font.system(size: 11)
    static let stepDuration = Font.system(size: 11).monospacedDigit()
    static let summary = Font.system(size: 13)
    static let sectionHeader = Font.system(size: 11, weight: .semibold)
    static let chip = Font.system(size: 12)
    static let capsuleLabel = Font.system(size: 12, weight: .medium)
    static let capsuleAddress = Font.system(size: 11, design: .monospaced)
    static let statusBar = Font.system(size: 11).monospacedDigit()
    static let tab = Font.system(size: 12)
    static let tabTitle = Font.system(size: 12, weight: .medium)
}

public enum PWMetrics {
    public static let inspectorAutoOpenWidth: CGFloat = 1180
    public static let splitPaneMinWindowWidth: CGFloat = 960
    static let rowHeight: CGFloat = 22
    static let toolbarHeight: CGFloat = 52
    static let chipBarHeight: CGFloat = 32
    static let urlBarHeight: CGFloat = 40
    static let tabBarHeight: CGFloat = 28
    static let statusBarHeight: CGFloat = 24
}

enum NumberText {
    static func decimal(_ value: Double, digits: Int) -> String {
        String(format: "%.\(digits)f", value).replacingOccurrences(of: ".", with: ",")
    }
}

enum ByteFormat {
    static func string(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024
        if kb < 1024 { return kb < 10 ? NumberText.decimal(kb, digits: 1) + " KB" : "\(Int(kb.rounded())) KB" }
        let mb = kb / 1024
        return mb < 10 ? NumberText.decimal(mb, digits: 1) + " MB" : "\(Int(mb.rounded())) MB"
    }
}

enum DurationFormat {
    static func string(milliseconds: Int) -> String {
        if milliseconds < 1000 { return "\(milliseconds) ms" }
        return NumberText.decimal(Double(milliseconds) / 1000, digits: 1) + " s"
    }

    static func string(_ duration: Duration) -> String {
        let components = duration.components
        let ms = Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
        if ms < 1 { return NumberText.decimal(ms, digits: 2) + " ms" }
        if ms < 10 { return NumberText.decimal(ms, digits: 1) + " ms" }
        if ms < 1000 { return "\(Int(ms.rounded())) ms" }
        return NumberText.decimal(ms / 1000, digits: 2) + " s"
    }
}

enum CountFormat {
    static func string(_ value: Int) -> String {
        if value < 10_000 { return value.formatted(.number.locale(Locale(identifier: "vi_VN"))) }
        let k = Double(value) / 1000
        return k.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(k))k" : NumberText.decimal(k, digits: 1) + "k"
    }
}
