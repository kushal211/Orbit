import AppKit
import OrbitCore
import Foundation

/// One process as read from the kernel.
struct RawProcess: Equatable {
    var pid: Int32, path: String, cpuPercent: Double, memory: Int64
}

enum ProcessNames {
    /// The outermost .app that contains an executable, so helpers count toward their app.
    static func bundlePath(of path: String) -> String? {
        guard let r = path.range(of: ".app/", options: .caseInsensitive) else { return nil }
        return String(path[..<path.index(before: r.upperBound)])
    }

    /// Name of a command line tool. Version folders such as "tool/versions/2.1.3" use the tool's name.
    static func toolName(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init), skip: Set = ["versions", "bin", "current"]
        return parts.last { !skip.contains($0.lowercased()) && !$0.allSatisfy { $0.isNumber || $0 == "." } } ?? parts.last ?? path
    }

    /// Adds up helpers with their app. The pid is the app's own process, so quitting it quits the app.
    static func group(_ all: [RawProcess], displayName: (String) -> String) -> [ProcessUsage] {
        struct Group { var pid: Int32, isMain: Bool, cpu: Double, memory: Int64, bundle: String?, path: String }
        var groups: [String: Group] = [:]
        for p in all {
            let bundle = bundlePath(of: p.path), key = bundle ?? "\(p.pid)"
            let main = bundle.map { p.path.hasPrefix($0 + "/Contents/MacOS/") } ?? true
            if var g = groups[key] {
                g.cpu += p.cpuPercent; g.memory += p.memory
                if (main && !g.isMain) || (main == g.isMain && p.pid < g.pid) { g.pid = p.pid; g.isMain = main }
                groups[key] = g
            } else { groups[key] = Group(pid: p.pid, isMain: main, cpu: p.cpuPercent, memory: p.memory, bundle: bundle, path: p.path) }
        }
        return groups.values.map { g in
            ProcessUsage(pid: g.pid, name: g.bundle.map(displayName) ?? toolName(g.path), cpuPercent: g.cpu, memoryBytes: g.memory, bundleURL: g.bundle.map { URL(fileURLWithPath: $0) })
        }
    }

    static func top(_ all: [ProcessUsage], _ n: Int, by value: (ProcessUsage) -> Double) -> [ProcessUsage] {
        Array(all.filter { value($0) > 0 }.sorted { (value($0), $1.pid) > (value($1), $0.pid) }.prefix(n))
    }
}

/// Reads CPU time and memory per process. cpuPercent uses Activity Monitor's scale: 100 is one full core.
final class ProcessSampler {
    private struct Known { var start: UInt64, cpu: Double, path: String }
    private struct Other { var cpu: Double, percent: Double, memory: Int64, path: String }
    private var known: [Int32: Known] = [:]
    private var others: [Int32: Other] = [:]
    private var lastTime: Double?, lastOthers: Double?
    private var names: [String: String] = [:]
    private var pids = [Int32](repeating: 0, count: 4096)
    private let secondsPerTick: Double = {
        var t = mach_timebase_info(); mach_timebase_info(&t)
        return Double(t.numer) / Double(max(1, t.denom)) / 1e9
    }()
    private let responsible = symbol("responsibility_get_pid_responsible_for_pid", as: (@convention(c) (Int32) -> Int32).self)

    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func path(_ pid: Int32) -> String? {
        var b = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &b, UInt32(b.count)) > 0 ? String(cString: b) : nil
    }

    func sample() -> [ProcessUsage] {
        let now = Self.now(), elapsed = lastTime.map { now - $0 }
        var n = Int(proc_listallpids(&pids, Int32(pids.count * 4)))
        if n >= pids.count { pids = [Int32](repeating: 0, count: n * 2); n = Int(proc_listallpids(&pids, Int32(pids.count * 4))) }
        var next: [Int32: Known] = [:], out: [RawProcess] = []
        next.reserveCapacity(max(0, n))
        for pid in pids.prefix(max(0, n)) where pid > 0 && others[pid] == nil {
            var r = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &r) { p in
                p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard ok == 0 else { continue }
            let cpu = Double(r.ri_user_time + r.ri_system_time) * secondsPerTick, start = r.ri_proc_start_abstime
            let old = known[pid].flatMap { $0.start == start ? $0 : nil }
            guard let path = old?.path ?? resolvedPath(pid) else { continue }
            next[pid] = Known(start: start, cpu: cpu, path: path)
            let percent = old != nil && (elapsed ?? 0) > 0 ? max(0, cpu - old!.cpu) / elapsed! * 100 : 0
            out.append(RawProcess(pid: pid, path: path, cpuPercent: percent, memory: Int64(r.ri_phys_footprint)))
        }
        known = next; lastTime = now
        out += others.map { RawProcess(pid: $0.key, path: $0.value.path, cpuPercent: $0.value.percent, memory: $0.value.memory) }
        return ProcessNames.group(out, displayName: name)
    }

    /// Safari's page processes live outside Safari.app, so they are counted with the app that asked for them.
    private func resolvedPath(_ pid: Int32) -> String? {
        guard let p = path(pid) else { return nil }
        if p.contains("/com.apple.WebKit."), let owner = responsible?(pid), owner > 1, owner != pid,
           let o = path(owner), let b = ProcessNames.bundlePath(of: o) { return b + "/Contents/Helpers/WebKit" }
        return p
    }

    private func name(_ bundle: String) -> String {
        if let n = names[bundle] { return n }
        var n = FileManager.default.displayName(atPath: bundle)
        if n.lowercased().hasSuffix(".app") { n = String(n.dropLast(4)) }
        names[bundle] = n
        return n
    }

    /// Processes of other users, such as WindowServer, are only visible through ps. Refreshed rarely because it starts a tool.
    func updateOthers(_ psOutput: String) {
        let now = Self.now(), elapsed = lastOthers.map { now - $0 }
        var next: [Int32: Other] = [:]
        for l in Self.parsePS(psOutput) where l.uid != getuid() {
            let old = others[l.pid].flatMap { $0.path == l.path ? $0 : nil }
            let percent = old != nil && (elapsed ?? 0) > 0 ? max(0, l.cpu - old!.cpu) / elapsed! * 100 : 0
            next[l.pid] = Other(cpu: l.cpu, percent: percent, memory: l.memory, path: l.path)
        }
        others = next; lastOthers = now
    }

    static let psArguments = ["-Axo", "pid=,uid=,time=,rss=,comm="]
    static func parsePS(_ text: String) -> [(pid: Int32, uid: UInt32, cpu: Double, memory: Int64, path: String)] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = Int32(f[0]), let uid = UInt32(f[1]), let rss = Int64(f[3]) else { return nil }
            // "1:42.18", "3:01:42.18" or "2-03:01:42.18".
            let days = f[2].split(separator: "-"), clock = days.last ?? "", d = days.count == 2 ? Double(days[0]) ?? 0 : 0
            let cpu = clock.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) } + d * 86400
            return (pid, uid, cpu, rss * 1024, f[4].trimmingCharacters(in: .whitespaces))
        }
    }
}

/// Asks the window server whether an app has stopped handling events, the same signal the Force Quit window uses.
final class ResponsivenessChecker {
    private let connection = symbol("CGSMainConnectionID", as: (@convention(c) () -> Int32).self)
    private let unresponsive = symbol("CGSEventIsAppUnresponsive", as: (@convention(c) (Int32, UnsafePointer<ProcessSerialNumber>) -> Bool).self)
    private let serial = symbol("GetProcessForPID", as: (@convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus).self)
    private var strikes: [Int32: Int] = [:]

    func isUnresponsive(_ pid: Int32) -> Bool {
        guard let connection, let unresponsive, let serial else { return false }
        var psn = ProcessSerialNumber()
        guard serial(pid, &psn) == noErr else { return false }
        return unresponsive(connection(), &psn)
    }

    /// Apps that failed two checks in a row, so a short stall does not raise an alert.
    func check(_ apps: [ProcessUsage]) -> [ProcessUsage] {
        var next: [Int32: Int] = [:]
        let stuck = apps.filter { a in
            guard isUnresponsive(a.pid), NSRunningApplication(processIdentifier: a.pid)?.activationPolicy == .regular else { return false }
            next[a.pid] = (strikes[a.pid] ?? 0) + 1
            return next[a.pid]! >= 2
        }
        strikes = next
        return stuck
    }
}

enum ProcessControl {
    /// Quitting these would log the user out or stop the session.
    static let refused: Set<String> = ["/sbin/launchd", "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"]

    static func isAlive(_ pid: Int32) -> Bool {
        var i = proc_bsdshortinfo()
        let n = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &i, Int32(MemoryLayout<proc_bsdshortinfo>.size))
        return n > 0 && i.pbsi_status != UInt32(SZOMB)
    }

    /// True once the process is gone.
    static func quit(_ pid: Int32, force: Bool, wait: TimeInterval) async -> Bool {
        guard pid > 1, pid != getpid() else { return false }
        guard isAlive(pid) else { return true }
        var b = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &b, UInt32(b.count)) > 0, refused.contains(String(cString: b)) { return false }
        if force { guard kill(pid, SIGKILL) == 0 || errno == ESRCH else { return false } }
        else if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited { _ = app.terminate() }
        else { guard kill(pid, SIGTERM) == 0 || errno == ESRCH else { return false } }
        let end = Date().addingTimeInterval(wait)
        while Date() < end, !Task.isCancelled {
            if !isAlive(pid) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !isAlive(pid)
    }
}
