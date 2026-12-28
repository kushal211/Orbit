import AppKit
import OrbitCore
import Foundation

/// Maintenance tasks. Every command is a constant; nothing read from disk is ever placed in a script.
enum MaintenanceTask: String, CaseIterable {
    case flushDNS = "flush-dns", spotlight = "rebuild-spotlight", launchServices = "rebuild-launch-services"
    case snapshots = "thin-snapshots", purgeable = "free-purgeable", finder = "restart-finder", dock = "restart-dock"

    var title: String {
        switch self {
        case .flushDNS: "Flush DNS cache"
        case .spotlight: "Rebuild Spotlight index"
        case .launchServices: "Rebuild Launch Services"
        case .snapshots: "Thin local Time Machine snapshots"
        case .purgeable: "Free up purgeable space"
        case .finder: "Restart Finder"
        case .dock: "Restart the Dock"
        }
    }
    var symbol: String {
        switch self {
        case .flushDNS: "network"
        case .spotlight: "magnifyingglass"
        case .launchServices: "arrow.up.forward.app"
        case .snapshots: "clock.arrow.circlepath"
        case .purgeable: "internaldrive"
        case .finder: "macwindow"
        case .dock: "dock.rectangle"
        }
    }
    /// Run as administrator, all behind one password request.
    var adminCommand: String? {
        switch self {
        case .flushDNS: "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder"
        case .spotlight: "/usr/bin/mdutil -E /"
        case .snapshots: "/usr/bin/tmutil thinlocalsnapshots / 1000000000000 4"
        default: nil
        }
    }
}

struct Maintenance: Sendable {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    let runner: CommandRunning

    // MARK: Scan

    func items() async -> [ScanItem] {
        func item(_ t: MaintenanceTask, _ subtitle: String, on: Bool = false, blocked: String? = nil) -> ScanItem {
            ScanItem(id: "maintenance:" + t.rawValue, title: t.title, subtitle: subtitle, symbol: t.symbol, action: .task(t.rawValue), isTaskSelected: on && blocked == nil, protectedReason: blocked)
        }
        var out = [item(.flushDNS, "Clears saved website addresses, which helps when a site will not open. The first visit to each site may be slightly slower. Asks for your password.", on: false)]

        let index = await runner.run("/usr/bin/mdutil", ["-s", "/"], timeout: 15)
        out.append(item(.spotlight, "Erases the search index and builds it again. Helps when search misses files. Search is incomplete and your Mac works harder until it finishes, which can take hours. Asks for your password.",
                        blocked: index.ok && index.output.contains("disabled") ? "Spotlight is turned off for this disk." : nil))

        if FileManager.default.isExecutableFile(atPath: Self.lsregister) {
            out.append(item(.launchServices, "Refreshes the list of apps that can open each file type. Helps with duplicate or missing entries in Open With. Takes about a minute."))
        }
        let list = await runner.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 20)
        let n = list.ok ? Self.snapshotCount(list.output) : nil
        out.append(item(.snapshots, (n ?? 0) > 0
            ? "Removes local snapshots, \(n!) found. You can no longer go back to those moments without your backup disk. Backups on other disks are not touched. Asks for your password."
            : "Removes local copies that Time Machine keeps between backups. Backups on other disks are not touched.",
            blocked: n == nil ? "The list of snapshots could not be read." : n == 0 ? "There are no local snapshots on this Mac." : nil))

        if let s = PurgeableSpace.read() {
            out.append(item(.purgeable, "Asks macOS to clear \(ByteText.string(s.purgeable)) it can download or create again. It does this by reserving free space for up to two minutes, so avoid saving large files meanwhile.",
                            blocked: s.blockedReason))
        }
        // Restarting these only helps when they are stuck or bloated, so they are listed only then.
        let checker = ResponsivenessChecker()
        for (t, id, cost) in [(MaintenanceTask.finder, "com.apple.finder", "Its windows close, and a copy in progress stops."), (.dock, "com.apple.dock", "The Dock disappears for a moment and minimized windows reopen.")] {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.processIdentifier else { continue }
            let memory = Self.memory(of: pid), name = t == .finder ? "Finder" : "The Dock"
            if checker.isUnresponsive(pid) { out.append(item(t, "\(name) is not responding. \(cost)")) }
            else if memory > 1_500_000_000 { out.append(item(t, "\(name) is using \(ByteText.string(memory)) of memory. \(cost)")) }
        }
        return out
    }

    static func snapshotCount(_ s: String) -> Int { s.split(separator: "\n").filter { $0.contains("com.apple.TimeMachine.") }.count }

    private static func memory(of pid: Int32) -> Int64 {
        var r = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &r) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
        return ok == 0 ? Int64(r.ri_phys_footprint) : 0
    }

    // MARK: Run

    /// Runs a task that needs no password. Nil on success, otherwise the reason.
    func run(_ t: MaintenanceTask) async -> (failure: String?, bytes: Int64) {
        func tool(_ path: String, _ args: [String], _ timeout: TimeInterval) async -> String? {
            let r = await runner.run(path, args, timeout: timeout)
            return r.ok ? nil : LaunchReader.reason(r)
        }
        switch t {
        case .launchServices:
            if let f = await tool(Self.lsregister, ["-gc"], 120) { return (f, 0) }
            return (await tool(Self.lsregister, ["-r", "-f", "-apps", "system,local,user"], 300), 0)
        case .finder: return (await tool("/usr/bin/killall", ["Finder"], 10), 0)
        case .dock: return (await tool("/usr/bin/killall", ["Dock"], 10), 0)
        case .purgeable:
            guard let s = PurgeableSpace.read(), s.blockedReason == nil else { return ("There is nothing worth freeing now.", 0) }
            let freed = await PurgeableSpace.reclaim()
            return freed > 0 ? (nil, freed) : ("macOS decided to keep this space for now.", 0)
        case .flushDNS, .spotlight, .snapshots: return ("This task needs an administrator.", 0)
        }
    }

    /// One osascript process, so macOS asks for the password once for all tasks.
    static func adminScript(_ tasks: [MaintenanceTask]) -> String {
        var s = "set report to \"\"\nset stopped to false\n"
        for t in tasks {
            guard let c = t.adminCommand else { continue }
            s += """
            if not stopped then
            try
            do shell script "\(c)" with administrator privileges
            set report to report & "ok|\(t.rawValue)" & linefeed
            on error m number n
            if n is -128 then set stopped to true
            set report to report & "fail|\(t.rawValue)|" & n & linefeed
            end try
            end if

            """
        }
        return s + "return report"
    }

    /// Failure reason per task; nil means it worked.
    func runAdmin(_ tasks: [MaintenanceTask]) async -> [MaintenanceTask: String?] {
        let r = await runner.run("/usr/bin/osascript", ["-e", Self.adminScript(tasks)], timeout: 600)
        var out: [MaintenanceTask: String?] = [:]
        for l in r.output.split(whereSeparator: \.isNewline) {
            let f = l.split(separator: "|").map(String.init)
            guard f.count >= 2, let t = MaintenanceTask(rawValue: f[1]) else { continue }
            out[t] = f[0] == "ok" ? .some(nil) : f.count > 2 && f[2] == "-128" ? "You cancelled the password request." : "It ended with error \(f.count > 2 ? f[2] : "unknown")."
        }
        for t in tasks where out[t] == nil { out[t] = r.ok ? "Not started, because the password request was cancelled." : LaunchReader.reason(r) }
        return out
    }
}

/// Space macOS can give back by itself. There is no public command for it, but macOS clears it when free space gets tight.
enum PurgeableSpace {
    struct Reading: Equatable {
        var free: Int64, purgeable: Int64, total: Int64
        var blockedReason: String? {
            if purgeable < 1_000_000_000 { return "There is almost nothing to free." }
            if free > total / 5 { return "Not needed now: \(ByteText.string(free)) is free, and macOS clears this by itself when space gets tight." }
            if free < floor + step { return "Free space is so low that macOS is already doing this. Use Cleanup instead." }
            return nil
        }
    }
    static let floor: Int64 = 6_000_000_000, step: Int64 = 2_000_000_000

    static func read() -> Reading? {
        guard let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity, let all = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return Reading(free: Int64(free), purgeable: max(0, all - Int64(free)), total: Int64(total))
    }

    private static func free(_ fd: Int32) -> Int64 {
        var s = statfs()
        return fstatfs(fd, &s) == 0 ? Int64(s.f_bavail) * Int64(s.f_bsize) : 0
    }

    /// Reserves space in an unnamed temporary file, never going below `floor`, and lets go at the end.
    /// tmpfile() has no name on disk, so the space comes back even if the app is stopped half way. Returns the free space gained.
    static func reclaim(floor: Int64 = floor, step: Int64 = step, seconds: Double = 120, patience: Int = 10) async -> Int64 {
        guard let f = tmpfile() else { return 0 }
        let fd = fileno(f), before = free(fd), end = Date().addingTimeInterval(seconds)
        var waits = 0
        while Date() < end, !Task.isCancelled {
            if free(fd) - step < floor {
                waits += 1
                if waits > patience { break }
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            var s = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(step), fst_bytesalloc: 0)
            guard fcntl(fd, F_PREALLOCATE, &s) == 0, s.fst_bytesalloc > 0 else { break }
        }
        ftruncate(fd, 0)
        fclose(f)
        try? await Task.sleep(for: .milliseconds(500))
        return max(0, (read()?.free ?? before) - before)
    }
}
