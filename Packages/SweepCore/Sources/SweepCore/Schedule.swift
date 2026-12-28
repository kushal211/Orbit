import Foundation

public enum ScheduleFrequency: String, Codable, CaseIterable, Sendable {
    case hourly, daily, weekly, monthly
}

/// When the scheduled scan runs. Hourly uses `minute`; daily `hour:minute`; weekly
/// `weekday` + time; monthly `day` (1–28) + time.
public struct ScheduleConfig: Equatable, Codable, Sendable {
    public var enabled: Bool
    public var frequency: ScheduleFrequency
    public var minute: Int
    public var hour: Int
    /// 0 = Sunday … 6 = Saturday (launchd's numbering).
    public var weekday: Int
    /// Day of month, 1–28.
    public var day: Int

    public init(
        enabled: Bool = false, frequency: ScheduleFrequency = .daily,
        minute: Int = 30, hour: Int = 11, weekday: Int = 1, day: Int = 1
    ) {
        self.enabled = enabled
        self.frequency = frequency
        self.minute = minute
        self.hour = hour
        self.weekday = weekday
        self.day = day
    }

    /// The same config with every field forced into its valid range.
    public var normalized: ScheduleConfig {
        var copy = self
        copy.minute = min(max(minute, 0), 59)
        copy.hour = min(max(hour, 0), 23)
        copy.weekday = ((weekday % 7) + 7) % 7
        copy.day = min(max(day, 1), 28)
        return copy
    }

    /// The first run strictly after `after`, or `nil` when the schedule is off.
    public func nextRun(after: Date, calendar: Calendar = .current) -> Date? {
        guard enabled else { return nil }
        let config = normalized
        var components = DateComponents()
        components.second = 0
        components.minute = config.minute
        switch config.frequency {
        case .hourly:
            break
        case .daily:
            components.hour = config.hour
        case .weekly:
            components.hour = config.hour
            components.weekday = config.weekday + 1   // Calendar: 1 = Sunday
        case .monthly:
            components.hour = config.hour
            components.day = config.day
        }
        return calendar.nextDate(after: after, matching: components, matchingPolicy: .nextTime)
    }
}

public enum ScheduleError: Error, Equatable, LocalizedError {
    /// `launchctl <command>` exited non-zero.
    case launchctlFailed(command: String, exitCode: Int32)

    public var errorDescription: String? {
        switch self {
        case .launchctlFailed(let command, let exitCode):
            return "launchctl \(command) failed (exit code \(exitCode))"
        }
    }
}

/// Reads and writes the schedule LaunchAgent. The directory and the `launchctl` call are
/// injected so tests (and `SWEEP_SANDBOX=1`) never touch the real agent.
public struct LaunchAgentManager {
    public static let label = "com.kushal.sweep.schedule"
    /// The agent the app installed while it was called ScanMe. `adoptLegacyAgent()` moves
    /// its schedule to `label`.
    public static let legacyLabel = "com.kushal.scanme-daily"
    public static let scheduledScanURL = "sweep://scheduled-scan"
    /// The arguments without a named app: LaunchServices picks whichever app claims the
    /// `sweep` scheme. Kept for reference; the app always passes its own path.
    public static let programArguments = ["/usr/bin/open", "-g", scheduledScanURL]
    static let legacyWrapperName = "daily-scan-notify.sh"

    /// What the agent runs. With an app path the URL is handed to exactly that app
    /// (`open -g -a <app> sweep://scheduled-scan`), running or not, so another copy of
    /// Sweep on this Mac (an old build, a backup) can never take the scheduled scan.
    public static func programArguments(appPath: String?) -> [String] {
        guard let appPath, !appPath.isEmpty else { return programArguments }
        return ["/usr/bin/open", "-g", "-a", appPath, scheduledScanURL]
    }

    public let directory: URL
    /// The job label, which is also the plist's file name. Always the default outside tests.
    public let label: String
    /// The `.app` the scheduled scan must start; `nil` leaves the choice to LaunchServices.
    public let appPath: String?
    private let launchctl: ([String]) throws -> Int32
    /// Pause between `bootstrap` retries (launchd can still be tearing the old job down).
    var retryDelay: TimeInterval = 0.3

    public init(
        directory: URL, appPath: String? = nil, label: String = LaunchAgentManager.label,
        launchctl: @escaping ([String]) throws -> Int32
    ) {
        self.directory = directory
        self.label = label
        self.appPath = appPath
        self.launchctl = launchctl
    }

    public var programArguments: [String] { Self.programArguments(appPath: appPath) }

    public var plistURL: URL { directory.appendingPathComponent("\(label).plist") }

    /// `~/Library/LaunchAgents`.
    public static var userLaunchAgentsDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    /// Runs the real `/bin/launchctl` and returns its exit status. Pass to `init` in the app.
    public static func systemLaunchctl(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// launchd cannot run things inside these folders without a privacy prompt it never
    /// shows, so v1.1 refused to schedule a script that lives there.
    public static func isInProtectedFolder(_ url: URL, home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> Bool {
        let path = url.standardizedFileURL.path
        return ["Desktop", "Documents", "Downloads"].contains { folder in
            path.hasPrefix(home.standardizedFileURL.appendingPathComponent(folder).path + "/")
        }
    }

    // MARK: Plist

    public func plistData(for config: ScheduleConfig) throws -> Data {
        let config = config.normalized
        var interval: [String: Int] = ["Minute": config.minute]
        switch config.frequency {
        case .hourly:
            break
        case .daily:
            interval["Hour"] = config.hour
        case .weekly:
            interval["Hour"] = config.hour
            interval["Weekday"] = config.weekday
        case .monthly:
            interval["Hour"] = config.hour
            interval["Day"] = config.day
        }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": programArguments,
            "RunAtLoad": false,
            "StartCalendarInterval": interval,
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    private func installedPlist() -> [String: Any]? {
        guard let data = try? Data(contentsOf: plistURL) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    /// The schedule in the installed plist; `enabled == false` if there is none.
    public func current() -> ScheduleConfig {
        var config = ScheduleConfig()
        guard let plist = installedPlist() else { return config }

        var interval = plist["StartCalendarInterval"] as? [String: Any]
        if interval == nil, let list = plist["StartCalendarInterval"] as? [[String: Any]] {
            interval = list.first
        }
        guard let interval else { return config }

        func int(_ key: String) -> Int? { (interval[key] as? NSNumber)?.intValue }
        config.enabled = (plist["Disabled"] as? Bool) != true
        if let minute = int("Minute") { config.minute = minute } else { config.minute = 0 }
        if let hour = int("Hour") { config.hour = hour }
        if let day = int("Day") {
            config.frequency = .monthly
            config.day = day
        } else if let weekday = int("Weekday") {
            config.frequency = .weekly
            config.weekday = weekday
        } else if int("Hour") != nil {
            config.frequency = .daily
        } else {
            config.frequency = .hourly
        }
        return config.normalized
    }

    /// The installed plist still runs v1.1's `daily-scan-notify.sh` (an unprivileged scan).
    public func usesLegacyWrapper() -> Bool {
        guard let arguments = installedPlist()?["ProgramArguments"] as? [String] else { return false }
        return arguments.contains { $0.contains(Self.legacyWrapperName) }
    }

    /// An installed, enabled schedule that would not start this app's root scan: it still
    /// calls the old wrapper, or it names another copy of the app (or none).
    public func needsUpdate() -> Bool {
        guard let plist = installedPlist(), current().enabled else { return false }
        guard let arguments = plist["ProgramArguments"] as? [String] else { return true }
        return arguments != programArguments
    }

    // MARK: Apply

    /// Enabled: writes the plist, then `bootout` (result ignored: the job may not be
    /// loaded) and `bootstrap`. Disabled: `bootout` and removes the plist.
    public func apply(_ config: ScheduleConfig) throws {
        let fm = FileManager.default
        let domain = "gui/\(getuid())"
        let target = "\(domain)/\(label)"

        guard config.enabled else {
            _ = try launchctl(["bootout", target])
            if fm.fileExists(atPath: plistURL.path) {
                try fm.removeItem(at: plistURL)
            }
            return
        }

        let data = try plistData(for: config)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: plistURL, options: .atomic)

        _ = try launchctl(["bootout", target])
        var status = try launchctl(["bootstrap", domain, plistURL.path])
        var attempts = 1
        while status != 0, attempts < 4 {
            Thread.sleep(forTimeInterval: retryDelay)
            status = try launchctl(["bootstrap", domain, plistURL.path])
            attempts += 1
        }
        guard status == 0 else {
            throw ScheduleError.launchctlFailed(command: "bootstrap", exitCode: status)
        }
    }

    // MARK: Migration

    /// Moves a schedule left by ScanMe (`legacyLabel`) to this agent: the same timing under
    /// Sweep's label, starting this app. The old job is then unloaded and its plist removed,
    /// so the scan runs once, from Sweep. When Sweep already has its own plist that one wins
    /// and the old job is only removed. Returns `false` when there was nothing to move.
    @discardableResult
    public func adoptLegacyAgent() throws -> Bool {
        guard label != Self.legacyLabel else { return false }
        let legacy = LaunchAgentManager(directory: directory, appPath: appPath, label: Self.legacyLabel, launchctl: launchctl)
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacy.plistURL.path) else { return false }
        if !fm.fileExists(atPath: plistURL.path) {
            let config = legacy.current()
            // Install the new job first: if that fails the old one is left running.
            if config.enabled { try apply(config) }
        }
        try legacy.apply(ScheduleConfig(enabled: false))
        return true
    }
}
