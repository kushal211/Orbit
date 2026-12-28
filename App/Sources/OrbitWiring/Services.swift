import Foundation
import AppsKit
import BackupKit
import OrbitCore
import OrbitLink
import OrbitUI
import CleanupKit
import DeepScanKit
import GuardKit
import MenuUI
import MonitorKit
import os

/// The real engines. All of them share one removal policy, which follows the ignored list in Settings.
public struct Services: Sendable {
    public let policy: RemovalPolicy, remover: SafeRemover
    public let engines: [SectionID: any SectionEngine]
    public let apps: AppsEngine
    public let space: SpaceMapper
    public let startup: any StartupProviding

    public init(ignoredPaths: @escaping @Sendable () -> [String]) {
        policy = RemovalPolicy(currentIgnoredPaths: ignoredPaths)
        remover = SafeRemover(policy: policy)
        let performance = PerformanceEngine()
        startup = performance
        engines = [.cleanup: CleanupEngine(policy: policy), .protection: GuardEngine(policy: policy),
                   .performance: performance, .clutter: ClutterEngine(policy: policy)]
        apps = AppsEngine(policy: policy)
        space = SpaceMapper(policy: policy)
    }
    /// Reads the ignored list from the store that OrbitSettings writes.
    public static func live(store: UserDefaults) -> Services {
        let box = Store(store)
        return Services { box.defaults.object(forKey: OrbitSettingsKey.ignoredPaths) as? [String] ?? [] }
    }
    /// UserDefaults may be used from any thread.
    private final class Store: @unchecked Sendable { let defaults: UserDefaults; init(_ d: UserDefaults) { defaults = d } }
}

@MainActor public enum Wiring {
    public static var sharedStore: UserDefaults { UserDefaults(suiteName: OrbitSettingsKey.suite) ?? .standard }

    /// The main window's model on top of the real engines. Scan results are passed on to the menu bar app.
    public static func model(store: UserDefaults? = nil) -> OrbitAppModel {
        let store = store ?? sharedStore
        let s = Services.live(store: store), deep = DeepScanService(defaults: store)
        let m = OrbitAppModel(engines: s.engines, apps: s.apps, space: s.space, startup: s.startup, remover: s.remover, assistant: OrbitAssistant(),
                              settings: OrbitSettings(store: store), loginItem: ServiceLoginItem(bundleIdentifier: OrbitApps.menuID),
                              deepScan: deep, backup: BackupEngine(remover: s.remover), updates: AppUpdater())
        m.onReport = { [weak m] section in if let m { record(section, m, in: store) } }
        // The menu bar app closes as well, so a scan that it runs counts too.
        m.updates?.busyReason = { [weak m] in m?.reasonToStayOpen ?? (deep.isBusy ? "A deep scan is running. Install the update when it has finished." : nil) }
        m.updates?.restart = { OrbitApps.restart() }
        return m
    }

    static func record(_ section: SectionID, _ m: OrbitAppModel, in store: UserDefaults) {
        switch section {
        case .protection: if let s = m.sections[.protection] { SharedStatus.recordProtection(findings: s.selectedItems.count, in: store) }
        case .cleanup: if let s = m.sections[.cleanup] { SharedStatus.recordCleanup(bytes: s.selectedBytes, in: store) }
        case .applications: SharedStatus.recordUpdates(m.apps.updates.map { UpdateSummary($0) }, in: store)
        default: break
        }
    }
}

public extension OrbitAppModel {
    /// Shows what an orbitapp:// link points to. A review that is open stays open, and during the first-run guide the section waits behind it.
    func follow(_ url: URL) {
        guard let l = OrbitLink(url) else { return }
        open(l.section, groupID: l.groupID)
        Logger(subsystem: OrbitApps.mainID, category: "links").notice("Link to \(l.section.rawValue, privacy: .public), showing \(self.section.rawValue, privacy: .public)")
    }
    /// Why an update has to wait. Nil when Orbit can close.
    var reasonToStayOpen: String? {
        if backup?.isRunning == true { return "A backup is running. Install the update when it has finished." }
        if restore?.isRunning == true { return "A restore is running. Install the update when it has finished." }
        return isChangingThings || deepScan?.isRunning == true ? "Orbit is still working. Install the update when it has finished." : nil
    }
    /// The new version is being checked or put in place.
    var isUpdatingItself: Bool { switch updates?.phase { case .working(.checking), .working(.installing): true; default: false } }
    /// True while files are being moved or tasks run, when quitting would leave a job half done.
    var isChangingThings: Bool {
        if backup?.isRunning == true || restore?.isRunning == true || deepScan?.isCleaning == true || smartCare.phase == .working || lens.phase == .working || sections.values.contains(where: { $0.phase == .working }) { return true }
        switch apps.phase { case .working, .quitting: return true; default: return false }
    }
}
