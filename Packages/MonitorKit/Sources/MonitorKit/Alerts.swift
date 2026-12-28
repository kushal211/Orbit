import OrbitCore
import Foundation

enum AlertBuilder {
    static let lowBattery = 15

    /// Only the disks inside the Mac: a full external backup disk is normal.
    static func isLow(_ v: VolumeInfo) -> Bool {
        v.isInternal && !v.isEjectable && v.freeBytes < min(20_000_000_000, v.totalBytes / 10)
    }

    static func build(volumes: [VolumeInfo], memoryIsHigh: Bool, notResponding: [ProcessUsage], devices: [ConnectedDevice], trashedApps: [URL]) -> [SystemAlert] {
        var out = notResponding.map { SystemAlert(id: "stuck:\($0.pid)", kind: .appNotResponding($0), title: "\($0.name) is not responding", message: "You can wait, or force it to quit. Unsaved changes in it would be lost.") }
        if memoryIsHigh { out.append(SystemAlert(id: "memory", kind: .highMemory, title: "Memory is running low", message: "Quitting apps you are not using will help.")) }
        out += volumes.filter(isLow).map { SystemAlert(id: "disk:" + $0.url.path, kind: .lowDisk($0), title: "\($0.name) is almost full", message: "\(ByteText.string($0.freeBytes)) of \(ByteText.string($0.totalBytes)) is free.") }
        out += devices.compactMap { d in
            guard let b = d.batteryPercent, b <= lowBattery else { return nil }
            return SystemAlert(id: "battery:" + d.id, kind: .lowDeviceBattery(d), title: "\(d.name) battery is low", message: "\(b)% left.")
        }
        out += trashedApps.map { u in
            SystemAlert(id: "trashed:" + u.path, kind: .appMovedToTrash(u), title: "\(u.deletingPathExtension().lastPathComponent) was moved to the Trash", message: "It may have left files behind. You can review them.")
        }
        return out
    }
}

/// Notices when an app leaves an Applications folder and ends up in the Trash.
/// It compares folder dates, so a quiet check costs a few stat calls. It follows the file number, so updates and renames do not count.
final class AppFolderWatcher {
    private struct Node: Hashable { var device: Int32, inode: UInt64 }
    private struct Missing { var node: Node, original: String }
    private let roots: [String]
    private let isTrash: (String) -> Bool
    private var dates: [String: timespec] = [:]
    private var apps: [String: Node] = [:]
    private var pending: [Missing] = []
    private var trashed: [(Missing, URL)] = []

    init(roots: [String] = ["/Applications", NSHomeDirectory() + "/Applications"],
         isTrash: @escaping (String) -> Bool = { $0.contains("/.Trash/") || $0.contains("/.Trashes/") }) {
        self.roots = roots; self.isTrash = isTrash
        list()
    }

    private func stats(_ p: String) -> stat? { var s = stat(); return lstat(p, &s) == 0 ? s : nil }

    private func list() {
        dates = [:]; apps = [:]
        func visit(_ dir: String, depth: Int) {
            guard let d = stats(dir) else { return }
            dates[dir] = d.st_mtimespec
            for n in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where !n.hasPrefix(".") {
                let p = dir + "/" + n
                guard let s = stats(p), s.st_mode & S_IFMT == S_IFDIR else { continue }
                if n.lowercased().hasSuffix(".app") { apps[p] = Node(device: s.st_dev, inode: UInt64(s.st_ino)) }
                else if depth > 0 { visit(p, depth: depth - 1) }
            }
        }
        for r in roots { visit(r, depth: 1) }
    }

    private func currentPath(_ n: Node) -> String? {
        let fd = open("/.vol/\(n.device)/\(n.inode)", O_EVTONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var b = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return fcntl(fd, F_GETPATH, &b) == 0 ? String(cString: b) : nil
    }

    /// Where each recently trashed app is now. Entries go away when the app is put back or the Trash is emptied.
    func check() -> [URL] {
        // An app that vanished on the previous check has had time to be replaced by an updater.
        for m in pending where stats(m.original) == nil {
            if let p = currentPath(m.node), isTrash(p) { trashed.append((m, URL(fileURLWithPath: p))) }
        }
        pending = []
        let changed = roots.contains { (stats($0) != nil) != (dates[$0] != nil) } || dates.contains { p, t in
            guard let s = stats(p) else { return true }
            return s.st_mtimespec.tv_sec != t.tv_sec || s.st_mtimespec.tv_nsec != t.tv_nsec
        }
        if changed {
            let old = apps
            list()
            pending = old.filter { apps[$0.key] == nil }.map { Missing(node: $0.value, original: $0.key) }
        }
        trashed.removeAll { m, _ in stats(m.original) != nil || currentPath(m.node).map { !isTrash($0) } ?? true }
        return trashed.map(\.1)
    }
}
