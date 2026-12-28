import AppKit
import OrbitCore
import Charts
import SwiftUI

// MARK: Surfaces

struct PanelBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.panelIsOpaque) private var opaque
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous) }

    var body: some View {
        ZStack {
            if !reduceTransparency && !opaque { BehindWindowBlur(radius: Metrics.corner) }
            shape.fill(LinearGradient(colors: [Tone.groundTop, Tone.ground, Tone.groundBottom], startPoint: .top, endPoint: .bottom))
                .opacity(reduceTransparency || opaque ? 1 : 0.86)
            shape.fill(RadialGradient(colors: [.white.opacity(0.1), .clear], center: UnitPoint(x: 0.72, y: -0.1), startRadius: 0, endRadius: 300))
        }
        .overlay { shape.strokeBorder(LinearGradient(colors: [Tone.edge, Tone.edge.opacity(0.35)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
        .overlay { shape.inset(by: -0.5).stroke(Tone.outline, lineWidth: 0.5) }
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    let radius: CGFloat
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover; v.blendingMode = .behindWindow; v.state = .active
        // SwiftUI clipping does not reach a behind-window blur, so it needs its own mask.
        let size = NSSize(width: radius * 2 + 1, height: radius * 2 + 1)
        let mask = NSImage(size: size, flipped: false) { NSBezierPath(roundedRect: $0, xRadius: radius, yRadius: radius).fill(); return true }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        v.maskImage = mask
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

extension EnvironmentValues {
    /// Draws a solid ground for screenshots, where there is no desktop behind the window.
    @Entry public var panelIsOpaque = false
}

struct Surface: View {
    var hovering = false
    var corner = Metrics.tileCorner
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        shape.fill(hovering ? Tone.fillHover : Tone.fill)
            .overlay { shape.strokeBorder(LinearGradient(colors: [Tone.edge, Tone.edge.opacity(0.2)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75) }
            .shadow(color: Tone.tileShadow, radius: 3, y: 1)
    }
}

/// A block inside a detail view.
struct Card<Content: View>: View {
    var title: String?
    var trailing: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tone.dim)
                    Spacer(minLength: 8)
                    if let trailing { Text(trailing).font(.system(size: 12)).monospacedDigit().foregroundStyle(Tone.dim) }
                }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Surface())
    }
}

// MARK: Buttons

struct PillStyle: ButtonStyle {
    enum Kind { case primary, quiet, onAlert }
    var kind: Kind = .quiet
    var fills = false
    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, kind: kind, fills: fills) }

    private struct Pill: View {
        let configuration: Configuration
        let kind: Kind, fills: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(kind == .primary ? Tone.buttonInk : kind == .onAlert ? Tone.alertInk : Tone.ink)
                .padding(.horizontal, 13)
                .frame(maxWidth: fills ? .infinity : nil, minHeight: fills ? 34 : 30)
                .background { background }
                .overlay { if focused { Capsule().inset(by: -2).stroke(Tone.sky, lineWidth: 2) } }
                .opacity(enabled ? configuration.isPressed ? 0.75 : 1 : 0.45)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
        @ViewBuilder private var background: some View {
            switch kind {
            case .primary:
                Capsule().fill(LinearGradient(colors: [Color(hex: 0xFFDE8A), Color(hex: 0xFFC94A)], startPoint: .top, endPoint: .bottom))
                    .overlay { Capsule().inset(by: 0.5).stroke(LinearGradient(colors: [.white.opacity(0.7), .white.opacity(0)], startPoint: .top, endPoint: .center), lineWidth: 0.75) }
                    .overlay { Capsule().fill(.white.opacity(hovering && enabled ? 0.2 : 0)) }
            case .quiet: Capsule().fill(hovering && enabled ? Tone.controlHover : Tone.control)
            case .onAlert: Capsule().fill(.black.opacity(hovering && enabled ? 0.22 : 0.13))
            }
        }
    }
}

/// Round icon button.
struct IconStyle: ButtonStyle {
    var size: CGFloat = 30
    var showsGround = true
    func makeBody(configuration: Configuration) -> some View { Icon(configuration: configuration, size: size, showsGround: showsGround) }
    private struct Icon: View {
        let configuration: Configuration
        let size: CGFloat, showsGround: Bool
        @State private var hovering = false
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: size * 0.43, weight: .semibold))
                .foregroundStyle(hovering || showsGround ? Tone.ink : Tone.faint)
                .frame(width: size, height: size)
                .background(Circle().fill(hovering ? Tone.controlHover : showsGround ? Tone.control : .clear))
                .overlay { if focused { Circle().inset(by: -2).stroke(Tone.sky, lineWidth: 2) } }
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

// MARK: Data marks

struct Ring<Center: View>: View {
    let value: Double, color: Color
    var lineWidth: CGFloat = 5
    @ViewBuilder var center: Center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Circle().stroke(Tone.track, lineWidth: lineWidth)
            Circle().trim(from: 0, to: min(max(value, 0.001), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
        }
        .padding(lineWidth / 2)
        .animation(Motion.value(reduceMotion), value: value)
        .accessibilityHidden(true)
    }
}
extension Ring where Center == EmptyView {
    init(value: Double, color: Color, lineWidth: CGFloat = 5) { self.init(value: value, color: color, lineWidth: lineWidth) { EmptyView() } }
}

struct Bar: View {
    let value: Double, color: Color
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            Capsule().fill(Tone.track)
                .overlay(alignment: .leading) { Capsule().fill(color).frame(width: max(height, g.size.width * min(max(value, 0), 1))) }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Small filled line for a tile. Time runs left to right over the last five minutes.
struct Sparkline: View {
    let samples: [HistorySample], value: KeyPath<HistorySample, Double>, ceiling: Double, color: Color
    var body: some View {
        Canvas { context, size in
            guard let end = samples.last?.date, samples.count > 1 else { return }
            let points = samples.map { s in
                CGPoint(x: size.width * (1 - end.timeIntervalSince(s.date) / 150),
                        y: size.height - 6 - (size.height - 8) * min(max(s[keyPath: value] / max(ceiling, 1), 0), 1))
            }
            let line = Self.smooth(points)
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: points[0].x, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.5), color.opacity(0.08)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
    static func smooth(_ p: [CGPoint]) -> Path {
        var path = Path()
        guard let first = p.first else { return path }
        path.move(to: first)
        for (a, b) in zip(p, p.dropFirst()) {
            let mid = (a.x + b.x) / 2
            path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
        }
        return path
    }
}

struct Series: Identifiable {
    var id: String { name }
    let name: String, color: Color, value: KeyPath<HistorySample, Double>
}

/// Five-minute chart with a value readout under the pointer.
struct HistoryChart: View {
    let samples: [HistorySample], series: [Series]
    /// Nil fits the data.
    var ceiling: Double?
    let format: (Double) -> String
    @State private var hoverDate: Date?

    private var top: Double {
        if let ceiling { return ceiling }
        let peak = samples.flatMap { s in series.map { s[keyPath: $0.value] } }.max() ?? 0
        return Self.niceCeiling(peak)
    }
    /// Rounds bytes per second up so the axis reads 1, 2, 4, 6, 8 or 10 times a power of ten in bits.
    static func niceCeiling(_ bytes: Double) -> Double {
        let bits = max(bytes * 8 * 1.1, 1_000_000), p = pow(10, floor(log10(bits)))
        return ([1, 2, 4, 6, 8, 10].map { $0 * p }.first { $0 >= bits } ?? bits) / 8
    }
    private var hovered: HistorySample? {
        guard let hoverDate else { return nil }
        return samples.min { abs($0.date.timeIntervalSince(hoverDate)) < abs($1.date.timeIntervalSince(hoverDate)) }
    }

    var body: some View {
        let end = samples.last?.date ?? Date(), top = top
        VStack(alignment: .leading, spacing: 7) {
            if series.count > 1 || hovered != nil { legend }
            Chart {
                ForEach(series) { line in
                    ForEach(samples) { s in
                        AreaMark(x: .value("Time", s.date), y: .value(line.name, s[keyPath: line.value]), series: .value("Series", line.name), stacking: .unstacked)
                            .foregroundStyle(LinearGradient(colors: [line.color.opacity(series.count > 1 ? 0.2 : 0.36), line.color.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Time", s.date), y: .value(line.name, s[keyPath: line.value]), series: .value("Series", line.name))
                            .foregroundStyle(line.color)
                            .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    }
                    .interpolationMethod(.monotone)
                }
                if let h = hovered {
                    RuleMark(x: .value("Time", h.date)).foregroundStyle(Tone.faint).lineStyle(StrokeStyle(lineWidth: 1))
                    ForEach(series) { line in
                        PointMark(x: .value("Time", h.date), y: .value(line.name, h[keyPath: line.value])).foregroundStyle(line.color).symbolSize(42)
                    }
                }
            }
            .chartXScale(domain: end.addingTimeInterval(-History.window)...end)
            .chartYScale(domain: 0...top)
            .chartXAxis {
                AxisMarks(values: [-300.0, -180, -60].map { end.addingTimeInterval($0) }) { value in
                    AxisValueLabel(anchor: .topLeading) {
                        if let d = value.as(Date.self) {
                            Text("\(Int((end.timeIntervalSince(d) / 60).rounded())) min ago").font(.system(size: 10)).foregroundStyle(Tone.dim)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, top / 2, top]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75)).foregroundStyle(Tone.line)
                    AxisValueLabel {
                        if let v = value.as(Double.self), v > 0 { Text(format(v)).font(.system(size: 10)).monospacedDigit().foregroundStyle(Tone.dim) }
                    }
                }
            }
            .chartLegend(.hidden)
            .chartPlotStyle { $0.clipped() }
            .chartOverlay { proxy in
                GeometryReader { g in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                        if case .active(let p) = phase, let frame = proxy.plotFrame { hoverDate = proxy.value(atX: p.x - g[frame].minX) } else { hoverDate = nil }
                    }
                }
            }
            .frame(height: 104).padding(.top, 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last five minutes")
        .accessibilityValue(series.map { line in "\(line.name) now \(format(samples.last?[keyPath: line.value] ?? 0)), highest \(format(samples.map { $0[keyPath: line.value] }.max() ?? 0))" }.joined(separator: ". "))
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(series) { line in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1.5).fill(line.color).frame(width: 10, height: 3)
                    Text(line.name).foregroundStyle(Tone.dim)
                    if let s = hovered ?? samples.last { Text(format(s[keyPath: line.value])).fontWeight(.semibold).monospacedDigit().foregroundStyle(Tone.ink) }
                }
            }
            Spacer(minLength: 0)
            if let h = hovered { Text(h.date, format: .dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(Tone.dim) }
        }
        .font(.system(size: 11)).lineLimit(1)
    }
}

// MARK: Icons

@MainActor
enum AppIcons {
    private static let cache = NSCache<NSString, NSImage>()
    static func image(_ path: String) -> NSImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        // Resolved, so an app reached through a link does not carry the alias badge.
        let icon = NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }
}

struct AppIcon: View {
    let path: String?
    var size: CGFloat = 26
    var fallback = "gearshape.2"
    var body: some View {
        Group {
            if let path, let image = AppIcons.image(path) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Tone.control)
                    .overlay { Image(systemName: fallback).font(.system(size: size * 0.42)).foregroundStyle(Tone.dim) }
                    .padding(size * 0.06)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct SymbolChip: View {
    let symbol: String, color: Color
    var size: CGFloat = 28
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(color)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.16)))
            .accessibilityHidden(true)
    }
}

/// A switch that keeps its color even though the menu bar app is never the active app.
struct PanelSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
    private struct Face: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            Button { withAnimation(Motion.morph(reduceMotion)) { configuration.isOn.toggle() } } label: {
                Capsule().fill(configuration.isOn ? Tone.mint : Tone.track)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Capsule().fill(.white).frame(width: 18, height: 14).padding(2).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    }
                    .frame(width: 34, height: 18).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
        }
    }
}

/// One choice out of a few.
struct Choice<Value: Hashable>: View {
    let options: [(Value, String)], selection: Value, label: String
    let pick: (Value) -> Void
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                Button { withAnimation(Motion.morph(reduceMotion)) { pick(value) } } label: {
                    Text(title).font(.system(size: 12, weight: value == selection ? .semibold : .regular))
                        .foregroundStyle(value == selection ? Tone.buttonInk : Tone.ink)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .background { if value == selection { Capsule().fill(Tone.button).matchedGeometryEffect(id: "pick", in: ns) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == selection ? .isSelected : [])
            }
        }
        .padding(2).background(Capsule().fill(Tone.control))
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}
