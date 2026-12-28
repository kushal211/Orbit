import AppKit
import SwiftUI

/// Orbit colors for the panel. Every token adapts to the deep and light looks.
enum Tone {
    static let ground = dynamic(dark: 0x0E3B43, light: 0xE8F0F1)
    static let groundTop = dynamic(dark: 0x1A535C, light: 0xF3F8F8)
    static let groundBottom = dynamic(dark: 0x0A2C33, light: 0xDAE6E8)
    static let ink = dynamic(dark: 0xFFFFFF, light: 0x0A292F)
    static let dim = dynamic(dark: 0xC0CDCF, light: 0x3B5A62)
    static let faint = dynamic(dark: 0xFFFFFF, light: 0x0E3B43, darkAlpha: 0.42, lightAlpha: 0.45)
    static let line = dynamic(dark: 0xFFFFFF, light: 0x0E3B43, darkAlpha: 0.12, lightAlpha: 0.13)
    static let track = dynamic(dark: 0xFFFFFF, light: 0x0E3B43, darkAlpha: 0.15, lightAlpha: 0.13)
    static let fill = dynamic(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.085, lightAlpha: 0.86)
    static let fillHover = dynamic(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.14, lightAlpha: 1)
    static let control = dynamic(dark: 0xFFFFFF, light: 0x0E3B43, darkAlpha: 0.12, lightAlpha: 0.075)
    static let controlHover = dynamic(dark: 0xFFFFFF, light: 0x0E3B43, darkAlpha: 0.2, lightAlpha: 0.13)
    static let edge = dynamic(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.16, lightAlpha: 1)
    static let outline = dynamic(dark: 0x000000, light: 0x0E3B43, darkAlpha: 0.45, lightAlpha: 0.16)
    static let tileShadow = dynamic(dark: 0x000000, light: 0x0E3B43, darkAlpha: 0, lightAlpha: 0.1)

    static let yellow = dynamic(dark: 0xFFD166, light: 0xC58600)
    static let coral = dynamic(dark: 0xFF7A59, light: 0xD94A25)
    static let mint = dynamic(dark: 0x7FD8BE, light: 0x168C6B)
    static let sky = dynamic(dark: 0x7CC4FF, light: 0x1B78C8)
    static let violet = dynamic(dark: 0xC9A7FF, light: 0x7A50D3)
    static let rose = dynamic(dark: 0xF3A6C0, light: 0xC0426F)

    /// Main button and alert surfaces keep the same hue in both looks.
    static let button = Color(hex: 0xFFD166)
    static let buttonInk = Color(hex: 0x2B2100)
    static let alert = Color(hex: 0xFF7A59)
    static let alertInk = Color(hex: 0x2D0D03)

    static func dynamic(dark: UInt32, light: UInt32, darkAlpha: Double = 1, lightAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: Double = 1) {
        self.init(srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
    }
}
extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}
extension Font {
    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { .system(size: size, weight: weight, design: .rounded) }
}

enum Metrics {
    static let width: CGFloat = 368
    static let padding: CGFloat = 12
    static let corner: CGFloat = 28
    static let tileCorner: CGFloat = 17
    static let tileHeight: CGFloat = 96
    static let gap: CGFloat = 8
}

enum Motion {
    static func morph(_ reduce: Bool) -> Animation { reduce ? .easeOut(duration: 0.15) : .spring(response: 0.4, dampingFraction: 0.86) }
    static func value(_ reduce: Bool) -> Animation? { reduce ? nil : .spring(response: 0.5, dampingFraction: 0.95) }
}
