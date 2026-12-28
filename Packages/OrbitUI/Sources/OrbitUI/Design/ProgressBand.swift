import SwiftUI

private let ringColors = (OrbitColor.segments + [OrbitColor.segments[0]]).map(\.color)

/// Where the sheen on the filled part is, 0...1 of the way.
enum Sheen {
    /// Seconds for one round. Keep it constant: the clock value is so large that a round that depends on the progress makes the light jump at every update.
    static let round = 2.6
    static func position(at seconds: Double) -> Double { seconds.truncatingRemainder(dividingBy: round) / round }
}

/// The filled part of the ring while something runs. It shows more of Orbit's colors the further it gets.
struct ProgressBand: View, Animatable {
    var fraction: Double
    let band: CGFloat
    var animatableData: Double { get { fraction } set { fraction = newValue } }
    @Environment(\.palette) private var p
    @Environment(\.isStill) private var isStill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A little is visible from the start, so the ring never looks stuck.
        let end = min(max(fraction, 0.014), 1), shape = ArcShape(start: 0, end: end, thickness: band)
        ZStack {
            shape
                .fill(AngularGradient(colors: ringColors, center: .center, angle: .degrees(-90))
                    .shadow(.inner(color: .white.opacity(0.6), radius: 0.8, y: 1.1))
                    .shadow(.inner(color: .black.opacity(0.28), radius: band * 0.13, y: -band * 0.07)))
                .shadow(color: OrbitColor.segments[min(Int(end * 6), 5)].color.opacity(p.isDark ? 0.45 : 0.35), radius: band * 0.42)
                .shadow(color: .black.opacity(p.isDark ? 0.3 : 0.13), radius: band * 0.13, y: band * 0.09)
            if isStill || reduceMotion { if isStill { light(0.62, end) }; tip(end, 0.9) } else {
                // 30 frames are enough for a soft light, and a long backup should not keep the Mac busy.
                TimelineView(.animation(minimumInterval: 1 / 30)) { t in
                    let s = t.date.timeIntervalSinceReferenceDate
                    ZStack { light(Sheen.position(at: s), end); tip(end, 0.72 + 0.28 * sin(s * 2.6)) }
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// A sheen that glides over the filled part, `at` 0...1 of the way.
    private func light(_ at: Double, _ end: Double) -> some View {
        let width = min(0.2, end * 0.6), eased = at * at * (3 - 2 * at), head = eased * end, fade = sin(at * .pi)
        return Circle().inset(by: band / 2).trim(from: 0, to: width)
            .stroke(AngularGradient(stops: [.init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(0.6), location: width * 0.75), .init(color: .white.opacity(0), location: width)], center: .center), style: StrokeStyle(lineWidth: band))
            .rotationEffect(.degrees((head - width) * 360 - 90)).opacity(fade)
            .mask(ArcShape(start: 0, end: end, thickness: band))
    }
    /// The glowing point where the ring grows.
    private func tip(_ end: Double, _ glow: Double) -> some View {
        GeometryReader { g in
            let R = g.size.width / 2, back = Double(band * 0.34 / (R - band / 2)) / (2 * .pi)
            Circle().fill(.white).frame(width: band * 0.26, height: band * 0.26)
                .shadow(color: .white.opacity(0.9), radius: band * 0.16).shadow(color: .white.opacity(0.6 * glow), radius: band * 0.4)
                .opacity(end > 0.03 && end < 0.999 ? 0.55 + 0.45 * glow : 0)
                .offset(y: -(R - band / 2)).rotationEffect(.degrees((end - back) * 360))
                .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// A band that travels around while the length of the work is unknown.
struct SearchBand: View {
    let band: CGFloat
    @Environment(\.isStill) private var isStill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if isStill || reduceMotion { comet.rotationEffect(.degrees(-60)) } else {
            TimelineView(.animation(minimumInterval: 1 / 60)) { t in comet.rotationEffect(.degrees(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.7) / 1.7 * 360)) }
        }
    }
    private var comet: some View {
        let c = OrbitColor.segments
        return ArcShape(start: 0, end: 0.42, thickness: band)
            .fill(AngularGradient(stops: [.init(color: c[3].color.opacity(0), location: 0), .init(color: c[3].color.opacity(0.55), location: 0.14), .init(color: c[4].color, location: 0.28), .init(color: c[0].color, location: 0.42)], center: .center, angle: .degrees(-90)))
            .shadow(color: c[0].color.opacity(0.3), radius: band * 0.35).accessibilityHidden(true)
    }
}

/// One soft wave that leaves the ring when it closes.
struct FinishWave: View {
    @State private var isOut = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Circle().stroke(AngularGradient(colors: ringColors, center: .center, angle: .degrees(-90)), lineWidth: isOut ? 1 : 9)
            .scaleEffect(isOut ? 1.16 : 1).opacity(isOut || reduceMotion ? 0 : 0.75).allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { withAnimation(.easeOut(duration: 0.9)) { isOut = true } }
    }
}
