import OrbitCore
import Foundation
import Testing
@testable import MonitorKit

@Suite struct PerformanceTests {
    private func plist(_ dir: URL, _ d: [String: Any]) throws {
        try (d as NSDictionary).write(to: dir.appending(path: "\(d["Label"]!).plist"))
    }
    private func folders(_ t: borrowing TempFolder) throws -> LaunchFolders {
        let user = try t.folder("User"), shared = try t.folder("Shared"), daemons = try t.folder("Daemons"), apps = try t.folder("Apps")
        try plist(user, ["Label": "org.example.on", "ProgramArguments": ["/bin/sleep", "1"]])
        try plist(user, ["Label": "org.example.off", "Program": "/nowhere/tool"])
        try plist(user, ["Label": "org.example.filedisabled", "Program": "/bin/sleep", "Disabled": true])
        try Data("junk".utf8).write(to: user.appending(path: "broken.plist"))
        try plist(shared, ["Label": "com.kushal.orbit.menu", "Program": "/bin/sleep"])
        try plist(shared, ["Label": "com.apple.fake", "Program": "/bin/sleep"])
        try plist(daemons, ["Label": "org.example.daemon", "Program": "/bin/sleep"])
        for id in ["org.example.helper", "org.example.unused"] {
            let c = try t.folder("Apps/Sample.app/Contents/Library/LoginItems/\(id).app/Contents")
            try (["CFBundleIdentifier": id] as NSDictionary).write(to: c.appending(path: "Info.plist"))
        }
        return LaunchFolders(userAgents: user, sharedAgents: shared, daemons: daemons, applications: [apps])
    }
    private func engine(_ r: CommandRunning, _ f: LaunchFolders, dryRun: Bool = false) -> PerformanceEngine {
        PerformanceEngine(runner: r, folders: f, dryRun: dryRun, openSettings: { true })
    }
    private func launchd() -> FakeLaunchd { FakeLaunchd(loaded: ["org.example.on", "org.example.helper", "com.kushal.orbit.menu", "application.org.x.1"], off: ["org.example.off": true, "org.example.gone": true, "com.apple.thing": true]) }

    @Test func scanSortsItemsIntoGroups() async throws {
        let t = try TempFolder(), d = launchd(), r = try await engine(d, folders(t)).scan { _ in }
        func ids(_ g: String) -> Set<String> { Set(r.groups.first { $0.id == g }?.items.map(\.id) ?? []) }
        #expect(ids("login-items") == ["launch:org.example.helper", "login-settings"])
        #expect(ids("background-items") == ["launch:org.example.on", "launch:com.kushal.orbit.menu"])
        #expect(ids("turned-off") == ["launch:org.example.off", "launch:org.example.filedisabled", "launch:org.example.gone"])
        #expect(ids("system-daemons") == ["daemon:org.example.daemon"])
        let all = r.groups.flatMap(\.items)
        #expect(all.first { $0.id == "daemon:org.example.daemon" }?.protectedReason != nil); #expect(all.first { $0.id == "launch:com.kushal.orbit.menu" }?.protectedReason != nil)
        #expect(all.first { $0.id == "launch:org.example.off" }?.paths.last?.note != nil)
        #expect(all.allSatisfy { i in i.paths.allSatisfy { !$0.isRemovable && !$0.isSelected } }); #expect(all.allSatisfy { !($0.subtitle ?? "").isEmpty })
        #expect(all.allSatisfy { !$0.isTaskSelected })
        #expect(r.notices.contains { $0.contains("System Settings") }); #expect(r.notices.contains { $0.hasPrefix("1 background item file") })
        #expect(d.changes.allSatisfy { ["/usr/bin/mdutil", "/usr/bin/tmutil"].contains($0[0]) && ["-s", "listlocalsnapshots"].contains($0[1]) })
    }

    @Test func turnOffAndOnAgain() async throws {
        let t = try TempFolder(), d = launchd(), f = try folders(t), e = engine(d, f), remover = SafeRemover(dryRun: true)
        func act(_ id: String) async throws -> ActionOutcome {
            var i = try #require(try await e.scan { _ in }.groups.flatMap(\.items).first { $0.id == id })
            i.setSelected(true)
            return await e.perform([i], remover: remover) { _ in }
        }
        var o = try await act("launch:org.example.on")
        #expect(o.failures.isEmpty && o.completedTasks.count == 1 && !o.wasDryRun); #expect(d.off["org.example.on"] == true); #expect(!d.loaded.contains("org.example.on"))
        o = try await act("launch:org.example.on")
        #expect(o.failures.isEmpty); #expect(d.off["org.example.on"] == false); #expect(d.loaded.contains("org.example.on"))
        o = try await act("launch:org.example.gone")
        #expect(o.failures.isEmpty); #expect(d.off["org.example.gone"] == false)
    }

    @Test func startupItemsSwitchOffAndOn() async throws {
        let t = try TempFolder(), d = launchd(), f = try folders(t), e = engine(d, f)
        func item(_ l: String) async throws -> StartupItem { try #require(await e.startupItems()?.first { $0.label == l }) }
        #expect(try await item("org.example.on").isOn); #expect(try await !item("org.example.off").isOn); #expect(try await !item("org.example.gone").isOn)
        #expect(try await item("org.example.helper").isOn)
        for l in ["org.example.unused", "org.example.daemon", "com.kushal.orbit.menu"] {
            let i = try await item(l); #expect(i.control != .toggle)
            let before = d.changes.count; #expect(await e.setStartup(i, on: !i.isOn) != nil); #expect(d.changes.count == before)
        }
        #expect(await e.startupItems()?.contains { $0.label.hasPrefix("com.apple.") } == false)
        #expect(await e.setStartup(try item("org.example.on"), on: false) == nil); #expect(try await !item("org.example.on").isOn)
        #expect(await e.setStartup(try item("org.example.on"), on: true) == nil); #expect(try await item("org.example.on").isOn)
        let dry = engine(d, f, dryRun: true), n = d.changes.count
        #expect(await dry.setStartup(try item("org.example.on"), on: false) == nil); #expect(d.changes.count == n)
    }

    @Test func forgedAndUnselectedTasksChangeNothing() async throws {
        let t = try TempFolder(), d = launchd(), e = engine(d, try folders(t))
        let before = d.changes.count
        let bad = ["turn-off:com.apple.Finder", "turn-off:org.never.seen", "turn-off:com.kushal.orbit.menu", "turn-off:x/../y", "turn-off:org.example.daemon", "info:org.example.daemon", "rm -rf"]
        var items = bad.map { ScanItem(id: $0, title: $0, action: .task($0), isTaskSelected: true) }
        items.append(ScanItem(id: "u", title: "u", action: .task("turn-off:org.example.on")))
        items.append(ScanItem(id: "p", title: "p", action: .task("turn-off:org.example.on"), isTaskSelected: true, protectedReason: "no"))
        let o = await e.perform(items, remover: SafeRemover(dryRun: true)) { _ in }
        #expect(o.failures.count == bad.count && o.completedTasks.isEmpty); #expect(d.changes.count == before)
    }

    @Test func dryRunRunsNoCommand() async throws {
        let t = try TempFolder(), r = FakeRunner(), e = engine(r, try folders(t), dryRun: true)
        let tasks = MaintenanceTask.allCases.map(\.rawValue) + ["turn-off:org.example.on", "open-login-settings"]
        let o = await e.perform(tasks.map { ScanItem(id: $0, title: $0, action: .task($0), isTaskSelected: true) }, remover: SafeRemover(dryRun: true)) { _ in }
        #expect(r.calls.isEmpty); #expect(o.wasDryRun && o.completedTasks == tasks)
    }

    @Test func adminTasksShareOnePasswordRequest() async throws {
        let t = try TempFolder(), r = FakeRunner { _ in CommandResult(status: 0, output: "ok|flush-dns\rfail|rebuild-spotlight|-128\r", errorText: "") }
        let o = await engine(r, try folders(t)).perform(["flush-dns", "rebuild-spotlight", "thin-snapshots"].map { ScanItem(id: $0, title: $0, action: .task($0), isTaskSelected: true) }, remover: SafeRemover(dryRun: true)) { _ in }
        #expect(r.calls.count == 1); #expect(r.calls[0][0] == "/usr/bin/osascript"); #expect(o.completedTasks == ["flush-dns"])
        #expect(o.failures.map(\.reason) == ["You cancelled the password request.", "Not started, because the password request was cancelled."])
    }

    /// osacompile only checks the grammar. The script is not run.
    @Test func adminScriptCompiles() async throws {
        let t = try TempFolder()
        let r = await ProcessRunner().run("/usr/bin/osacompile", ["-o", t.url.appending(path: "check.scpt").path, "-e", Maintenance.adminScript(MaintenanceTask.allCases)], timeout: 30)
        #expect(r.ok, "\(r.errorText)")
    }

    @Test func parsers() {
        #expect(LaunchReader.parseOverrides("\t\t\"a.b\" => enabled\n\t\t\"c\" => disabled\n\"d\" => true\nx") == ["a.b": false, "c": true, "d": true])
        #expect(LaunchReader.parseList("PID\tStatus\tLabel\n-\t0\ta b\n12\t-9\tc\n") == ["a b", "c"])
        let s = "gui/501/x = {\n\tpath = (submitted by smd.1)\n\tmanaged_by = com.apple.xpc.ServiceManagement\n\tenvironment = {\n\t\tprogram = /no\n\t}\n\tprogram = /A/B.app/Contents/MacOS/B\n}"
        #expect(LaunchReader.parseService("x", s)?.app?.path == "/A/B.app")
        #expect(LaunchReader.parseService("x", "\tpath = /System/Library/LaunchAgents/x.plist\n") == nil)
        #expect(Maintenance.snapshotCount("Snapshots for disk /:\ncom.apple.TimeMachine.2026-01-01-000000.local\n") == 1)
    }

    @Test func purgeableRules() async {
        let gb: Int64 = 1_000_000_000
        #expect(PurgeableSpace.Reading(free: 20 * gb, purgeable: 5 * gb, total: 500 * gb).blockedReason == nil)
        for r in [(20, 0), (200, 9), (7, 9)] { #expect(PurgeableSpace.Reading(free: Int64(r.0) * gb, purgeable: Int64(r.1) * gb, total: 500 * gb).blockedReason != nil) }
        // Reserves nothing when the floor is above the free space.
        #expect(await PurgeableSpace.reclaim(floor: .max / 2, patience: 0) >= 0)
    }
}
