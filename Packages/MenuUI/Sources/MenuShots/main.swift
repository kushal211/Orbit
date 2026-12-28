import AppKit
import OrbitCore
import MenuFixtures
import MenuUI
import SwiftUI

// Renders every panel state to PNG files: MenuShots <folder>
// With --live it also opens the real menu bar panel with sample data for a moment and checks it.
guard CommandLine.arguments.count >= 2 else { print("Usage: MenuShots <folder> [--live]"); exit(2) }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

@MainActor
func render(_ view: some View, dark: Bool, name: String) throws {
    let root = view.environment(\.panelIsOpaque, true).padding(EdgeInsets(top: 24, leading: 44, bottom: 56, trailing: 44))
        .background(LinearGradient(colors: dark ? [Color(red: 0.2, green: 0.33, blue: 0.4), Color(red: 0.09, green: 0.13, blue: 0.2)] : [Color(red: 0.74, green: 0.85, blue: 0.9), Color(red: 0.55, green: 0.7, blue: 0.78)], startPoint: .topLeading, endPoint: .bottomTrailing))
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 500, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = host
    window.setContentSize(host.fittingSize)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    // Content such as a finished speed test may have changed the height.
    window.setContentSize(host.fittingSize)
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    let size = host.bounds.size
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    window.close()
}

@MainActor
func makeModel(alerts: [SystemAlert] = [], deep: MenuDeepScan? = nil, status: Bool = true, _ change: (inout MenuPreferences) -> Void = { _ in }) -> MenuModel {
    let defaults = InMemoryDefaults()
    if status { Fixture.recordStatus(in: defaults) }
    var p = MenuPreferences(); change(&p); p.save(to: defaults)
    let model = MenuModel(monitor: FixtureMonitor(), openMain: { _ in }, defaults: defaults, deepScan: deep ?? MenuDeepScan(FixtureScan()), isDryRun: true)
    model.quitMenuApp = {}
    Fixture.history(alerts: alerts).forEach(model.receive)
    return model
}

/// Uses the real status item and panel, then removes them.
@MainActor
func checkLivePanel() throws {
    func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func check(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "FAILED", what); if !ok { exitCode = 1 } }
    var exitCode: Int32 = 0
    app.setActivationPolicy(.accessory)
    let model = makeModel(), controller = StatusItemController(model: model, quitApp: {})
    wait(0.5)
    controller.open(); wait(0.8)
    guard let panel = app.windows.first(where: { $0 is NSPanel && $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) }) else { print("FAILED no panel"); exit(1) }
    check(controller.isOpen && model.isPanelOpen, "opens")
    check(panel.isKeyWindow && !app.isActive, "takes keys without activating the app (key \(panel.isKeyWindow), active \(app.isActive))")
    check(NSScreen.screens.contains { $0.frame.contains(NSPoint(x: panel.frame.midX, y: panel.frame.maxY - 20)) }, "is on a display \(panel.frame)")
    func shot(_ name: String) throws {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
    }
    try shot("live-home")
    withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { model.route = .detail(.memory) }
    for i in 1...3 { wait(0.07); try shot("live-morph-\(i)") }
    wait(0.6); try shot("live-memory")
    panel.cancelOperation(nil); wait(0.5)
    check(!controller.isOpen && !panel.isVisible, "closes on Escape")
    controller.open(); wait(0.05); controller.close(); controller.open(); wait(0.5)
    check(panel.isVisible && model.route == .home, "reopens at home after a quick close")
    controller.invalidate(); wait(0.1)
    check(!panel.isVisible, "is removed")
    exit(exitCode)
}

try MainActor.assumeIsolated {
        if CommandLine.arguments.contains("--live") { try checkLivePanel(); exit(0) }
    for dark in [true, false] {
        let main = makeModel()
        try render(MenuPanelView(model: main), dark: dark, name: "home")
        for kind in TileKind.allCases {
            main.route = .detail(kind)
            try render(MenuPanelView(model: main), dark: dark, name: "detail-\(kind.rawValue)")
        }
        main.route = .detail(.network); main.runSpeedTest()
        try render(MenuPanelView(model: main), dark: dark, name: "speedtest")
        main.route = .detail(.memory); main.askToQuit(Fixture.music)
        try render(MenuPanelView(model: main), dark: dark, name: "quit")
        main.ignore(Fixture.lowBattery, .week); main.route = .settings
        try render(MenuPanelView(model: main), dark: dark, name: "settings")

        let alerts = makeModel(alerts: [Fixture.notResponding, Fixture.lowBattery, Fixture.lowDisk])
        try render(MenuPanelView(model: alerts), dark: dark, name: "alerts")
        alerts.askToQuit(Fixture.music, forceOnly: true)
        try render(MenuPanelView(model: alerts), dark: dark, name: "alert-force-quit")

        let fresh = makeModel(status: false) { $0.hiddenTiles = [.devices] }
        try render(MenuPanelView(model: fresh), dark: dark, name: "first-run")
        fresh.route = .detail(.protection)
        try render(MenuPanelView(model: fresh), dark: dark, name: "first-run-protection")

        fresh.route = .detail(.deepScan)
        try render(MenuPanelView(model: fresh), dark: dark, name: "first-run-deep")
        let scan = FixtureScan(), busy = makeModel(deep: MenuDeepScan(scan))
        busy.scanAsAdministrator(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        scan.send(.started); scan.send(.progress(DeepProgress(done: 10, total: 23, step: "Infected Xcode projects"))); RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        try render(MenuPanelView(model: busy), dark: dark, name: "deep-running")
        busy.route = .detail(.deepScan)
        try render(MenuPanelView(model: busy), dark: dark, name: "deep-running-detail")

        let labels = MenuBarValue.allCases.map { v in makeModel(alerts: v == .memory ? [Fixture.memory] : []) { $0.barValue = v } }
        try render(HStack(spacing: 22) { ForEach(Array(labels.enumerated()), id: \.offset) { MenuBarLabel(model: $0.element) } }.foregroundStyle(dark ? .white : .black), dark: dark, name: "menubar")
    }
}
print("Saved to \(folder.path)")
