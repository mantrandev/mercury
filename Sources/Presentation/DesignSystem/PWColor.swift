import AppKit
import SwiftUI

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    static func pw(light: UInt32, dark: UInt32, contrastLight: UInt32? = nil, contrastDark: UInt32? = nil) -> NSColor {
        let lightColor = NSColor(hex: light)
        let darkColor = NSColor(hex: dark)
        let contrastLightColor = NSColor(hex: contrastLight ?? light)
        let contrastDarkColor = NSColor(hex: contrastDark ?? dark)
        return NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua: darkColor
            case .accessibilityHighContrastDarkAqua: contrastDarkColor
            case .accessibilityHighContrastAqua: contrastLightColor
            default: lightColor
            }
        }
    }
}

enum PWNSColor {
    static let bgWindow = NSColor.pw(light: 0xF5F5F7, dark: 0x17171B)
    static let bgSidebar = NSColor.pw(light: 0xECECEF, dark: 0x222227)
    static let surface = NSColor.pw(light: 0xFFFFFF, dark: 0x1D1D22)
    static let surfaceAlt = NSColor.pw(light: 0xFAFAFC, dark: 0x202025)
    static let selection = NSColor.pw(light: 0x5B3FD9, dark: 0x5B3FD9)
    static let selectionInactive = NSColor.pw(light: 0xDCDCE3, dark: 0x34343C)
    static let borderSubtle = NSColor.pw(light: 0xE4E4E9, dark: 0x2D2D34, contrastLight: 0x8E8E99, contrastDark: 0x75757F)
    static let borderStrong = NSColor.pw(light: 0xB8B8C2, dark: 0x4A4A55, contrastLight: 0x5C5C68, contrastDark: 0xA4A4B0)

    static let textPrimary = NSColor.pw(light: 0x1C1C21, dark: 0xECECF1)
    static let textSecondary = NSColor.pw(light: 0x5C5C68, dark: 0xA4A4B0, contrastLight: 0x2E2E36, contrastDark: 0xD4D4DC)
    static let textTertiary = NSColor.pw(light: 0x6B6B77, dark: 0x8A8A96, contrastLight: 0x3F3F48, contrastDark: 0xC0C0CA)

    static let accentText = NSColor.pw(light: 0x5B3FD9, dark: 0xA596FF, contrastLight: 0x3D22B5, contrastDark: 0xC4BAFF)
    static let accentFill = NSColor.pw(light: 0x5B3FD9, dark: 0x5B3FD9)
    static let accentTint = NSColor.pw(light: 0xEBE8FA, dark: 0x35334A)

    static let success = NSColor.pw(light: 0x15703D, dark: 0x45C982, contrastLight: 0x0B5229, contrastDark: 0x7BE0A8)
    static let successTint = NSColor.pw(light: 0xE3EEE8, dark: 0x243C33)
    static let warning = NSColor.pw(light: 0x9A5B00, dark: 0xF0A83E, contrastLight: 0x6E4100, contrastDark: 0xFFC46E)
    static let warningTint = NSColor.pw(light: 0xF3EBE0, dark: 0x433627)
    static let error = NSColor.pw(light: 0xC8243A, dark: 0xFF6B78, contrastLight: 0x9A1528, contrastDark: 0xFF9AA3)
    static let errorTint = NSColor.pw(light: 0xF8E5E7, dark: 0x462B31)
    static let info = NSColor.pw(light: 0x1F64C2, dark: 0x5EA8FF, contrastLight: 0x124A96, contrastDark: 0x8EC2FF)
    static let infoTint = NSColor.pw(light: 0xE4ECF8, dark: 0x29364A)

    static let slate = NSColor.pw(light: 0x5C5C68, dark: 0xA4A4B0)
    static let slateTint = NSColor.pw(light: 0xEBEBED, dark: 0x35353C)
    static let redirect = NSColor.pw(light: 0x0B6F8C, dark: 0x4DC4E8)
    static let redirectTint = NSColor.pw(light: 0xE2EEF1, dark: 0x263B46)
}

public enum PWColor {
    public static let iris = Color(nsColor: PWNSColor.selection)

    static let bgWindow = Color(nsColor: PWNSColor.bgWindow)
    static let bgSidebar = Color(nsColor: PWNSColor.bgSidebar)
    static let bgSurface = Color(nsColor: PWNSColor.surface)
    static let bgSurfaceAlt = Color(nsColor: PWNSColor.surfaceAlt)
    static let bgSelection = Color(nsColor: PWNSColor.selection)
    static let bgSelectionInactive = Color(nsColor: PWNSColor.selectionInactive)
    static let borderSubtle = Color(nsColor: PWNSColor.borderSubtle)
    static let borderStrong = Color(nsColor: PWNSColor.borderStrong)

    static let textPrimary = Color(nsColor: PWNSColor.textPrimary)
    static let textSecondary = Color(nsColor: PWNSColor.textSecondary)
    static let textTertiary = Color(nsColor: PWNSColor.textTertiary)
    static let textOnAccent = Color.white

    static let accentText = Color(nsColor: PWNSColor.accentText)
    static let accentFill = Color(nsColor: PWNSColor.accentFill)
    static let accentTint = Color(nsColor: PWNSColor.accentTint)

    static let success = Color(nsColor: PWNSColor.success)
    static let successTint = Color(nsColor: PWNSColor.successTint)
    static let warning = Color(nsColor: PWNSColor.warning)
    static let warningTint = Color(nsColor: PWNSColor.warningTint)
    static let error = Color(nsColor: PWNSColor.error)
    static let errorTint = Color(nsColor: PWNSColor.errorTint)
    static let info = Color(nsColor: PWNSColor.info)
    static let infoTint = Color(nsColor: PWNSColor.infoTint)

    static let slate = Color(nsColor: PWNSColor.slate)
    static let slateTint = Color(nsColor: PWNSColor.slateTint)
    static let redirect = Color(nsColor: PWNSColor.redirect)
    static let redirectTint = Color(nsColor: PWNSColor.redirectTint)
}

struct BadgeStyle {
    var foreground: NSColor
    var background: NSColor?
    var outlined: Bool = false
}
