import SwiftUI
import OrbitCore

public struct RingSegment: Identifiable, Equatable, Sendable {
    public let id: String
    public var value: Double, color: RGB, label: String
    public init(id: String, value: Double, color: RGB, label: String) { self.id = id; self.value = value; self.color = color; self.label = label }

    /// The largest entries get their own color; the rest share one arc.
    public static func from<T>(_ all: [T], limit: Int = 6, id: (T) -> String, value: (T) -> Double, label: (T) -> String) -> [RingSegment] {
        var out = all.prefix(limit).enumerated().map { RingSegment(id: id($1), value: value($1), color: OrbitColor.segment($0), label: label($1)) }
        if all.count > limit { out.append(RingSegment(id: "rest", value: all.dropFirst(limit).reduce(0) { $0 + value($1) }, color: OrbitColor.rest, label: "Everything else")) }
        return out
    }
}

/// A piece of a ring with softly rounded corners. Angles are turns: 0 is the top, 1 is once around, clockwise.
struct ArcShape: Shape {
    var start: Double, end: Double
    var thickness: CGFloat
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(start, end) }
        set { start = newValue.first; end = newValue.second }
    }
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY), R = min(rect.width, rect.height) / 2, r = max(R - thickness, 1)
        let sweep = min(end - start, 1)
        guard sweep > 0.0004 else { return Path() }
        func pt(_ rad: CGFloat, _ a: Double) -> CGPoint { CGPoint(x: c.x + rad * cos(a), y: c.y + rad * sin(a)) }
        let a0 = start * 2 * .pi - .pi / 2, a1 = a0 + sweep * 2 * .pi
        var p = Path()
        if sweep > 0.9995 {
            p.addArc(center: c, radius: R, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
            p.closeSubpath()
            p.move(to: CGPoint(x: c.x + r, y: c.y))
            p.addArc(center: c, radius: r, startAngle: .zero, endAngle: .degrees(-360), clockwise: true)
            p.closeSubpath()
            return p
        }
        let k = min(thickness * 0.3, CGFloat(a1 - a0) * r * 0.48), o = Double(k / R), i = Double(k / r)
        p.move(to: pt(R, a0 + o))
        p.addArc(center: c, radius: R, startAngle: .radians(a0 + o), endAngle: .radians(a1 - o), clockwise: false)
        p.addQuadCurve(to: pt(R - k, a1), control: pt(R, a1))
        p.addLine(to: pt(r + k, a1))
        p.addQuadCurve(to: pt(r, a1 - i), control: pt(r, a1))
        p.addArc(center: c, radius: r, startAngle: .radians(a1 - i), endAngle: .radians(a0 + i), clockwise: true)
        p.addQuadCurve(to: pt(r + k, a0), control: pt(r, a0))
        p.addLine(to: pt(R - k, a0))
        p.addQuadCurve(to: pt(R, a0 + o), control: pt(R, a0))
        p.closeSubpath()
        return p
    }
}

/// Turns values into arcs. Every arc stays visible, however small its share.
enum RingLayout {
    static let smallest = 0.012
    static func arcs(_ values: [Double], sweep: Double = 1) -> [(start: Double, end: Double)] {
        let sum = values.reduce(0) { $0 + max($1, 0) }
        guard sum > 0, sweep > 0 else { return values.map { _ in (0, 0) } }
        let shown = values.filter { $0 > 0 }.count
        let floor = min(smallest, sweep / Double(max(shown, 1)) / 2)
        let raised = values.map { $0 > 0 ? max($0 / sum * sweep, floor) : 0 }
        let scale = sweep / raised.reduce(0, +), gap = shown > 1 || sweep < 1 ? min(0.0075, floor / 2) : 0
        var at = 0.0
        return raised.map { v in
            guard v > 0 else { return (at, at) }
            let w = v * scale
            defer { at += w }
            return shown == 1 && sweep >= 1 ? (0, 1) : (at + gap / 2, at + w - gap / 2)
        }
    }
    static func index(at p: CGPoint, size: CGFloat, thickness: CGFloat, arcs: [(start: Double, end: Double)]) -> Int? {
        let x = p.x - size / 2, y = p.y - size / 2, d = hypot(x, y)
        guard d <= size / 2 + 3, d >= size / 2 - thickness - 3 else { return nil }
        var t = (atan2(y, x) + .pi / 2) / (2 * .pi)
        if t < 0 { t += 1 }
        return arcs.firstIndex { t >= $0.start - 0.003 && t <= $0.end + 0.003 && $0.end > $0.start }
    }
}

public enum RingMode: Equatable, Sendable {
    /// Nothing measured yet.
    case idle
    /// Shares of a whole.
    case share
    /// `fraction` of the ring is filled; nil means the length is unknown.
    case scanning(Double?)
    /// The whole band fills from the top; nil means the length is unknown.
    case progress(Double?)
    /// A closed ring in one color.
    case complete(RGB)
}

/// Orbit's signature: a lit ring that shows shares, fills during a scan and holds the main button.
public struct OrbitRing<Center: View>: View {
    var segments: [RingSegment], mode: RingMode
    @Binding var highlighted: String?
    var onSelect: ((String) -> Void)?
    var center: Center
    @Environment(\.palette) private var palette
    @Environment(\.isStill) private var isStill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(segments: [RingSegment] = [], mode: RingMode, highlighted: Binding<String?> = .constant(nil), onSelect: ((String) -> Void)? = nil, @ViewBuilder center: () -> Center) {
        self.segments = segments; self.mode = mode; _highlighted = highlighted; self.onSelect = onSelect; self.center = center()
    }

    private static var slots: Int { 7 }
    private var arcs: [(start: Double, end: Double)] {
        switch mode {
        case .idle, .progress: []
        case .complete: [(0, 1)]
        case .share: RingLayout.arcs(segments.map(\.value))
        case .scanning(let f): RingLayout.arcs(segments.map(\.value), sweep: min(max(f ?? 0.6, 0), 0.999))
        }
    }
    private var isScanning: Bool { if case .scanning = mode { true } else { false } }

    public var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height), band = size * 0.098, arcs = arcs
            ZStack {
                track(size, band)
                ForEach(0..<Self.slots, id: \.self) { i in segment(i, arcs, band) }
                if isScanning { sweep(band) }
                if case .progress(let f) = mode {
                    if let f { ProgressBand(fraction: min(max(f, 0), 1), band: band).animation(reduceMotion || isStill ? nil : .smooth(duration: 1), value: f) } else { SearchBand(band: band) }
                }
                hub(size, band)
                center.frame(width: size * 0.56, height: size * 0.56)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .onContinuousHover { phase in
                guard mode == .share else { return }
                if case .active(let p) = phase, let i = RingLayout.index(at: p, size: size, thickness: band, arcs: arcs), i < segments.count { set(segments[i].id) } else { set(nil) }
            }
            .simultaneousGesture(SpatialTapGesture().onEnded { t in
                guard mode == .share, let onSelect, let i = RingLayout.index(at: t.location, size: size, thickness: band, arcs: arcs), i < segments.count else { return }
                onSelect(segments[i].id)
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(OrbitMotion.morph, value: segments)
        .animation(OrbitMotion.morph, value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken)
    }

    /// The arc to light: the highlighted entry itself, or the shared arc when it has none of its own.
    private var litID: String? {
        guard mode == .share, let h = highlighted else { return nil }
        return segments.contains { $0.id == h && $0.value > 0 } ? h : segments.first { $0.id == "rest" }?.id
    }
    private func set(_ id: String?) { if highlighted != id { withAnimation(OrbitMotion.quick) { highlighted = id } } }

    private var spoken: String {
        if case .progress(let f) = mode { return f.map { "\(Int($0 * 100)) percent done" } ?? "Working" }
        let sum = segments.reduce(0) { $0 + $1.value }
        guard mode == .share, sum > 0 else { return "Ring" }
        return segments.map { "\($0.label), \(Int(($0.value / sum * 100).rounded())) percent" }.joined(separator: ". ")
    }

    // The groove the arcs sit in.
    private func track(_ size: CGFloat, _ band: CGFloat) -> some View {
        ZStack {
            ArcShape(start: 0, end: 1, thickness: band)
                .fill(palette.track.shadow(.inner(color: .black.opacity(palette.isDark ? 0.42 : 0.16), radius: band * 0.16, y: band * 0.09)))
            Circle().strokeBorder(.white.opacity(palette.isDark ? 0.09 : 0.75), lineWidth: 1).mask(LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom))
            Canvas { ctx, s in
                let c = CGPoint(x: s.width / 2, y: s.height / 2), mid = s.width / 2 - band / 2
                for i in 0..<72 {
                    let a = Double(i) / 72 * 2 * .pi, long = i % 6 == 0, h = band * (long ? 0.17 : 0.09)
                    var p = Path()
                    p.move(to: CGPoint(x: c.x + (mid - h) * cos(a), y: c.y + (mid - h) * sin(a)))
                    p.addLine(to: CGPoint(x: c.x + (mid + h) * cos(a), y: c.y + (mid + h) * sin(a)))
                    ctx.stroke(p, with: .color(palette.ink.color.opacity(long ? 0.34 : 0.17)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                }
            }
            .opacity(mode == .share ? 0 : 1)
            // All six colors in a hairline: what the ring will show once there is something to measure.
            Circle().inset(by: band + size * 0.011).stroke(AngularGradient(colors: (OrbitColor.segments + [OrbitColor.segments[0]]).map(\.color), center: .center, angle: .degrees(-90)), lineWidth: size * 0.0085)
                .opacity(mode == .idle ? 1 : 0)
        }
    }

    @ViewBuilder private func segment(_ i: Int, _ arcs: [(start: Double, end: Double)], _ band: CGFloat) -> some View {
        let on = i < arcs.count, a = on ? arcs[i] : (start: arcs.last?.end ?? 0, end: arcs.last?.end ?? 0)
        let c: RGB = if case .complete(let c) = mode { c } else { i < segments.count ? segments[i].color : OrbitColor.segment(i) }
        let id = i < segments.count ? segments[i].id : nil, lit = litID != nil && litID == id, dimmed = litID != nil && !lit
        let shape = ArcShape(start: a.start, end: a.end, thickness: band)
        // One light source, up and to the left, shared by every arc.
        shape
            .fill(LinearGradient(colors: [c.mixed(.white, 0.26).color, c.color, c.mixed(c.deep, 0.62).color], startPoint: .topLeading, endPoint: .bottomTrailing)
                .shadow(.inner(color: .white.opacity(0.55), radius: 0.8, y: 1.1))
                .shadow(.inner(color: c.deep.mixed(.black, 0.25).color.opacity(0.6), radius: band * 0.13, y: -band * 0.07)))
            .shadow(color: c.color.opacity(palette.isDark ? (lit ? 0.55 : 0.2) : 0), radius: lit ? band * 0.5 : band * 0.32)
            .shadow(color: .black.opacity(palette.isDark ? 0.3 : 0.15), radius: band * 0.13, y: band * 0.09)
            .scaleEffect(lit ? 1.022 : 1)
            .opacity(dimmed ? 0.38 : 1)
    }

    @ViewBuilder private func sweep(_ band: CGFloat) -> some View {
        let light = palette.isDark ? Color.white : palette.accent.color
        // A light that runs along the bottom of the groove, above the arcs.
        let comet = Circle().inset(by: band / 2).trim(from: 0.7, to: 0.985)
            .stroke(AngularGradient(stops: [.init(color: light.opacity(0), location: 0.7), .init(color: light.opacity(0.22), location: 0.86), .init(color: light.opacity(0.95), location: 0.985)], center: .center), style: StrokeStyle(lineWidth: band * 0.2, lineCap: .round))
            .shadow(color: light.opacity(palette.isDark ? 0.7 : 0.35), radius: band * 0.22)
        if isStill || reduceMotion { comet.rotationEffect(.degrees(reduceMotion ? -90 : 200)) } else {
            TimelineView(.animation) { t in comet.rotationEffect(.degrees(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.1) / 2.1 * 360)) }
        }
    }

    private func hub(_ size: CGFloat, _ band: CGFloat) -> some View {
        let d = size - band * 2 - size * 0.075
        return Circle()
            .fill(LinearGradient(colors: [palette.hubTop.color, palette.hubBottom.color], startPoint: .top, endPoint: .bottom))
            .overlay(Circle().strokeBorder(LinearGradient(colors: [.white.opacity(palette.isDark ? 0.34 : 1), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(Circle().inset(by: size * 0.022).strokeBorder(palette.line.opacity(0.55), lineWidth: 1))
            .shadow(color: .black.opacity(palette.isDark ? 0.4 : 0.14), radius: size * 0.05, y: size * 0.03)
            .frame(width: d, height: d)
    }
}
