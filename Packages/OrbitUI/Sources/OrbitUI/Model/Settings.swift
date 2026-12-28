import Foundation
import Observation
import ServiceManagement
import OrbitCore

/// Names shared by Orbit.app and the menu bar app. The menu names and values match MenuUI.MenuKeys.
public enum OrbitSettingsKey {
    public static let suite = "com.kushal.orbit.shared"
    /// String: "system", "light" or "deep" (dark).
    public static let appearance = "look"
    /// [String]: absolute paths that are never cleaned.
    public static let ignoredPaths = "ignoredPaths"
    /// Bool, default false. The user's wish; the system state comes from LoginItemControlling.
    public static let launchMenuAtLogin = "launchMenuAtLogin"
    /// String: a MenuBarValue raw value.
    public static let menuBarValue = "menu.barValue"
    /// [String]: MenuTile raw values that are switched off.
    public static let hiddenTiles = "menu.hiddenTiles"
    /// [String]: AlertKind raw values that are switched off.
    public static let disabledAlerts = "menu.disabledAlerts"
    /// Bool, default false. Also post a macOS notification for new alerts.
    public static let notifications = "menu.notifications"
    /// Bool, default false.
    public static let onboardingDone = "onboardingDone"
    /// Bool, default true.
    public static let showsSystemApps = "apps.showsSystemApps"
    /// Data: BackupChoices as JSON.
    public static let backupChoices = "backup.choices"
    /// Bool, default true. Looks on GitHub for a newer Orbit once a day.
    public static let checksForUpdates = "update.automatic"
    /// String: the version that is not offered again.
    public static let skippedUpdate = "update.skipped"
    /// Date of the last check that got an answer.
    public static let lastUpdateCheck = "update.lastCheck"
}

public enum AppearanceChoice: String, CaseIterable, Sendable, Identifiable {
    case system, light, dark = "deep"
    public var id: String { rawValue }
    public var title: String { switch self { case .system: "Match system"; case .light: "Light"; case .dark: "Dark" } }
}

/// What the menu bar icon shows next to it.
public enum MenuBarValue: String, CaseIterable, Sendable, Identifiable {
    case none, cpu, memory, battery, network
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: "Icon only"; case .cpu: "CPU use"; case .memory: "Memory use"
        case .battery: "Battery level"; case .network: "Download speed"
        }
    }
}

public enum MenuTile: String, CaseIterable, Sendable, Identifiable {
    case protection, deepScan, storage, memory, battery, cpu, network, devices, updates
    public var id: String { rawValue }
    public var title: String { self == .cpu ? "CPU" : self == .deepScan ? "Deep scan" : rawValue.capitalized }
    public var symbol: String {
        switch self {
        case .protection: "shield"; case .deepScan: "shield.lefthalf.filled"; case .storage: "internaldrive"; case .memory: "memorychip"; case .battery: "battery.75percent"
        case .cpu: "cpu"; case .network: "network"; case .devices: "headphones"; case .updates: "arrow.down.app"
        }
    }
}

public enum AlertKind: String, CaseIterable, Sendable, Identifiable {
    case lowDisk, highMemory, appNotResponding, lowDeviceBattery, appMovedToTrash
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .lowDisk: "Disk is almost full"; case .highMemory: "Memory pressure is high"
        case .appNotResponding: "An app stops responding"; case .lowDeviceBattery: "A Bluetooth device is low on battery"
        case .appMovedToTrash: "An app is moved to the Trash"
        }
    }
    public var detail: String {
        switch self {
        case .lowDisk: "Less than 20 GB, or a tenth of a smaller disk."; case .highMemory: "Shows which apps use the most."
        case .appNotResponding: "Offers to quit it."; case .lowDeviceBattery: "Headphones, mouse, keyboard and trackpad."
        case .appMovedToTrash: "Offers to find the files it left behind."
        }
    }
}

@MainActor @Observable
public final class OrbitSettings {
    @ObservationIgnored private let store: UserDefaults

    public var appearance: AppearanceChoice { didSet { put(appearance.rawValue, OrbitSettingsKey.appearance) } }
    public var ignoredPaths: [String] { didSet { put(ignoredPaths, OrbitSettingsKey.ignoredPaths) } }
    public var launchMenuAtLogin: Bool { didSet { put(launchMenuAtLogin, OrbitSettingsKey.launchMenuAtLogin) } }
    public var menuBarValue: MenuBarValue { didSet { put(menuBarValue.rawValue, OrbitSettingsKey.menuBarValue) } }
    public var hiddenTiles: Set<MenuTile> { didSet { put(hiddenTiles.map(\.rawValue).sorted(), OrbitSettingsKey.hiddenTiles) } }
    public var disabledAlerts: Set<AlertKind> { didSet { put(disabledAlerts.map(\.rawValue).sorted(), OrbitSettingsKey.disabledAlerts) } }
    public var notifications: Bool { didSet { put(notifications, OrbitSettingsKey.notifications) } }
    public var onboardingDone: Bool { didSet { put(onboardingDone, OrbitSettingsKey.onboardingDone) } }

    /// Lists the apps that come with macOS under Applications.
    public var showsSystemApps: Bool { didSet { put(showsSystemApps, OrbitSettingsKey.showsSystemApps) } }

    /// What was ticked for the last backup.
    public var backupChoices: BackupChoices { didSet { if let d = try? JSONEncoder().encode(backupChoices) { put(d, OrbitSettingsKey.backupChoices) } } }

    public var checksForUpdates: Bool { didSet { put(checksForUpdates, OrbitSettingsKey.checksForUpdates) } }
    public var skippedUpdate: String? { didSet { if let v = skippedUpdate { put(v, OrbitSettingsKey.skippedUpdate) } } }
    public var lastUpdateCheck: Date? { didSet { if let d = lastUpdateCheck { put(d, OrbitSettingsKey.lastUpdateCheck) } } }

    public init(store: UserDefaults = UserDefaults(suiteName: OrbitSettingsKey.suite) ?? .standard) {
        self.store = store
        MenuTileUpgrade.run(store)
        func text(_ k: String) -> String { store.object(forKey: k) as? String ?? "" }
        func list(_ k: String) -> [String] { store.object(forKey: k) as? [String] ?? [] }
        appearance = AppearanceChoice(rawValue: text(OrbitSettingsKey.appearance)) ?? .system
        ignoredPaths = list(OrbitSettingsKey.ignoredPaths)
        launchMenuAtLogin = store.object(forKey: OrbitSettingsKey.launchMenuAtLogin) as? Bool ?? false
        menuBarValue = MenuBarValue(rawValue: text(OrbitSettingsKey.menuBarValue)) ?? .cpu
        hiddenTiles = Set((store.object(forKey: OrbitSettingsKey.hiddenTiles) as? [String] ?? MenuTileUpgrade.hiddenByDefault).compactMap(MenuTile.init))
        disabledAlerts = Set(list(OrbitSettingsKey.disabledAlerts).compactMap(AlertKind.init))
        notifications = store.object(forKey: OrbitSettingsKey.notifications) as? Bool ?? false
        onboardingDone = store.object(forKey: OrbitSettingsKey.onboardingDone) as? Bool ?? false
        showsSystemApps = store.object(forKey: OrbitSettingsKey.showsSystemApps) as? Bool ?? true
        checksForUpdates = store.object(forKey: OrbitSettingsKey.checksForUpdates) as? Bool ?? true
        skippedUpdate = store.object(forKey: OrbitSettingsKey.skippedUpdate) as? String
        lastUpdateCheck = store.object(forKey: OrbitSettingsKey.lastUpdateCheck) as? Date
        backupChoices = (store.object(forKey: OrbitSettingsKey.backupChoices) as? Data).flatMap { try? JSONDecoder().decode(BackupChoices.self, from: $0) } ?? BackupChoices()
    }
    private func put(_ v: Any, _ k: String) { store.set(v, forKey: k) }

    /// Picks up what the menu bar app changed in the settings both apps share.
    public func reloadShared() {
        let now = OrbitSettings(store: store)
        if now.appearance != appearance { appearance = now.appearance }
        if now.menuBarValue != menuBarValue { menuBarValue = now.menuBarValue }
        if now.hiddenTiles != hiddenTiles { hiddenTiles = now.hiddenTiles }
        if now.disabledAlerts != disabledAlerts { disabledAlerts = now.disabledAlerts }
        if now.notifications != notifications { notifications = now.notifications }
    }

    public func ignore(_ url: URL) {
        let p = url.standardizedFileURL.path
        if !ignoredPaths.contains(p) { ignoredPaths.append(p) }
    }

    /// True when the path is ignored, sits inside an ignored folder, or contains one.
    public func isIgnored(_ url: URL) -> Bool { Self.isIgnored(url.standardizedFileURL.path, by: ignoredPaths) }
    nonisolated static func isIgnored(_ path: String, by ignored: [String]) -> Bool {
        let p = path.lowercased()
        return ignored.contains { raw in
            let i = raw.lowercased()
            return p == i || p.hasPrefix(i + "/") || i.hasPrefix(p + "/")
        }
    }
}

/// Turns the menu bar app's login item on and off.
@MainActor public protocol LoginItemControlling: AnyObject {
    var isEnabled: Bool { get }
    /// Shown under the switch when macOS needs the user to approve it.
    var statusNote: String? { get }
    func setEnabled(_ on: Bool) throws
}

/// The login item app stored in Orbit.app/Contents/Library/LoginItems.
@MainActor public final class ServiceLoginItem: LoginItemControlling {
    private let service: SMAppService
    public init(bundleIdentifier: String) { service = .loginItem(identifier: bundleIdentifier) }
    public var isEnabled: Bool { service.status == .enabled || service.status == .requiresApproval }
    public var statusNote: String? {
        switch service.status {
        case .requiresApproval: "Approve it in System Settings, General, Login Items."
        case .notFound: "The menu bar app was not found inside Orbit."
        default: nil
        }
    }
    public func setEnabled(_ on: Bool) throws {
        guard !Orbit.isDryRun else { return }
        if on { try service.register() } else { try service.unregister() }
    }
}
