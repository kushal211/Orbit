import AppKit
import OrbitCore
import OrbitLink
import DeepScanKit
import MenuUI
import MonitorKit

@MainActor final class MenuDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusItemController?, scheduler: DeepScheduler?, deepScan: MenuDeepScan?
    func applicationDidFinishLaunching(_ n: Notification) {
        let notifier = SystemNotifier.ifAvailable()
        // Deep scans were asked for by the user, so their results are announced even when alerts are not.
        let announce = { (title: String, body: String) in
            _ = Task { if await notifier?.permission(ask: true) == .allowed { notifier?.post(title: title, body: body, id: "deep-scan") } }
        }
        let service = DeepScanService(defaults: MenuKeys.defaults)
        let deepScan = MenuDeepScan(service) { r in if let m = DeepScheduler.message(r) { announce(m.title, m.body) } }
        self.deepScan = deepScan
        let model = MenuModel(monitor: SystemMonitor(), openMain: { OrbitApps.openMain($0.map { OrbitLink(section: $0) }) }, notifier: notifier, deepScan: deepScan)
        model.openGroup = { OrbitApps.openMain(OrbitLink(section: $0, groupID: $1)) }
        controller = StatusItemController(model: model)
        notifier?.onOpenMessage = { id in
            guard id == "deep-scan" else { return false }
            OrbitApps.openMain(OrbitLink(section: .protection, groupID: "deep")); return true
        }
        scheduler = DeepScheduler(service: service) { announce($0, $1) }
        scheduler?.start()
    }
    func applicationWillTerminate(_ n: Notification) { scheduler?.invalidate(); deepScan?.stop(); controller?.invalidate() }
}

// Held until the process ends, so there is never a second icon in the menu bar.
guard let lock = SingleInstance("menu") else { exit(0) }
MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = MenuDelegate()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime((delegate, lock)) { app.run() }
}
