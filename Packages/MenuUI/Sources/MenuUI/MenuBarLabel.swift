import AppKit
import SwiftUI

/// Orbit's ring, drawn as a template image so macOS colors it for the menu bar.
@MainActor
enum BarIcon {
    /// `gauge` fills the ring; nil draws the plain three-part ring. `badge` adds a dot for alerts.
    static func image(gauge: Double?, badge: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY), radius = 6.4
            func arc(_ from: Double, _ to: Double, alpha: Double, cap: NSBezierPath.LineCapStyle = .round) {
                let p = NSBezierPath()
                p.appendArc(withCenter: center, radius: radius, startAngle: 90 - from * 360, endAngle: 90 - to * 360, clockwise: true)
                p.lineWidth = 2.7; p.lineCapStyle = cap
                NSColor.black.withAlphaComponent(alpha).setStroke(); p.stroke()
            }
            if let gauge {
                arc(0, 0.9999, alpha: 0.3, cap: .butt)
                if gauge > 0.005 { arc(0, min(gauge, 0.9999), alpha: 1) }
            } else {
                arc(0.05, 0.47, alpha: 1); arc(0.58, 0.70, alpha: 1); arc(0.81, 0.93, alpha: 1)
            }
            if badge {
                let dot = NSRect(x: rect.maxX - 6.5, y: rect.maxY - 6.5, width: 6, height: 6)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.4, dy: -1.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.setFill(); NSBezierPath(ovalIn: dot).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
    /// Room for the text. A percentage takes only what it needs. Network speed changes its length every
    /// few seconds, so it keeps room for its widest text and the other menu bar items stay still.
    static func textWidth(_ value: MenuBarValue, _ text: String) -> CGFloat {
        func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }
        return value == .network ? max(width("↓ 888 Mbps"), width(text)) : width(text)
    }
    /// Length of the menu bar item: icon, gap, text and side room. macOS adds its own room around this,
    /// so the total matches the system's items. The button cuts the text if the side room gets close to 0.
    static func itemLength(_ value: MenuBarValue, _ text: String) -> CGFloat { 18 + 4 + textWidth(value, text) + 5 }
}

/// The menu bar item as a SwiftUI view, for previews or a MenuBarExtra.
public struct MenuBarLabel: View {
    let model: MenuModel
    public init(model: MenuModel) { self.model = model }
    public var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: BarIcon.image(gauge: model.barGauge, badge: !model.alerts.isEmpty))
            if let text = model.barText {
                Text(text).font(Font(BarIcon.font)).frame(minWidth: BarIcon.textWidth(model.preferences.barValue, text), alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(model))
    }
    static func spoken(_ model: MenuModel) -> String {
        var parts = ["Orbit"]
        if let t = model.barText { parts.append("\(model.preferences.barValue.title) \(t.replacingOccurrences(of: "↓ ", with: ""))") }
        if !model.alerts.isEmpty { parts.append(MenuFormat.count(model.alerts.count, "alert", "alerts")) }
        return parts.joined(separator: ", ")
    }
}
