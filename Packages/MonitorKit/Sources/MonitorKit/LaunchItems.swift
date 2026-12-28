import AppKit
import OrbitCore
import Foundation

/// Something launchd starts on its own.
struct LaunchEntry: Equatable {
    enum Kind { case loginHelper, embeddedAgent, userAgent, sharedAgent, daemon, submitted }
    var label: String, kind: Kind
    var plist: URL?
    var program: String?
    var app: URL?
    var disabledByFile = false
}

struct LaunchState: Equatable {
    /// Explicit choices recorded by launchd: true means turned off.
    var overrides: [String: Bool] = [:]
    var loaded: Set<String> = []
    func isOff(_ e: LaunchEntry) -> Bool { overrides[e.label] ?? (e.disabledByFile && !loaded.contains(e.label)) }
}

struct LaunchFolders {
    var userAgents = URL(fileURLWithPath: NSHomeDirectory() + "/Library/LaunchAgents")
    var sharedAgents = URL(fileURLWithPath: "/Library/LaunchAgents")
    var daemons = URL(fileURLWithPath: "/Library/LaunchDaemons")
    var applications = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: NSHomeDirectory() + "/Applications")]
}

struct LaunchReader: Sendable {
    static let tool = "/bin/launchctl"
    let folders: LaunchFolders, runner: CommandRunning
    static var domain: String { "gui/\(getuid())" }

    /// Labels Orbit may pass to launchctl. Apple's own services are never touched.
    static func isSafeLabel(_ l: String) -> Bool {
        !l.isEmpty && l.count < 256 && !l.hasPrefix("-") && !l.lowercased().hasPrefix("com.apple.")
            && l.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._- ".unicodeScalars.contains($0)) }
    }
    static func isOrbit(_ l: String) -> Bool { l.lowercased().hasPrefix("com.kushal.orbit.") }

    // MARK: Files

    func entries() -> (found: [LaunchEntry], unreadable: Int) {
        var out: [LaunchEntry] = [], bad = 0
        for (dir, kind) in [(folders.userAgents, LaunchEntry.Kind.userAgent), (folders.sharedAgents, .sharedAgent), (folders.daemons, .daemon)] {
            let r = Self.plists(in: dir, kind: kind)
            out += r.found; bad += r.unreadable
        }
        for app in apps() {
            let lib = app.appendingPathComponent("Contents/Library")
            for h in Self.list(lib.appendingPathComponent("LoginItems")) where h.pathExtension.lowercased() == "app" {
                guard let i = NSDictionary(contentsOf: h.appendingPathComponent("Contents/Info.plist")), let id = i["CFBundleIdentifier"] as? String else { continue }
                out.append(LaunchEntry(label: id, kind: .loginHelper, plist: nil, program: h.path, app: app))
            }
            for var e in Self.plists(in: lib.appendingPathComponent("LaunchAgents"), kind: .embeddedAgent).found {
                e.app = app
                if let p = e.program, !p.hasPrefix("/") { e.program = app.path + "/" + p }
                out.append(e)
            }
        }
        var seen = Set<String>()
        return (out.filter { $0.kind == .daemon || seen.insert($0.label).inserted }, bad)
    }

    private func apps() -> [URL] {
        folders.applications.flatMap(Self.list).flatMap { u -> [URL] in
            if u.pathExtension.lowercased() == "app" { return [u] }
            return u.hasDirectoryPath ? Self.list(u).filter { $0.pathExtension.lowercased() == "app" } : []
        }
    }

    private static func list(_ dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []).sorted { $0.path < $1.path }
    }

    static func plists(in dir: URL, kind: LaunchEntry.Kind) -> (found: [LaunchEntry], unreadable: Int) {
        var out: [LaunchEntry] = [], bad = 0
        for u in list(dir) where u.pathExtension.lowercased() == "plist" {
            guard let data = try? Data(contentsOf: u) else { bad += 1; continue }
            // Some updaters leave an empty file behind. launchd ignores it, and so does this list.
            if data.isEmpty { continue }
            guard let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { bad += 1; continue }
            guard let label = d["Label"] as? String else { continue }
            let program = d["Program"] as? String ?? (d["ProgramArguments"] as? [String])?.first ?? d["BundleProgram"] as? String
            out.append(LaunchEntry(label: label, kind: kind, plist: u, program: program,
                                   app: program.flatMap(ProcessNames.bundlePath).map { URL(fileURLWithPath: $0) }, disabledByFile: d["Disabled"] as? Bool ?? false))
        }
        return (out, bad)
    }

    // MARK: launchd state

    func state() async -> LaunchState? {
        let list = await runner.run(Self.tool, ["list"], timeout: 15), off = await runner.run(Self.tool, ["print-disabled", Self.domain], timeout: 15)
        guard list.ok, off.ok else { return nil }
        return LaunchState(overrides: Self.parseOverrides(off.output), loaded: Self.parseList(list.output))
    }

    /// Choices recorded for items that run for all users.
    func systemOverrides() async -> [String: Bool] {
        let r = await runner.run(Self.tool, ["print-disabled", "system"], timeout: 15)
        return r.ok ? Self.parseOverrides(r.output) : [:]
    }

    static func parseList(_ s: String) -> Set<String> {
        Set(s.split(separator: "\n").dropFirst().compactMap { l in
            let f = l.split(separator: "\t", maxSplits: 2)
            return f.count == 3 ? String(f[2]) : nil
        })
    }
    /// Lines look like `"com.example.agent" => disabled`; older systems write true for disabled.
    static func parseOverrides(_ s: String) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for l in s.split(separator: "\n") {
            guard let r = l.range(of: "\" => ") else { continue }
            let name = l[..<r.lowerBound].trimmingCharacters(in: .whitespaces).dropFirst(), v = l[r.upperBound...].trimmingCharacters(in: .whitespaces)
            out[String(name)] = v == "disabled" || v == "true"
        }
        return out
    }

    /// Running third-party services that no file in the usual folders explains, for example from an app kept elsewhere.
    func unexplained(_ state: LaunchState, known: Set<String>) async -> [LaunchEntry] {
        var out: [LaunchEntry] = []
        for l in state.loaded.subtracting(known).sorted() where Self.isSafeLabel(l) && !l.hasPrefix("application.") {
            if Task.isCancelled || out.count >= 40 { break }
            let r = await runner.run(Self.tool, ["print", Self.domain + "/" + l], timeout: 10)
            guard r.ok, let e = Self.parseService(l, r.output) else { continue }
            out.append(e)
        }
        return out
    }

    static func parseService(_ label: String, _ text: String) -> LaunchEntry? {
        var f: [String: String] = [:]
        // Only the first level of the printout describes the service itself.
        for l in text.split(separator: "\n") where l.hasPrefix("\t") && !l.hasPrefix("\t\t") {
            let p = l.dropFirst().components(separatedBy: " = ")
            if p.count >= 2, f[p[0]] == nil { f[p[0]] = p.dropFirst().joined(separator: " = ") }
        }
        let path = f["path"] ?? "", managed = f["managed_by"] == "com.apple.xpc.ServiceManagement"
        guard !path.hasPrefix("/System/"), managed || path.hasPrefix("/") else { return nil }
        let program = f["program"], parent = f["parent bundle identifier"].flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        return LaunchEntry(label: label, kind: .submitted, plist: path.hasPrefix("/") ? URL(fileURLWithPath: path) : nil, program: program,
                           app: parent ?? program.flatMap(ProcessNames.bundlePath).map { URL(fileURLWithPath: $0) })
    }

    // MARK: Changes

    /// Nil on success, otherwise the reason. The label must come from a fresh reading, never from the caller alone.
    func set(_ label: String, on: Bool) async -> String? {
        guard Self.isSafeLabel(label), !Self.isOrbit(label) else { return "Orbit does not change this item." }
        guard let before = await state() else { return "The list of background items could not be read." }
        let entry = entries().found.first { $0.label == label && $0.kind != .daemon }
        guard entry != nil || before.loaded.contains(label) || before.overrides[label] != nil else { return "It is no longer there." }
        let target = Self.domain + "/" + label
        let r = await runner.run(Self.tool, [on ? "enable" : "disable", target], timeout: 20)
        guard r.ok else { return Self.reason(r) }
        if on {
            // Items owned by an app are started by macOS at the next login.
            if let p = entry?.plist, entry?.kind == .userAgent || entry?.kind == .sharedAgent, !before.loaded.contains(label) {
                let b = await runner.run(Self.tool, ["bootstrap", Self.domain, p.path], timeout: 20)
                if !b.ok { return "It is on again and will start at your next login, but it could not start now." }
            }
        } else if before.loaded.contains(label) {
            let b = await runner.run(Self.tool, ["bootout", target], timeout: 20)
            // 3 means it had already stopped, 36 that it is still stopping.
            if !b.ok, b.status != 3, b.status != 36 { return "It will not start again, but it could not be stopped now." }
        }
        guard let after = await state(), (after.overrides[label] ?? false) == !on else { return "macOS did not keep the change." }
        return nil
    }

    static func reason(_ r: CommandResult) -> String {
        if r.timedOut { return "It took too long and was stopped." }
        let t = r.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "It ended with error \(r.status)." : t
    }
}
