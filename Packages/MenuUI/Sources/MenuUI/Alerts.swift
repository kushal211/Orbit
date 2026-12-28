import OrbitCore
import Foundation

public enum AlertType: String, CaseIterable, Codable, Sendable, Identifiable {
    case lowDisk, highMemory, appNotResponding, lowDeviceBattery, appMovedToTrash
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .lowDisk: "Low disk space"
        case .highMemory: "High memory use"
        case .appNotResponding: "App not responding"
        case .lowDeviceBattery: "Low device battery"
        case .appMovedToTrash: "App moved to Trash"
        }
    }
    public var symbol: String {
        switch self {
        case .lowDisk: "internaldrive"
        case .highMemory: "memorychip"
        case .appNotResponding: "exclamationmark.triangle"
        case .lowDeviceBattery: "battery.25percent"
        case .appMovedToTrash: "trash"
        }
    }
}

public extension SystemAlert {
    var type: AlertType {
        switch kind {
        case .lowDisk: .lowDisk
        case .highMemory: .highMemory
        case .appNotResponding: .appNotResponding
        case .lowDeviceBattery: .lowDeviceBattery
        case .appMovedToTrash: .appMovedToTrash
        }
    }
    /// Stays the same for the same disk, app or device, so an ignore choice survives a relaunch or a new process number.
    var ignoreKey: String {
        switch kind {
        case .lowDisk(let v): "lowDisk:" + v.url.path
        case .highMemory: "highMemory"
        case .appNotResponding(let p): "appNotResponding:" + (p.bundleURL?.path ?? p.name)
        case .lowDeviceBattery(let d): "lowDeviceBattery:" + d.id
        case .appMovedToTrash(let u): "appMovedToTrash:" + u.lastPathComponent
        }
    }
}

public enum IgnorePeriod: CaseIterable, Sendable {
    case day, week, always
    public var title: String {
        switch self {
        case .day: "For a day"
        case .week: "For a week"
        case .always: "Always"
        }
    }
    func end(from now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .day: calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
        case .week: calendar.date(byAdding: .day, value: 7, to: now) ?? now.addingTimeInterval(604_800)
        case .always: nil
        }
    }
}

public struct AlertIgnores: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: String { key }
        public let key: String, title: String
        /// Nil means always.
        public let until: Date?
    }
    public private(set) var entries: [Entry] = []

    public init() {}
    public init(defaults: UserDefaults) {
        self = defaults.data(forKey: MenuKeys.ignoredAlerts).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }
    public func save(to defaults: UserDefaults) { defaults.set(try? JSONEncoder().encode(self), forKey: MenuKeys.ignoredAlerts) }

    public mutating func ignore(_ alert: SystemAlert, _ period: IgnorePeriod, now: Date = Date()) {
        prune(now: now)
        entries.removeAll { $0.key == alert.ignoreKey }
        entries.append(Entry(key: alert.ignoreKey, title: alert.title, until: period.end(from: now)))
    }
    public mutating func stopIgnoring(_ key: String) { entries.removeAll { $0.key == key } }
    public mutating func prune(now: Date = Date()) { entries.removeAll { $0.until.map { $0 <= now } ?? false } }
    public func isIgnored(_ alert: SystemAlert, now: Date = Date()) -> Bool {
        entries.contains { $0.key == alert.ignoreKey && ($0.until.map { $0 > now } ?? true) }
    }

    /// Alerts to show: the type is on, it is not ignored, and each subject appears once.
    public func visible(_ alerts: [SystemAlert], disabled: Set<AlertType>, now: Date = Date()) -> [SystemAlert] {
        var seen = Set<String>()
        return alerts.filter { !disabled.contains($0.type) && !isIgnored($0, now: now) && seen.insert($0.ignoreKey).inserted }
    }
}

/// Decides which alerts deserve a notification: once when they appear, then again only after an hour.
struct NotificationGate {
    static let cooldown: TimeInterval = 3600
    private var current: Set<String> = []
    private var lastPosted: [String: Date] = [:]
    mutating func fresh(_ alerts: [SystemAlert], now: Date) -> [SystemAlert] {
        let new = alerts.filter { a in
            !current.contains(a.ignoreKey) && (lastPosted[a.ignoreKey].map { now.timeIntervalSince($0) >= Self.cooldown } ?? true)
        }
        current = Set(alerts.map(\.ignoreKey))
        for a in new { lastPosted[a.ignoreKey] = now }
        lastPosted = lastPosted.filter { now.timeIntervalSince($0.value) < Self.cooldown }
        return new
    }
}
