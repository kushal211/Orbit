import OrbitCore
import Foundation

/// Names shared by Orbit.app and OrbitMenu.app. Both read and write the suite below.
public enum MenuKeys {
    public static let suiteName = "com.kushal.orbit.shared"

    // Results that the main app records after its own scans.
    /// Date. When Protection last finished a scan.
    public static let protectionLastScan = "protection.lastScanDate"
    /// Int. How many items that scan suggested to review. 0 means no known threats were found.
    public static let protectionFindings = "protection.lastFindings"
    /// Date. When Cleanup last finished a scan.
    public static let cleanupLastScan = "cleanup.lastScanDate"
    /// Int. Bytes that scan found and ticked.
    public static let cleanupBytes = "cleanup.lastFoundBytes"
    /// Date. When app updates were last checked.
    public static let updatesLastCheck = "updates.lastCheckDate"
    /// Data. JSON array of `UpdateSummary`.
    public static let updatesList = "updates.list"

    // Settings.
    /// String. A `MenuBarValue` raw value.
    public static let menuBarValue = "menu.barValue"
    /// [String]. `TileKind` raw values in display order.
    public static let tileOrder = "menu.tileOrder"
    /// [String]. `TileKind` raw values that are hidden.
    public static let hiddenTiles = "menu.hiddenTiles"
    /// Double. Seconds between updates while the panel is open.
    public static let refreshInterval = "menu.refreshInterval"
    /// [String]. `AlertType` raw values that are switched off.
    public static let disabledAlerts = "menu.disabledAlerts"
    /// Bool. Post a notification for new alerts.
    public static let notifications = "menu.notifications"
    /// Data. JSON of `AlertIgnores`.
    public static let ignoredAlerts = "menu.ignoredAlerts"
    /// String. "system", "deep" or "light".
    public static let look = "look"

    /// The shared defaults. Falls back to the standard ones if the suite cannot be opened.
    public static var defaults: UserDefaults { UserDefaults(suiteName: suiteName) ?? .standard }
}

public struct UpdateSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String { path }
    public var name: String, path: String, currentVersion: String?, newVersion: String
    public init(name: String, path: String, currentVersion: String?, newVersion: String) {
        self.name = name; self.path = path; self.currentVersion = currentVersion; self.newVersion = newVersion
    }
    public init(_ update: AppUpdate) {
        self.init(name: update.app.name, path: update.app.url.path, currentVersion: update.app.version, newVersion: update.newVersion)
    }
}

/// What the main app last found. A nil value means that check has never run.
public struct SharedStatus: Equatable, Sendable {
    public var protectionDate: Date?, protectionFindings: Int?
    public var cleanupDate: Date?, cleanupBytes: Int64?
    public var updatesDate: Date?, updates: [UpdateSummary]
    public var deep: DeepLast?
    public init(protectionDate: Date? = nil, protectionFindings: Int? = nil, cleanupDate: Date? = nil, cleanupBytes: Int64? = nil,
                updatesDate: Date? = nil, updates: [UpdateSummary] = [], deep: DeepLast? = nil) {
        self.protectionDate = protectionDate; self.protectionFindings = protectionFindings
        self.cleanupDate = cleanupDate; self.cleanupBytes = cleanupBytes; self.updatesDate = updatesDate; self.updates = updates; self.deep = deep
    }
    public init(defaults: UserDefaults) {
        protectionDate = defaults.object(forKey: MenuKeys.protectionLastScan) as? Date
        protectionFindings = defaults.object(forKey: MenuKeys.protectionFindings) as? Int
        cleanupDate = defaults.object(forKey: MenuKeys.cleanupLastScan) as? Date
        cleanupBytes = (defaults.object(forKey: MenuKeys.cleanupBytes) as? NSNumber)?.int64Value
        updatesDate = defaults.object(forKey: MenuKeys.updatesLastCheck) as? Date
        updates = defaults.data(forKey: MenuKeys.updatesList).flatMap { try? JSONDecoder().decode([UpdateSummary].self, from: $0) } ?? []
        deep = DeepLast.read(defaults)
    }

    // The main app calls these after a scan.
    public static func recordProtection(findings: Int, at date: Date = Date(), in defaults: UserDefaults = MenuKeys.defaults) {
        defaults.set(date, forKey: MenuKeys.protectionLastScan)
        defaults.set(findings, forKey: MenuKeys.protectionFindings)
    }
    public static func recordCleanup(bytes: Int64, at date: Date = Date(), in defaults: UserDefaults = MenuKeys.defaults) {
        defaults.set(date, forKey: MenuKeys.cleanupLastScan)
        defaults.set(NSNumber(value: bytes), forKey: MenuKeys.cleanupBytes)
    }
    public static func recordUpdates(_ updates: [UpdateSummary], at date: Date = Date(), in defaults: UserDefaults = MenuKeys.defaults) {
        defaults.set(date, forKey: MenuKeys.updatesLastCheck)
        defaults.set(try? JSONEncoder().encode(updates), forKey: MenuKeys.updatesList)
    }
}

public enum MenuBarValue: String, CaseIterable, Codable, Sendable, Identifiable {
    case none, cpu, memory, network, battery
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: "Icon only"
        case .cpu: "CPU"
        case .memory: "Memory"
        case .network: "Network"
        case .battery: "Battery"
        }
    }
}

public enum MenuLook: String, CaseIterable, Sendable { case system, deep, light }

public struct MenuPreferences: Equatable, Sendable {
    public static let refreshChoices: [Double] = [1, 2, 5]

    public var barValue: MenuBarValue = .cpu
    public private(set) var tileOrder: [TileKind] = TileKind.allCases
    public var hiddenTiles: Set<TileKind> = Set(MenuTileUpgrade.hiddenByDefault.compactMap(TileKind.init))
    public var refreshInterval: Double = 2
    public var disabledAlerts: Set<AlertType> = []
    public var notifications = false
    public var look: MenuLook = .system

    public init() {}
    public init(defaults: UserDefaults) {
        if let v = defaults.string(forKey: MenuKeys.menuBarValue).flatMap(MenuBarValue.init) { barValue = v }
        setTileOrder((defaults.stringArray(forKey: MenuKeys.tileOrder) ?? []).compactMap(TileKind.init))
        if let h = defaults.stringArray(forKey: MenuKeys.hiddenTiles) { hiddenTiles = Set(h.compactMap(TileKind.init)) }
        let r = defaults.double(forKey: MenuKeys.refreshInterval)
        if r > 0 { refreshInterval = min(max(r, 1), 30) }
        disabledAlerts = Set((defaults.stringArray(forKey: MenuKeys.disabledAlerts) ?? []).compactMap(AlertType.init))
        notifications = defaults.bool(forKey: MenuKeys.notifications)
        if let l = defaults.string(forKey: MenuKeys.look).flatMap(MenuLook.init) { look = l }
    }
    public func save(to defaults: UserDefaults) {
        defaults.set(barValue.rawValue, forKey: MenuKeys.menuBarValue)
        defaults.set(tileOrder.map(\.rawValue), forKey: MenuKeys.tileOrder)
        defaults.set(hiddenTiles.map(\.rawValue).sorted(), forKey: MenuKeys.hiddenTiles)
        defaults.set(refreshInterval, forKey: MenuKeys.refreshInterval)
        defaults.set(disabledAlerts.map(\.rawValue).sorted(), forKey: MenuKeys.disabledAlerts)
        defaults.set(notifications, forKey: MenuKeys.notifications)
        defaults.set(look.rawValue, forKey: MenuKeys.look)
    }

    /// Drops repeats and appends tiles missing from the list, so a new tile is never lost.
    public mutating func setTileOrder(_ order: [TileKind]) {
        var seen = Set<TileKind>()
        tileOrder = (order + TileKind.allCases).filter { seen.insert($0).inserted }
    }
    public mutating func moveTile(_ kind: TileKind, by offset: Int) {
        guard let i = tileOrder.firstIndex(of: kind) else { return }
        let j = min(max(i + offset, 0), tileOrder.count - 1)
        tileOrder.remove(at: i); tileOrder.insert(kind, at: j)
    }

    /// Seconds between updates. The panel is closed almost always, so that case is slow to save energy.
    public func interval(panelOpen: Bool) -> Double {
        if panelOpen { return refreshInterval }
        return barValue == .none ? 20 : max(5, refreshInterval)
    }
}
