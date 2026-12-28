import Testing
import Foundation
import OrbitCore
@testable import OrbitUI

@Suite struct ContrastTests {
    private func luminance(_ c: RGB) -> Double {
        func f(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b)
    }
    private func contrast(_ a: RGB, _ b: RGB) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    /// Text and status colors against each solid ground color a section uses. Light effects on top are checked by eye in OrbitShots.
    @Test(arguments: SectionID.allCases, [true, false]) func textIsReadable(_ s: SectionID, _ dark: Bool) {
        let p = OrbitPalette(s, dark: dark)
        for (name, g) in [("ground", p.ground), ("top", p.groundTop), ("bottom", p.groundBottom), ("sidebar", p.sidebar), ("sheet", p.sheet)] {
            #expect(contrast(p.ink, g) >= 4.5, "ink on \(name)")
            #expect(contrast(p.dim, g) >= 4.5, "dim on \(name): \(contrast(p.dim, g))")
        }
        for c in [OrbitColor.danger, OrbitColor.segments[0], OrbitColor.segments[2]] {
            for g in [p.ground, p.sheet] { #expect(contrast(p.statusRGB(c), g) >= 4.5, "status: \(contrast(p.statusRGB(c), g))") }
        }
    }
}

@MainActor @Suite struct ProtectionTests {
    /// A known threat that nobody ticked must still be counted.
    @Test func anUntickedThreatStillCounts() async {
        let box = Sandbox(), e = box.file("bad.app", on: false)
        let g = ScanGroup(id: "threats", title: "Known threats", subtitle: "", symbol: "shield", unit: .count, items: [ScanItem(id: "t", title: "Bad", paths: [e])])
        let app = Fixtures.model(engines: [.protection: FixtureEngine(ScanReport(section: .protection, groups: [g]))], remover: box.remover)
        let m = app.sections[.protection]!
        await m.scanAndWait()
        #expect(m.selectedItems.isEmpty && m.threatCount == 1)
    }
}

@Suite struct RingSheen {
    @Test func glidesWithoutJumps() {
        // One minute at 30 frames a second, at a real clock time. The position must not depend on the progress.
        let at = (0...1800).map { Sheen.position(at: 820_000_000 + Double($0) / 30) }
        #expect(at.allSatisfy { (0..<1).contains($0) })
        // Forward by a small step each frame; a new round starts at 0.
        let steps = zip(at, at.dropFirst()).map { a, b in b >= a ? b - a : b + 1 - a }
        #expect(steps.allSatisfy { $0 > 0 && $0 < 0.05 })
    }
}

@Suite struct VersionText {
    @Test func comesFromTheApp() {
        let v = AppVersion.read(["CFBundleShortVersionString": "1.1.0"])
        #expect(v == "Version 1.1.0" && AppVersion.full(v, build: "2") == "Version 1.1.0 (2)" && AppVersion.full(v, build: nil) == v)
        #expect(AppVersion.full(AppVersion.read(nil), build: "2") == "Development build")
    }
}
