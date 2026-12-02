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

    static func followingSystemAccent(brand: UInt32, system: NSColor) -> NSColor {
        let brandColor = NSColor(hex: brand)
        return NSColor(name: nil) { _ in
            UserDefaults.standard.object(forKey: "AppleAccentColor") == nil ? brandColor : system
        }
    }
}

enum PWNSColor {
    static let bgWindow = NSColor.pw(light: 0xF4F6F8, dark: 0x14181D)
    static let bgSidebar = NSColor.pw(light: 0xE9EDF1, dark: 0x1C232D)
    static let surface = NSColor.pw(light: 0xFFFFFF, dark: 0x191E25)
    static let surfaceAlt = NSColor.pw(light: 0xF8FAFB, dark: 0x1D232B)
    static let selection = NSColor.followingSystemAccent(brand: 0x0E6B47, system: .selectedContentBackgroundColor)
    static let selectionInactive = NSColor.pw(light: 0xD9DFE6, dark: 0x2F3843)
    static let borderSubtle = NSColor.pw(light: 0xE1E6EB, dark: 0x28313D, contrastLight: 0x87919D, contrastDark: 0x6F7A87)
    static let borderStrong = NSColor.pw(light: 0xB4BDC8, dark: 0x445060, contrastLight: 0x55606D, contrastDark: 0x9DA8B5)

    static let textPrimary = NSColor.pw(light: 0x171C22, dark: 0xE9EDF2)
    static let textSecondary = NSColor.pw(light: 0x55606D, dark: 0x9DA8B5, contrastLight: 0x2A323B, contrastDark: 0xD0D7DF)
    static let textTertiary = NSColor.pw(light: 0x626D7A, dark: 0x8792A0, contrastLight: 0x3A434D, contrastDark: 0xBCC5CF)

    static let accentText = NSColor.pw(light: 0x0E6B47, dark: 0x6EE0A8, contrastLight: 0x084D32, contrastDark: 0x9BEFC5)
    static let accentFill = NSColor.followingSystemAccent(brand: 0x0E6B47, system: .controlAccentColor)
    static let accentTint = NSColor.pw(light: 0xE2EDE9, dark: 0x28413D)

    static let success = NSColor.pw(light: 0x15703D, dark: 0x45C982, contrastLight: 0x0B5229, contrastDark: 0x7BE0A8)
    static let successTint = NSColor.pw(light: 0xE3EEE8, dark: 0x213D36)
    static let warning = NSColor.pw(light: 0x9A5B00, dark: 0xF0A83E, contrastLight: 0x6E4100, contrastDark: 0xFFC46E)
    static let warningTint = NSColor.pw(light: 0xF3EBE0, dark: 0x40372A)
    static let error = NSColor.pw(light: 0xC8243A, dark: 0xFF6B78, contrastLight: 0x9A1528, contrastDark: 0xFF9AA3)
    static let errorTint = NSColor.pw(light: 0xF8E5E7, dark: 0x422C34)
    static let info = NSColor.pw(light: 0x1F64C2, dark: 0x5EA8FF, contrastLight: 0x124A96, contrastDark: 0x8EC2FF)
    static let infoTint = NSColor.pw(light: 0xE4ECF8, dark: 0x25374C)

    static let slate = NSColor.pw(light: 0x55606D, dark: 0x9DA8B5)
    static let slateTint = NSColor.pw(light: 0xEBECED, dark: 0x31373F)
    static let redirect = NSColor.pw(light: 0x0B6F8C, dark: 0x4DC4E8)
    static let redirectTint = NSColor.pw(light: 0xE2EEF1, dark: 0x223C48)
}

public enum PWColor {
    public static let accent = Color(nsColor: PWNSColor.accentFill)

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
