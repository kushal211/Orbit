import SwiftUI
import OrbitCore

/// A plain sRGB color that can be mixed. All Orbit colors start here.
public struct RGB: Hashable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(_ hex: UInt32) { r = Double(hex >> 16 & 255) / 255; g = Double(hex >> 8 & 255) / 255; b = Double(hex & 255) / 255 }
    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
    /// The same hue in shade: darker, but not gray.
    var deep: RGB { RGB(r: pow(r, 1.5) * 0.97, g: pow(g, 1.5) * 0.93, b: pow(b, 1.5) * 0.97) }
    /// `t` = 0 is self, 1 is `o`.
    public func mixed(_ o: RGB, _ t: Double) -> RGB { RGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t) }
    public var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
    public static let white = RGB(0xFFFFFF), black = RGB(0x000000)
}

public enum OrbitColor {
    public static let segments: [RGB] = [RGB(0xFFD166), RGB(0xFF7A59), RGB(0x7FD8BE), RGB(0x7CC4FF), RGB(0xC9A7FF), RGB(0xF3A6C0)]
    public static let button = RGB(0xFFD166), onButton = RGB(0x2B2100)
    public static let danger = RGB(0xFF7A59), onDanger = RGB(0x2D0D03)
    public static let good = RGB(0x7FD8BE)
    /// The segment colors as inks for light grounds: the same hue, deep enough to read as text.
    static let inks: [RGB: RGB] = Dictionary(uniqueKeysWithValues: zip(segments + [rest], [RGB(0x835500), RGB(0xB5330F), RGB(0x0F6B51), RGB(0x155F9E), RGB(0x6A45BD), RGB(0xA82F5C), RGB(0x4E5D66)]))
    /// Everything past the first segments.
    public static let rest = RGB(0x9FB0BA)
    /// Color of the nth entry of a list, matching the ring.
    public static func segment(_ i: Int) -> RGB { i < segments.count ? segments[i] : rest }
}

public extension SectionID {
    var ground: RGB {
        switch self {
        case .smartCare: RGB(0x0E3B43); case .cleanup: RGB(0x123A5C); case .protection: RGB(0x4A1F3D); case .performance: RGB(0x5A2C17)
        case .applications: RGB(0x174034); case .startup: RGB(0x453814); case .clutter: RGB(0x3A2A5E); case .spaceLens: RGB(0x14324F); case .backup: RGB(0x2A2E62); case .assistant: RGB(0x4D2437)
        }
    }
    /// The bright relative of the ground, used for light and accents.
    var glow: RGB {
        switch self {
        case .smartCare: RGB(0x2BA6AE); case .cleanup: RGB(0x3B8FDB); case .protection: RGB(0xC2549C); case .performance: RGB(0xDC7A3C)
        case .applications: RGB(0x36A87C); case .startup: RGB(0xC79A2E); case .clutter: RGB(0x8E6BE3); case .spaceLens: RGB(0x3A83CC); case .backup: RGB(0x6671E0); case .assistant: RGB(0xD25C93)
        }
    }
    var title: String {
        switch self {
        case .smartCare: "Smart Care"; case .cleanup: "Cleanup"; case .protection: "Protection"; case .performance: "Performance"
        case .applications: "Applications"; case .startup: "Startup Programs"; case .clutter: "My Clutter"; case .spaceLens: "Space Lens"; case .backup: "Backup"; case .assistant: "Assistant"
        }
    }
    var subtitle: String {
        switch self {
        case .smartCare: "One scan across cleanup, duplicates, protection, speed and app updates."
        case .cleanup: "Caches, logs, developer leftovers and AI tool files that apps can rebuild."
        case .protection: "Checks startup items, apps, downloads and browser extensions."
        case .performance: "Maintenance tasks and the items that start with your Mac."
        case .applications: "Remove apps with every file that belongs to them, and see what is out of date."
        case .startup: "Programs that start when you log in or run in the background. Switch off the ones you do not need."
        case .clutter: "Duplicates, similar photos and large files you may have forgotten."
        case .spaceLens: "See what fills your disk. Open a folder to look inside."
        case .backup: "Save chosen files and folders as dated archives, and bring them back."
        case .assistant: "Ask in plain words. It can look and explain, but never removes anything."
        }
    }
    var symbol: String {
        switch self {
        case .smartCare: "sun.max"; case .cleanup: "bubbles.and.sparkles"; case .protection: "shield"; case .performance: "gauge.with.dots.needle.67percent"
        case .applications: "square.grid.2x2"; case .startup: "power.circle"; case .clutter: "square.on.square"; case .spaceLens: "circle.circle"; case .backup: "externaldrive"; case .assistant: "bubble.left"
        }
    }
    /// What a scan looks at, shown before the first one.
    internal var covers: [(symbol: String, text: String)] {
        switch self {
        case .smartCare: [("bubbles.and.sparkles", "Junk files"), ("square.on.square", "Duplicates"), ("shield", "Threats"), ("gauge.with.dots.needle.67percent", "Speed"), ("arrow.down.app", "Updates")]
        case .cleanup: [("shippingbox", "Caches"), ("doc.text", "Logs"), ("hammer", "Developer data"), ("cpu", "AI tools"), ("trash", "Trash")]
        case .protection: [("power", "Startup items"), ("puzzlepiece.extension", "Extensions"), ("arrow.down.circle", "Downloads"), ("eye", "Privacy traces")]
        case .performance: [("wrench.and.screwdriver", "Maintenance"), ("person.crop.circle", "Login items"), ("moon", "Background items")]
        case .clutter: [("square.on.square", "Duplicates"), ("photo.on.rectangle", "Similar photos"), ("archivebox", "Large and old files")]
        default: []
        }
    }
}

/// Colors of one section in one appearance. Read it with @Environment(\.palette).
public struct OrbitPalette: Equatable, Sendable {
    public let ground: RGB, groundTop: RGB, groundBottom: RGB, sidebar: RGB, ink: RGB, dim: RGB, hubTop: RGB, hubBottom: RGB, sheet: RGB, glow: RGB, accent: RGB
    public let isDark: Bool
    private let tint: RGB

    public init(_ section: SectionID, dark: Bool) {
        let g = section.ground, l = section.glow
        glow = l; accent = dark ? OrbitColor.button : l.mixed(.black, 0.24)
        isDark = dark
        if dark {
            ground = g; groundTop = g.mixed(l, 0.22); groundBottom = g.mixed(.black, 0.3); sidebar = g.mixed(.black, 0.38)
            ink = .white; dim = RGB.white.mixed(g, 0.27); hubTop = g.mixed(l, 0.42).mixed(.white, 0.07); hubBottom = g.mixed(l, 0.06); sheet = g.mixed(.black, 0.1)
            tint = .white
        } else {
            ground = RGB.white.mixed(l, 0.14); groundTop = RGB.white.mixed(l, 0.08); groundBottom = RGB.white.mixed(l, 0.28); sidebar = RGB.white.mixed(l, 0.24)
            ink = g.mixed(.black, 0.35); dim = g.mixed(RGB(0x444455), 0.35); hubTop = .white; hubBottom = RGB.white.mixed(l, 0.09); sheet = RGB.white.mixed(l, 0.05)
            tint = g
        }
    }
    public var line: Color { tint.color.opacity(isDark ? 0.12 : 0.14) }
    public var fill: Color { tint.color.opacity(isDark ? 0.065 : 0.055) }
    public var hover: Color { tint.color.opacity(isDark ? 0.1 : 0.085) }
    public var pressed: Color { tint.color.opacity(isDark ? 0.15 : 0.13) }
    public var track: Color { isDark ? Color.black.opacity(0.24) : tint.mixed(glow, 0.55).color.opacity(0.17) }
    /// Text and symbols that carry a status color, kept readable on light grounds.
    public func status(_ c: RGB) -> Color { statusRGB(c).color }
    func statusRGB(_ c: RGB) -> RGB { isDark ? (c == OrbitColor.danger ? c.mixed(.white, 0.25) : c) : OrbitColor.inks[c] ?? c.mixed(.black, 0.52) }
}

enum OrbitSize {
    /// Largest ring, and the widest that a ring with its list may get.
    static let ring: CGFloat = 440, content: CGFloat = 1_080
}

public enum OrbitFont {
    public static let title = Font.system(size: 28, weight: .bold, design: .rounded)
    public static let headline = Font.system(size: 15, weight: .semibold)
    public static let body = Font.system(size: 14)
    public static let caption = Font.system(size: 12)
    public static func number(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font { .system(size: size, weight: weight, design: .rounded).monospacedDigit() }
}

public enum OrbitMotion {
    /// Screens and lists.
    public static let screen = Animation.spring(response: 0.46, dampingFraction: 0.88)
    /// Ring arcs.
    public static let morph = Animation.spring(response: 0.72, dampingFraction: 0.84)
    /// Hover, press and ticks.
    public static let quick = Animation.spring(response: 0.24, dampingFraction: 0.86)
}

public extension EnvironmentValues {
    @Entry var palette = OrbitPalette(.smartCare, dark: true)
    /// True while rendering still images: no endless motion, icons load at once.
    @Entry var isStill = false
}
