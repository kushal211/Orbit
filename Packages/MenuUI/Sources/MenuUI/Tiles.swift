import OrbitCore
import Foundation

public enum TileKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case protection, deepScan, storage, memory, battery, cpu, network, devices, updates
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .protection: "Protection"
        case .deepScan: "Deep scan"
        case .storage: "Storage"
        case .memory: "Memory"
        case .battery: "Battery"
        case .cpu: "CPU"
        case .network: "Network"
        case .devices: "Devices"
        case .updates: "Updates"
        }
    }
    public var symbol: String {
        switch self {
        case .protection: "checkmark.shield"
        case .deepScan: "shield.lefthalf.filled"
        case .storage: "internaldrive"
        case .memory: "memorychip"
        case .battery: "battery.75percent"
        case .cpu: "cpu"
        case .network: "wifi"
        case .devices: "headphones"
        case .updates: "arrow.down.app"
        }
    }
    /// Section of the main app with more on the same subject, if there is one.
    public var section: SectionID? {
        switch self {
        case .protection, .deepScan: .protection
        case .storage: .cleanup
        case .memory, .cpu: .performance
        case .updates: .applications
        case .battery, .network, .devices: nil
        }
    }
}

public struct TileContent: Equatable, Sendable {
    public enum Mood: Sendable { case normal, good, attention, unknown }
    public var value: String, detail: String
    /// 0...1 for tiles with a ring.
    public var gauge: Double?
    public var mood: Mood

    public static func make(_ kind: TileKind, snapshot: SystemSnapshot?, status: SharedStatus, now: Date = Date(), calendar: Calendar = .current) -> TileContent {
        switch kind {
        case .protection:
            // Problems from the deep scan come first; its other results do not replace the quick check.
            if let d = status.deep, d.verdict == .problems {
                return .init(value: d.problems > 0 ? MenuFormat.count(d.problems, "problem", "problems") : "Problems found", detail: "Deep scan, " + lowercasedFirst(MenuFormat.day(d.date, now: now, calendar: calendar)), mood: .attention)
            }
            guard let date = status.protectionDate, let n = status.protectionFindings else {
                return .init(value: "Not checked", detail: "Run a first check", mood: .unknown)
            }
            let when = "Checked " + lowercasedFirst(MenuFormat.day(date, now: now, calendar: calendar))
            return n == 0 ? .init(value: "No known threats", detail: when, mood: .good) : .init(value: "\(n) to review", detail: when, mood: .attention)
        case .deepScan:
            guard let d = status.deep else { return .init(value: "Not scanned", detail: "Run a first scan", mood: .unknown) }
            let day = lowercasedFirst(MenuFormat.day(d.date, now: now, calendar: calendar)), w = d.warnings ?? 0
            let limits = d.scope.map { "Only in \(($0 as NSString).lastPathComponent), " } ?? (d.verdict == .incomplete ? "Some checks skipped, " : w > 0 ? MenuFormat.count(w, "warning", "warnings") + ", " : "Scanned ")
            return switch d.verdict {
            case .problems: .init(value: d.problems > 0 ? MenuFormat.count(d.problems, "problem", "problems") : "Problems found", detail: "Scanned " + day, mood: .attention)
            case .clean: .init(value: "Nothing detected", detail: limits + day, mood: .good)
            case .incomplete: .init(value: "Nothing detected", detail: limits + day, mood: .normal)
            case .unknown, .preview, .stopped: .init(value: "No result", detail: "Scanned " + day, mood: .unknown)
            }
        case .updates:
            guard status.updatesDate != nil else { return .init(value: "Not checked", detail: "Look for updates", mood: .unknown) }
            let n = status.updates.count
            return n == 0 ? .init(value: "Up to date", detail: "Nothing to install", mood: .good)
                : .init(value: MenuFormat.count(n, "app", "apps"), detail: "Ready to update", mood: .normal)
        default: break
        }
        guard let s = snapshot else { return .init(value: "–", detail: "Reading", mood: .unknown) }
        switch kind {
        case .storage:
            guard let v = s.startupVolume, v.totalBytes > 0 else { return .init(value: "–", detail: "Not available", mood: .unknown) }
            let used = v.usedFraction
            return .init(value: ByteText.string(v.freeBytes), detail: "free of \(ByteText.string(v.totalBytes))", gauge: used, mood: used > 0.9 ? .attention : .normal)
        case .memory:
            guard s.memoryTotal > 0 else { return .init(value: "–", detail: "Not available", mood: .unknown) }
            return .init(value: MenuFormat.memoryShort(s.memoryUsed), detail: "used of \(MenuFormat.memoryShort(s.memoryTotal))",
                         gauge: Double(s.memoryUsed) / Double(s.memoryTotal), mood: s.memoryPressure == .normal ? .normal : .attention)
        case .battery:
            guard let b = s.battery else { return .init(value: "–", detail: "Not available", mood: .unknown) }
            return .init(value: "\(b.percent)%", detail: b.stateText, gauge: Double(b.percent) / 100, mood: b.percent <= 20 && !b.isPluggedIn ? .attention : .normal)
        case .cpu:
            return .init(value: MenuFormat.percent(s.cpuPercent), detail: s.topCPU.first.map { "Busiest: \($0.name)" } ?? "In use now", mood: s.cpuPercent > 90 ? .attention : .normal)
        case .network:
            return .init(value: MenuFormat.rate(s.downloadRate), detail: MenuFormat.rate(s.uploadRate) + " up", mood: .normal)
        case .devices:
            let n = s.devices.count
            guard n > 0 else { return .init(value: "None", detail: "Nothing connected", mood: .normal) }
            if let low = s.devices.filter({ ($0.batteryPercent ?? 100) <= 20 }).min(by: { $0.batteryPercent! < $1.batteryPercent! }) {
                return .init(value: "\(n) connected", detail: "\(low.name) \(low.batteryPercent!)%", mood: .attention)
            }
            let lowest = s.devices.compactMap(\.batteryPercent).min()
            return .init(value: "\(n) connected", detail: n == 1 ? s.devices[0].name : lowest.map { "Lowest battery \($0)%" } ?? "", mood: .normal)
        case .protection, .deepScan, .updates: return .init(value: "–", detail: "", mood: .unknown)
        }
    }
    static func running(_ phase: MenuDeepScan.Phase) -> TileContent {
        switch phase {
        case .idle, .password: .init(value: "Waiting", detail: "For your password", mood: .normal)
        case .running(let p): .init(value: "\(Int(p.fraction * 100))%", detail: p.total > 0 ? "\(p.done) of \(p.total) checks" : p.step, gauge: p.fraction, mood: .normal)
        case .stopping: .init(value: "Stopping", detail: "Ends in a moment", mood: .normal)
        }
    }
    private static func lowercasedFirst(_ s: String) -> String {
        s.hasPrefix("Today") || s.hasPrefix("Yesterday") ? s.lowercased() : s
    }
}

public enum TileLayout {
    /// Tiles to show, in order. Battery only appears on a Mac that has one.
    public static func visible(_ prefs: MenuPreferences, hasBattery: Bool) -> [TileKind] {
        prefs.tileOrder.filter { !prefs.hiddenTiles.contains($0) && ($0 != .battery || hasBattery) }
    }
    /// Rows of two. With an odd count the last tile takes the full width.
    public static func rows(_ tiles: [TileKind]) -> [[TileKind]] {
        stride(from: 0, to: tiles.count, by: 2).map { Array(tiles[$0..<min($0 + 2, tiles.count)]) }
    }
}

public extension SystemSnapshot {
    var startupVolume: VolumeInfo? { volumes.first { $0.url.path == "/" } ?? volumes.first(where: \.isInternal) }
}
public extension VolumeInfo {
    var usedFraction: Double { totalBytes > 0 ? min(max(Double(totalBytes - freeBytes) / Double(totalBytes), 0), 1) : 0 }
}
public extension BatteryInfo {
    var stateText: String {
        if isCharging { return "Charging" }
        if isPluggedIn { return percent >= 100 ? "Fully charged" : "Plugged in" }
        return minutesLeft.map { MenuFormat.duration(minutes: $0) + " left" } ?? "On battery"
    }
}
public extension ProcessUsage {
    /// Only real apps can be quit from the panel. System services and Orbit itself are shown without a button.
    var canQuit: Bool {
        guard pid > 1, pid != getpid(), let path = bundleURL?.standardizedFileURL.path, path.hasSuffix(".app") else { return false }
        if path.hasSuffix("/Orbit.app") || path.hasSuffix("/OrbitMenu.app") { return false }
        // Safari runs from a sealed system volume, such as /System/Cryptexes/App/System/Applications/Safari.app.
        return !["/System/", "/usr/", "/Library/Apple/"].contains(where: path.hasPrefix) || path.contains("/System/Applications/")
    }
}
public extension ConnectedDevice {
    var symbol: String {
        switch kind {
        case .headphones: "headphones"
        case .mouse: "magicmouse"
        case .keyboard: "keyboard"
        case .trackpad: "rectangle.and.hand.point.up.left"
        case .phone: "iphone"
        case .drive: "externaldrive"
        case .other: "dot.radiowaves.left.and.right"
        }
    }
}
