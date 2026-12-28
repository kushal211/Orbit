import OrbitCore
import Foundation
import MenuUI

/// Sample readings for screenshots and tests. It never touches the system.
public final class FixtureMonitor: SystemMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var _quits: [(pid: Int32, force: Bool)] = [], _intervals: [TimeInterval] = [], _ejected: [URL] = []
    public var quits: [(pid: Int32, force: Bool)] { lock.withLock { _quits } }
    public var intervals: [TimeInterval] { lock.withLock { _intervals } }
    public var ejected: [URL] { lock.withLock { _ejected } }
    public let quitSucceeds: Bool, snapshot: SystemSnapshot
    public init(snapshot: SystemSnapshot = Fixture.snapshot(), quitSucceeds: Bool = true) { self.snapshot = snapshot; self.quitSucceeds = quitSucceeds }

    public func snapshots(every interval: TimeInterval) -> AsyncStream<SystemSnapshot> {
        lock.withLock { _intervals.append(interval) }
        let s = snapshot
        return AsyncStream { c in
            let t = Task { while !Task.isCancelled { c.yield(s); try? await Task.sleep(for: .seconds(interval)) } }
            c.onTermination = { _ in t.cancel() }
        }
    }
    public func quit(pid: Int32, force: Bool) async -> Bool { lock.withLock { _quits.append((pid, force)) }; return quitSucceeds }
    public func eject(_ volume: URL) async throws { lock.withLock { _ejected.append(volume) } }
    public func speedTest() async throws -> SpeedTestResult { SpeedTestResult(downloadMbps: 412, uploadMbps: 38.4, latencyMs: 14) }
}

public enum Fixture {
    static func app(_ name: String, _ path: String, _ pid: Int32, cpu: Double, mb: Double) -> ProcessUsage {
        ProcessUsage(pid: pid, name: name, cpuPercent: cpu, memoryBytes: Int64(mb * 1_048_576), bundleURL: path.isEmpty ? nil : URL(fileURLWithPath: path))
    }
    // Process numbers far above the system limit, so they can never match a real process.
    static let notes = app("Notes", "/System/Applications/Notes.app", 9_000_001, cpu: 4.2, mb: 640)
    public static let music = app("Music", "/System/Applications/Music.app", 9_000_002, cpu: 11, mb: 1130)
    static let safari = app("Safari", "/Applications/Safari.app", 9_000_003, cpu: 38.4, mb: 4300)
    static let mail = app("Mail", "/System/Applications/Mail.app", 9_000_004, cpu: 2.6, mb: 890)
    static let photos = app("Photos", "/System/Applications/Photos.app", 9_000_005, cpu: 21.7, mb: 2870)
    static let server = app("WindowServer", "", 9_000_006, cpu: 8.3, mb: 720)

    public static let headphones = ConnectedDevice(id: "hp", name: "Headphones", kind: .headphones, batteryPercent: 18)
    static let gb: Int64 = 1_000_000_000
    public static let startup = VolumeInfo(url: URL(fileURLWithPath: "/"), name: "Macintosh HD", totalBytes: 494 * gb, freeBytes: 232 * gb, isInternal: true, isEjectable: false)
    static let backup = VolumeInfo(url: URL(fileURLWithPath: "/Volumes/Backup"), name: "Backup SSD", totalBytes: 1000 * gb, freeBytes: 318 * gb, isInternal: false, isEjectable: true)

    public static let notResponding = SystemAlert(id: "nr", kind: .appNotResponding(music), title: "Music is not responding", message: "It has not answered for 40 seconds.")
    public static let lowBattery = SystemAlert(id: "lb", kind: .lowDeviceBattery(headphones), title: "Headphones battery is low", message: "18% left.")
    public static let lowDisk = SystemAlert(id: "ld", kind: .lowDisk(startup), title: "Startup disk is almost full", message: "9 GB free of 494 GB.")
    public static let memory = SystemAlert(id: "hm", kind: .highMemory, title: "Memory is running low", message: "Your Mac may slow down.")

    public static func snapshot(date: Date = Date(), cpu: Double = 24, down: Double = 3_800_000, up: Double = 780_000, memoryGB: Double = 12.6, alerts: [SystemAlert] = []) -> SystemSnapshot {
        SystemSnapshot(date: date, cpuPercent: cpu, cpuPerCore: [62, 48, 35, 27, 18, 31, 14, 9, 22, 6, 4], memoryUsed: Int64(memoryGB * 1_073_741_824), memoryTotal: 18 * 1_073_741_824,
                       swapUsed: 734 * 1_048_576, battery: BatteryInfo(percent: 82, isCharging: false, isPluggedIn: false, minutesLeft: 250, healthPercent: 94, cycles: 212, temperatureC: 31),
                       volumes: [startup, backup], downloadRate: down, uploadRate: up, networkName: "Home",
                       devices: [headphones, ConnectedDevice(id: "m", name: "Magic Mouse", kind: .mouse, batteryPercent: 64), ConnectedDevice(id: "k", name: "Magic Keyboard", kind: .keyboard, batteryPercent: 91),
                                 ConnectedDevice(id: "d", name: "Backup SSD", kind: .drive, volumeURL: backup.url)],
                       topCPU: [safari, photos, music, server, notes], topMemory: [safari, photos, music, mail, server], alerts: alerts)
    }

    /// Five minutes of plausible readings ending now.
    public static func history(until end: Date = Date(), alerts: [SystemAlert] = []) -> [SystemSnapshot] {
        (0...100).map { i in
            let t = Double(i), burst = exp(-pow((t - 62) / 7, 2)) * 34, late = exp(-pow((t - 91) / 4, 2)) * 15
            let cpu = 17 + 5 * sin(t / 5.3) + 3 * sin(t / 1.9) + burst + late
            let down = max(20_000, (1.1 + 0.8 * sin(t / 6) + 0.5 * sin(t / 2.3)) * 1_000_000 + 5_200_000 * exp(-pow((t - 45) / 8, 2)) + 2_900_000 * exp(-pow((t - 97) / 9, 2)))
            return snapshot(date: end.addingTimeInterval((t - 100) * 3), cpu: cpu, down: down, up: max(8_000, (0.45 + 0.3 * cos(t / 4)) * 1_000_000), memoryGB: 11.4 + t / 100 + 0.35 * sin(t / 9), alerts: alerts)
        }
    }

    public static func recordStatus(in defaults: UserDefaults, now: Date = Date()) {
        SharedStatus.recordProtection(findings: 0, at: now, in: defaults)
        DeepLast(date: now, verdict: .clean, problems: 0, warnings: 2).write(defaults)
        SharedStatus.recordCleanup(bytes: 12_400_000_000, at: now.addingTimeInterval(-86_400), in: defaults)
        SharedStatus.recordUpdates([
            UpdateSummary(name: "Safari", path: "/Applications/Safari.app", currentVersion: "27.2", newVersion: "27.3"),
            UpdateSummary(name: "Podcasts", path: "/System/Applications/Podcasts.app", currentVersion: "4.1", newVersion: "4.2"),
            UpdateSummary(name: "Maps", path: "/System/Applications/Maps.app", currentVersion: "3.0", newVersion: "3.1.2"),
        ], at: now, in: defaults)
    }
}
