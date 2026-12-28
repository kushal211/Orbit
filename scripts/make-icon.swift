// Draws the Orbit icon: the ring from the app, standing on deep teal glass.
// Usage: swift make-icon.swift <folder for Orbit.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])! }
func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> CGColor {
    func c(_ s: UInt32) -> CGFloat { let x = CGFloat(a >> s & 255), y = CGFloat(b >> s & 255); return (x + (y - x) * t) / 255 }
    return CGColor(colorSpace: space, components: [c(16), c(8), c(0), 1])!
}
func gradient(_ c: [CGColor], _ at: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: space, colors: c as CFArray, locations: at)! }

/// Continuous-corner square, as a superellipse-like curve.
func tile(_ r: CGRect) -> CGPath { NSBezierPath(roundedRect: r, xRadius: r.width * 0.225, yRadius: r.width * 0.225).cgPath }

/// One arc with rounded corners. Angles in degrees, clockwise from the top.
func arc(_ c: CGPoint, _ inner: CGFloat, _ outer: CGFloat, _ from: CGFloat, _ to: CGFloat, _ corner: CGFloat) -> CGPath {
    func rad(_ d: CGFloat) -> CGFloat { (90 - d) * .pi / 180 }
    // Draw it smaller by the corner and let a round stroke grow it back.
    let i = inner + corner, o = outer - corner, di = asin(corner / i) * 180 / .pi, do_ = asin(corner / o) * 180 / .pi
    let p = CGMutablePath()
    p.addArc(center: c, radius: o, startAngle: rad(from + do_), endAngle: rad(to - do_), clockwise: true)
    p.addArc(center: c, radius: i, startAngle: rad(to - di), endAngle: rad(from + di), clockwise: false)
    p.closeSubpath()
    return p.union(p.copy(strokingWithWidth: corner * 2, lineCap: .round, lineJoin: .round, miterLimit: 1))
}

func draw(_ px: Int) -> CGImage {
    let g = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(px) / 1024, small = px <= 32
    g.scaleBy(x: k, y: k); g.interpolationQuality = .high; g.setAllowsAntialiasing(true)
    let box = CGRect(x: 100, y: 100, width: 824, height: 824), c = CGPoint(x: 512, y: 512), shape = tile(box)

    // Shadow offsets and blurs ignore the scale, so they are scaled by hand.
    g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -12 * k), blur: 28 * k, color: rgb(0x000000, 0.38)); g.addPath(shape); g.setFillColor(rgb(0x0E3B43)); g.fillPath(); g.restoreGState()

    g.saveGState(); g.addPath(shape); g.clip()
    g.drawLinearGradient(gradient([rgb(0x2C8790), rgb(0x12505A), rgb(0x07242B)], [0, 0.46, 1]), start: CGPoint(x: 400, y: 924), end: CGPoint(x: 600, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    g.drawRadialGradient(gradient([rgb(0x9BF0E4, 0.42), rgb(0x9BF0E4, 0)], [0, 1]), startCenter: CGPoint(x: 340, y: 930), startRadius: 0, endCenter: CGPoint(x: 340, y: 930), endRadius: 620, options: [])
    g.drawRadialGradient(gradient([rgb(0x021216, 0.55), rgb(0x021216, 0)], [0, 1]), startCenter: CGPoint(x: 560, y: 60), startRadius: 0, endCenter: CGPoint(x: 560, y: 60), endRadius: 560, options: [])

    let inner: CGFloat = small ? 176 : 206, outer: CGFloat = small ? 352 : 330
    // The groove the ring sits in.
    if !small {
        let ring = CGMutablePath(); ring.addEllipse(in: CGRect(x: c.x - 352, y: c.y - 352, width: 704, height: 704)); ring.addEllipse(in: CGRect(x: c.x - 184, y: c.y - 184, width: 368, height: 368))
        g.saveGState(); g.addPath(ring); g.clip(using: .evenOdd)
        g.drawLinearGradient(gradient([rgb(0x021418, 0.62), rgb(0x021418, 0.3)], [0, 1]), start: CGPoint(x: 512, y: 864), end: CGPoint(x: 512, y: 160), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
        g.setStrokeColor(rgb(0xFFFFFF, 0.13)); g.setLineWidth(2.5)
        g.addArc(center: c, radius: 352, startAngle: .pi * 1.08, endAngle: .pi * 1.92, clockwise: false); g.strokePath()
    }

    // Four arcs of different length: what takes space, largest first.
    let gap: CGFloat = small ? 13 : 9
    let parts: [(UInt32, UInt32, CGFloat)] = [(0xFFE6A3, 0xF6AE2D, 158), (0xFFA88C, 0xE9512F, 88), (0xB6F3DD, 0x43B391, 66), (0xB5DEFF, 0x4594E6, 48)]
    var at: CGFloat = -12
    for (light, deep, size) in parts {
        let p = arc(c, inner, outer, at + gap / 2, at + size - gap / 2, small ? 20 : 24), b = p.boundingBox
        at += size
        g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 22 * k, color: rgb(0x000A0D, 0.6)); g.addPath(p); g.setFillColor(rgb(deep)); g.fillPath(); g.restoreGState()
        g.saveGState(); g.addPath(p); g.clip()
        g.drawLinearGradient(gradient([rgb(light), mix(light, deep, 0.55), rgb(deep)], [0, 0.45, 1]), start: CGPoint(x: b.midX - 60, y: b.maxY), end: CGPoint(x: b.midX + 60, y: b.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        if !small {
            // Round the surface: light along the outer edge, shade along the inner one.
            g.drawRadialGradient(gradient([rgb(0x000000, 0.2), rgb(0x000000, 0), rgb(0xFFFFFF, 0), rgb(0xFFFFFF, 0.22)], [0, 0.34, 0.62, 1]), startCenter: c, startRadius: inner, endCenter: c, endRadius: outer, options: [])
            g.setBlendMode(.plusLighter); g.addPath(p); g.setLineWidth(5)
            g.replacePathWithStrokedPath(); g.clip()
            g.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.42), rgb(0xFFFFFF, 0)], [0, 1]), start: CGPoint(x: 430, y: 850), end: CGPoint(x: 540, y: 500), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        g.restoreGState()
    }

    // The lens in the middle.
    let r: CGFloat = small ? 118 : 158, hub = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
    g.saveGState(); g.setShadow(offset: CGSize(width: 0, height: -16 * k), blur: 34 * k, color: rgb(0x000A0D, 0.65)); g.setFillColor(rgb(0x1C6872)); g.fillEllipse(in: hub); g.restoreGState()
    g.saveGState(); g.addEllipse(in: hub); g.clip()
    g.drawLinearGradient(gradient([rgb(0x62C9C7), rgb(0x227580), rgb(0x0C3A43)], [0, 0.5, 1]), start: CGPoint(x: 460, y: hub.maxY), end: CGPoint(x: 560, y: hub.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    if !small {
        g.drawRadialGradient(gradient([rgb(0xD6FFF8, 0.5), rgb(0xD6FFF8, 0.16), rgb(0xD6FFF8, 0)], [0, 0.45, 1]), startCenter: CGPoint(x: 476, y: 668), startRadius: 0, endCenter: CGPoint(x: 476, y: 668), endRadius: 230, options: [])
        g.drawRadialGradient(gradient([rgb(0x7FF0DC, 0.34), rgb(0x7FF0DC, 0)], [0, 1]), startCenter: CGPoint(x: 540, y: 344), startRadius: 0, endCenter: CGPoint(x: 540, y: 344), endRadius: 170, options: [])
    }
    g.restoreGState()
    if !small {
        g.saveGState(); g.addEllipse(in: hub.insetBy(dx: 2, dy: 2)); g.setLineWidth(4); g.replacePathWithStrokedPath(); g.clip()
        g.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.7), rgb(0xFFFFFF, 0.04)], [0, 1]), start: CGPoint(x: 470, y: hub.maxY), end: CGPoint(x: 540, y: hub.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }
    // Light on the rim of the tile.
    g.addPath(tile(box.insetBy(dx: 2.5, dy: 2.5))); g.setLineWidth(5); g.replacePathWithStrokedPath(); g.clip()
    g.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.5), rgb(0xFFFFFF, 0.05), rgb(0xFFFFFF, 0.12)], [0, 0.55, 1]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    g.restoreGState()
    return g.makeImage()!
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let rep = NSBitmapImageRep(cgImage: draw(size * scale))
    rep.size = NSSize(width: size, height: size)
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
}
