import AppKit
import Foundation
import OrbitCore

/// What Orbit offers to back up. Paths are relative to Home.
enum Suggestions {
    static let groups: [BackupItem] = Agent.known.map(\.item) + [
        BackupItem(id: "downloads", title: "Downloads", symbol: "arrow.down.circle", kind: .folder, paths: ["Downloads"], archiveName: "Downloads"),
        BackupItem(id: "documents", title: "Documents", symbol: "doc", kind: .folder, paths: ["Documents"], archiveName: "Documents"),
        BackupItem(id: "desktop", title: "Desktop", symbol: "menubar.dock.rectangle", kind: .folder, paths: ["Desktop"], archiveName: "Desktop"),
        BackupItem(id: "profiles", title: "Provisioning profiles", symbol: "checkmark.seal", kind: .group, paths: ["Library/Developer/Xcode/UserData/Provisioning Profiles", "Library/MobileDevice/Provisioning Profiles"], archiveName: "provisioning-profiles"),
    ]
    static func certificates(_ keychain: String) -> BackupItem { BackupItem(id: "certificates", title: "Keychain certificates", symbol: "key", kind: .certificates, paths: [keychain], archiveName: "Keychain", holdsSecrets: true) }
    /// True when an app is open, or, for "tool:name", a command in Terminal.
    static func isOpen(_ id: String) -> Bool {
        guard id.hasPrefix("tool:") else { return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
        let tool = String(id.dropFirst(5))
        var pids = [pid_t](repeating: 0, count: 8_192)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var path = [CChar](repeating: 0, count: 4_096)
        return pids.prefix(Int(max(n, 0))).contains { pid in proc_pidpath(pid, &path, UInt32(path.count)) > 0 && isTool(String(cString: path), tool) }
    }
    /// ".../bin/codex", or ".../claude/versions/2.1.0" as Claude Code installs itself.
    static func isTool(_ path: String, _ tool: String) -> Bool { path.hasSuffix("/" + tool) || path.contains("/\(tool)/versions/") }
    /// The icon of an installed app that belongs to the item.
    private static func icon(_ id: String) -> String? {
        let apps = id == "profiles" ? ["com.apple.dt.Xcode"] : id == "certificates" ? ["com.apple.keychainaccess"] : Agent.known.first { $0.id == id }?.apps ?? []
        return apps.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }.first
    }
    static func withIcons(_ items: [BackupItem]) -> [BackupItem] { items.map { var i = $0; if i.kind != .folder { i.iconPath = icon(i.id) }; return i } }
    static func existing(home: String) -> [BackupItem] {
        groups.compactMap { g -> BackupItem? in
            var g = g
            if g.kind == .folder { g.paths = g.paths.map { home + "/" + $0 }.filter { FileRecord(path: $0) != nil }; return g.paths.isEmpty ? nil : g }
            g.paths = g.paths.map { home + "/" + $0 }.filter { p in
                guard let r = FileRecord(path: p) else { return false }
                // An empty folder of a tool is not worth offering.
                return r.kind != .folder || (try? FileManager.default.contentsOfDirectory(atPath: p).contains { !$0.hasPrefix(".") }) == true
            }
            return g.paths.isEmpty ? nil : g
        } + Agent.others(home: home)
    }
}
