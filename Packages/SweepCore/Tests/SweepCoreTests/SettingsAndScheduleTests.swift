import XCTest
@testable import SweepCore

final class AppSettingsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suiteName = "sweep-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDefaults() {
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.scriptPath, AppSettings.defaultScriptPath)
        XCTAssertEqual(settings.scopePath, "")
        XCTAssertNil(settings.effectiveScope)
        XCTAssertFalse(settings.menuBarOnly)
        XCTAssertEqual(settings.theme, "aurora")
        XCTAssertTrue(settings.notificationsEnabled)
    }

    func testRoundTrip() {
        let settings = AppSettings(defaults: defaults)
        settings.scriptPath = "/opt/scan me/scan.sh"
        settings.scopePath = "/Users/sam/Projects"
        settings.menuBarOnly = true
        settings.theme = "midnight"
        settings.notificationsEnabled = false

        let again = AppSettings(defaults: defaults)
        XCTAssertEqual(again.scriptPath, "/opt/scan me/scan.sh")
        XCTAssertEqual(again.scopePath, "/Users/sam/Projects")
        XCTAssertEqual(again.effectiveScope, "/Users/sam/Projects")
        XCTAssertTrue(again.menuBarOnly)
        XCTAssertEqual(again.theme, "midnight")
        XCTAssertFalse(again.notificationsEnabled)
        // The v1.1 key names are what is stored.
        XCTAssertEqual(defaults.string(forKey: "scriptPath"), "/opt/scan me/scan.sh")
        XCTAssertEqual(defaults.string(forKey: "scopePath"), "/Users/sam/Projects")
        XCTAssertEqual(defaults.bool(forKey: "menuBarOnly"), true)
    }

    func testLogDirectoryAndScriptExists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("scan.sh")

        let settings = AppSettings(defaults: defaults)
        settings.scriptPath = script.path
        XCTAssertEqual(settings.scriptURL?.path, script.standardizedFileURL.path)
        XCTAssertEqual(settings.logDirectory?.path, dir.standardizedFileURL.appendingPathComponent("log").path)
        XCTAssertFalse(settings.scriptExists)

        try "#!/bin/bash\n".write(to: script, atomically: true, encoding: .utf8)
        XCTAssertTrue(settings.scriptExists)

        settings.scriptPath = dir.path   // a folder is not a script
        XCTAssertFalse(settings.scriptExists)
    }
}

final class ScheduleTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-schedule-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private final class Recorder {
        var calls: [[String]] = []
        var statuses: [String: [Int32]] = [:]   // per sub-command, consumed in order
        func run(_ arguments: [String]) -> Int32 {
            calls.append(arguments)
            guard let command = arguments.first, var queue = statuses[command], !queue.isEmpty else { return 0 }
            let status = queue.removeFirst()
            statuses[command] = queue
            return status
        }
    }

    private func manager(_ recorder: Recorder = Recorder()) -> LaunchAgentManager {
        var manager = LaunchAgentManager(directory: dir) { recorder.run($0) }
        manager.retryDelay = 0
        return manager
    }

    private func plist(_ config: ScheduleConfig) throws -> [String: Any] {
        let data = try manager().plistData(for: config)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
    }

    func testPlistPerFrequency() throws {
        let base = ScheduleConfig(enabled: true, frequency: .hourly, minute: 5, hour: 9, weekday: 3, day: 14)
        var config = base

        var dict = try plist(config)
        XCTAssertEqual(dict["Label"] as? String, "com.kushal.sweep.schedule")
        XCTAssertEqual(dict["ProgramArguments"] as? [String], ["/usr/bin/open", "-g", "sweep://scheduled-scan"])
        XCTAssertEqual(dict["RunAtLoad"] as? Bool, false)
        XCTAssertEqual(dict["StartCalendarInterval"] as? [String: Int], ["Minute": 5])

        config.frequency = .daily
        dict = try plist(config)
        XCTAssertEqual(dict["StartCalendarInterval"] as? [String: Int], ["Hour": 9, "Minute": 5])

        config.frequency = .weekly
        dict = try plist(config)
        XCTAssertEqual(dict["StartCalendarInterval"] as? [String: Int], ["Weekday": 3, "Hour": 9, "Minute": 5])

        config.frequency = .monthly
        dict = try plist(config)
        XCTAssertEqual(dict["StartCalendarInterval"] as? [String: Int], ["Day": 14, "Hour": 9, "Minute": 5])
        XCTAssertEqual(dict["Label"] as? String, LaunchAgentManager.label)
        XCTAssertEqual(dict["ProgramArguments"] as? [String], ["/usr/bin/open", "-g", "sweep://scheduled-scan"])
    }

    func testPlistClampsOutOfRangeValues() throws {
        let dict = try plist(ScheduleConfig(enabled: true, frequency: .monthly, minute: 75, hour: 30, weekday: 9, day: 31))
        XCTAssertEqual(dict["StartCalendarInterval"] as? [String: Int], ["Day": 28, "Hour": 23, "Minute": 59])
    }

    func testRoundTripThroughCurrent() throws {
        let manager = manager()
        XCTAssertEqual(manager.current().enabled, false)
        XCTAssertFalse(manager.usesLegacyWrapper())

        let configs = [
            ScheduleConfig(enabled: true, frequency: .hourly, minute: 45),
            ScheduleConfig(enabled: true, frequency: .daily, minute: 0, hour: 0),
            ScheduleConfig(enabled: true, frequency: .weekly, minute: 10, hour: 22, weekday: 0),
            ScheduleConfig(enabled: true, frequency: .weekly, minute: 10, hour: 22, weekday: 6),
            ScheduleConfig(enabled: true, frequency: .monthly, minute: 59, hour: 23, day: 28),
        ]
        for config in configs {
            try manager.apply(config)
            let read = manager.current()
            XCTAssertTrue(read.enabled)
            XCTAssertEqual(read.frequency, config.frequency)
            XCTAssertEqual(read.minute, config.minute)
            switch config.frequency {
            case .hourly: break
            case .daily: XCTAssertEqual(read.hour, config.hour)
            case .weekly:
                XCTAssertEqual(read.hour, config.hour)
                XCTAssertEqual(read.weekday, config.weekday)
            case .monthly:
                XCTAssertEqual(read.hour, config.hour)
                XCTAssertEqual(read.day, config.day)
            }
            XCTAssertFalse(manager.usesLegacyWrapper())
        }
    }

    /// A copy of the plist v1.1 installed on the user's Mac.
    private static let realPlist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>Label</key>
    	<string>com.kushal.sweep.schedule</string>
    	<key>ProgramArguments</key>
    	<array>
    		<string>/bin/bash</string>
    		<string>/Users/sam/scripts/scan-me/daily-scan-notify.sh</string>
    	</array>
    	<key>RunAtLoad</key>
    	<false/>
    	<key>StandardErrorPath</key>
    	<string>/Users/sam/scripts/scan-me/log/launchd.err.log</string>
    	<key>StandardOutPath</key>
    	<string>/Users/sam/scripts/scan-me/log/launchd.out.log</string>
    	<key>StartCalendarInterval</key>
    	<dict>
    		<key>Hour</key>
    		<integer>11</integer>
    		<key>Minute</key>
    		<integer>30</integer>
    	</dict>
    </dict>
    </plist>
    """

    func testCurrentReadsTheRealV1Plist() throws {
        let manager = manager()
        try Self.realPlist.write(to: manager.plistURL, atomically: true, encoding: .utf8)
        let config = manager.current()
        XCTAssertTrue(config.enabled)
        XCTAssertEqual(config.frequency, .daily)
        XCTAssertEqual(config.hour, 11)
        XCTAssertEqual(config.minute, 30)
        XCTAssertTrue(manager.usesLegacyWrapper())

        // Re-applying the same time rewrites it to the new form.
        try manager.apply(config)
        XCTAssertFalse(manager.usesLegacyWrapper())
        XCTAssertEqual(manager.current(), config)
    }

    // MARK: The scheduled scan starts one named app

    private func manager(appPath: String, _ recorder: Recorder = Recorder()) -> LaunchAgentManager {
        var manager = LaunchAgentManager(directory: dir, appPath: appPath) { recorder.run($0) }
        manager.retryDelay = 0
        return manager
    }

    func testProgramArgumentsNameTheApp() throws {
        let path = "/Applications/Scan Me's \"copy\".app"
        let manager = manager(appPath: path)
        let expected = ["/usr/bin/open", "-g", "-a", path, "sweep://scheduled-scan"]
        XCTAssertEqual(manager.programArguments, expected)
        try manager.apply(ScheduleConfig(enabled: true, frequency: .daily, minute: 30, hour: 11))
        let data = try Data(contentsOf: manager.plistURL)
        let dict = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(dict["ProgramArguments"] as? [String], expected, "the path is one argument, never a shell word")
        XCTAssertEqual(LaunchAgentManager.programArguments(appPath: nil), ["/usr/bin/open", "-g", "sweep://scheduled-scan"])
        XCTAssertEqual(LaunchAgentManager.programArguments(appPath: ""), ["/usr/bin/open", "-g", "sweep://scheduled-scan"])
    }

    func testNeedsUpdate() throws {
        let installed = manager(appPath: "/Applications/Sweep.app")
        XCTAssertFalse(installed.needsUpdate(), "nothing installed")

        // v1.1's wrapper.
        try Self.realPlist.write(to: installed.plistURL, atomically: true, encoding: .utf8)
        XCTAssertTrue(installed.needsUpdate())

        // Rewritten by this app: fine.
        let config = installed.current()
        try installed.apply(config)
        XCTAssertFalse(installed.needsUpdate())
        XCTAssertFalse(installed.usesLegacyWrapper())
        XCTAssertEqual(installed.current(), config)

        // The same plist seen from another copy of the app, and the URL-only form.
        XCTAssertTrue(manager(appPath: "/Users/sam/build/Sweep.app").needsUpdate())
        try manager().apply(config)
        XCTAssertTrue(installed.needsUpdate(), "open -g sweep://… lets LaunchServices pick any copy")

        // Off: nothing to update.
        try installed.apply(ScheduleConfig(enabled: false))
        XCTAssertFalse(installed.needsUpdate())
    }

    func testCurrentOnGarbageIsDisabled() throws {
        let manager = manager()
        try "not a plist".write(to: manager.plistURL, atomically: true, encoding: .utf8)
        XCTAssertFalse(manager.current().enabled)
        XCTAssertFalse(manager.usesLegacyWrapper())
    }

    func testApplyEnabledWritesFileThenBootoutThenBootstrap() throws {
        let recorder = Recorder()
        recorder.statuses["bootout"] = [3]   // "not loaded" must not be an error
        let manager = manager(recorder)
        try manager.apply(ScheduleConfig(enabled: true, frequency: .daily, minute: 30, hour: 11))

        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.plistURL.path))
        let uid = getuid()
        XCTAssertEqual(recorder.calls, [
            ["bootout", "gui/\(uid)/com.kushal.sweep.schedule"],
            ["bootstrap", "gui/\(uid)", manager.plistURL.path],
        ])
    }

    func testApplyDisabledRemovesFileAndBootsOut() throws {
        let recorder = Recorder()
        let manager = manager(recorder)
        try manager.apply(ScheduleConfig(enabled: true))
        recorder.calls = []

        try manager.apply(ScheduleConfig(enabled: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.plistURL.path))
        XCTAssertEqual(recorder.calls, [["bootout", "gui/\(getuid())/com.kushal.sweep.schedule"]])
        XCTAssertFalse(manager.current().enabled)

        // Disabling again with nothing installed is fine.
        try manager.apply(ScheduleConfig(enabled: false))
    }

    func testApplyReportsBootstrapFailureWithExitCode() throws {
        let recorder = Recorder()
        recorder.statuses["bootstrap"] = [5, 5, 5, 5]
        let manager = manager(recorder)
        XCTAssertThrowsError(try manager.apply(ScheduleConfig(enabled: true))) { error in
            XCTAssertEqual(error as? ScheduleError, .launchctlFailed(command: "bootstrap", exitCode: 5))
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, "launchctl bootstrap failed (exit code 5)")
        }
    }

    func testApplyRetriesBootstrapOnce() throws {
        let recorder = Recorder()
        recorder.statuses["bootstrap"] = [5]   // first attempt races the bootout, second works
        try manager(recorder).apply(ScheduleConfig(enabled: true))
        XCTAssertEqual(recorder.calls.filter { $0.first == "bootstrap" }.count, 2)
    }

    func testNextRun() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        let now = date(2026, 11, 21, 12, 0)   // a Saturday

        var config = ScheduleConfig(enabled: true, frequency: .hourly, minute: 15, hour: 11, weekday: 1, day: 5)
        XCTAssertEqual(config.nextRun(after: now, calendar: calendar), date(2026, 11, 21, 12, 15))
        XCTAssertEqual(config.nextRun(after: date(2026, 11, 21, 12, 15), calendar: calendar), date(2026, 11, 21, 13, 15))

        config.frequency = .daily
        config.minute = 30
        XCTAssertEqual(config.nextRun(after: now, calendar: calendar), date(2026, 11, 22, 11, 30))
        XCTAssertEqual(config.nextRun(after: date(2026, 11, 21, 9, 0), calendar: calendar), date(2026, 11, 21, 11, 30))

        config.frequency = .weekly   // Monday 11:30
        XCTAssertEqual(config.nextRun(after: now, calendar: calendar), date(2026, 11, 23, 11, 30))
        config.weekday = 0           // Sunday
        XCTAssertEqual(config.nextRun(after: now, calendar: calendar), date(2026, 11, 22, 11, 30))
        config.weekday = 6           // Saturday, already past 11:30 today
        XCTAssertEqual(config.nextRun(after: now, calendar: calendar), date(2026, 11, 28, 11, 30))

        config.frequency = .monthly  // the 5th
        XCTAssertEqual(config.nextRun(after: now, calendar: calendar), date(2026, 12, 5, 11, 30))
        config.day = 28
        XCTAssertEqual(config.nextRun(after: now, calendar: calendar), date(2026, 11, 28, 11, 30))

        config.enabled = false
        XCTAssertNil(config.nextRun(after: now, calendar: calendar))
    }

    func testProtectedFolders() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertTrue(LaunchAgentManager.isInProtectedFolder(URL(fileURLWithPath: "/Users/someone/Documents/x/scan.sh"), home: home))
        XCTAssertTrue(LaunchAgentManager.isInProtectedFolder(URL(fileURLWithPath: "/Users/someone/Desktop/scan.sh"), home: home))
        XCTAssertTrue(LaunchAgentManager.isInProtectedFolder(URL(fileURLWithPath: "/Users/someone/Downloads/scan.sh"), home: home))
        XCTAssertFalse(LaunchAgentManager.isInProtectedFolder(URL(fileURLWithPath: "/Users/someone/scripts/scan-me/scan.sh"), home: home))
        XCTAssertFalse(LaunchAgentManager.isInProtectedFolder(URL(fileURLWithPath: "/Users/someone/DocumentsOld/scan.sh"), home: home))
    }
}

// MARK: - Rename from ScanMe

extension AppSettingsTests {
    func testImportLegacySettingsCopiesKnownKeysOnce() {
        let settings = AppSettings(defaults: defaults)
        settings.theme = "midnight"   // Sweep already has a theme: it wins
        let legacy: [String: Any] = [
            "scriptPath": "/Users/sam/scripts/scan-me/scan-and-clean-malware.sh",
            "menuBarOnly": true,
            "theme": "daylight",
            "lastScheduledLogPath": "/tmp/log/a.txt",
            "NSWindow Frame SweepMainWindow": "0 0 10 10",
        ]
        let copied = settings.importLegacySettings(from: legacy)

        XCTAssertEqual(Set(copied), ["scriptPath", "menuBarOnly", "lastScheduledLogPath"])
        XCTAssertEqual(settings.scriptPath, "/Users/sam/scripts/scan-me/scan-and-clean-malware.sh")
        XCTAssertTrue(settings.menuBarOnly)
        XCTAssertEqual(settings.theme, "midnight")
        XCTAssertNil(defaults.object(forKey: "NSWindow Frame SweepMainWindow"))

        // A second launch does not import again, even if the old values changed.
        settings.menuBarOnly = false
        XCTAssertEqual(settings.importLegacySettings(from: legacy), [])
        XCTAssertFalse(settings.menuBarOnly)
    }

    func testImportLegacySettingsWithNoScanMeDomain() {
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.importLegacySettings(from: nil), [])
        XCTAssertEqual(settings.scriptPath, AppSettings.defaultScriptPath)
    }
}

extension ScheduleTests {
    private func legacyManager(_ recorder: Recorder) -> LaunchAgentManager {
        var manager = LaunchAgentManager(directory: dir, appPath: "/Applications/ScanMe.app", label: LaunchAgentManager.legacyLabel) { recorder.run($0) }
        manager.retryDelay = 0
        return manager
    }

    func testAdoptLegacyAgentMovesTheScheduleToSweep() throws {
        let recorder = Recorder()
        let weekly = ScheduleConfig(enabled: true, frequency: .weekly, minute: 15, hour: 9, weekday: 3)
        try legacyManager(recorder).apply(weekly)
        recorder.calls = []

        var sweep = LaunchAgentManager(directory: dir, appPath: "/Applications/Sweep.app") { recorder.run($0) }
        sweep.retryDelay = 0
        XCTAssertTrue(try sweep.adoptLegacyAgent())

        XCTAssertEqual(sweep.current(), weekly.normalized)
        XCTAssertFalse(sweep.needsUpdate(), "the new agent starts Sweep by path")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyManager(recorder).plistURL.path))
        let uid = getuid()
        XCTAssertEqual(recorder.calls, [
            ["bootout", "gui/\(uid)/com.kushal.sweep.schedule"],
            ["bootstrap", "gui/\(uid)", sweep.plistURL.path],
            ["bootout", "gui/\(uid)/com.kushal.scanme-daily"],
        ])

        // Nothing left to move the second time.
        XCTAssertFalse(try sweep.adoptLegacyAgent())
    }

    func testAdoptLegacyAgentKeepsOldJobWhenNewOneFails() throws {
        let recorder = Recorder()
        try legacyManager(recorder).apply(ScheduleConfig(enabled: true))
        recorder.statuses["bootstrap"] = [5, 5, 5, 5]

        XCTAssertThrowsError(try manager(recorder).adoptLegacyAgent())
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyManager(recorder).plistURL.path))
    }

    func testAdoptLegacyAgentWithoutOldPlistDoesNothing() throws {
        let recorder = Recorder()
        XCTAssertFalse(try manager(recorder).adoptLegacyAgent())
        XCTAssertEqual(recorder.calls, [])
    }
}
