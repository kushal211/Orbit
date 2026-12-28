import OrbitCore
import Foundation

/// Gathers paths into items. Every path is checked against the removal policy, and no path is ever listed twice.
final class Collector {
    struct Group { let id: String, title: String, subtitle: String, symbol: String, unit: ScanGroup.Unit, smallest: Int64 }

    let policy: RemovalPolicy, running: RunningPrograms, apps: AppIndex
    private(set) var items: [String: [ScanItem]] = [:]
    private var position: [String: Int] = [:]
    private var claimed = Set<String>(), parents = Set<String>()

    init(policy: RemovalPolicy, running: RunningPrograms, apps: AppIndex) {
        self.policy = policy; self.running = running; self.apps = apps
    }

    /// Keeps a path out of every later scanner without listing it.
    func reserve(_ url: URL) {
        var p = url.path.lowercased()
        claimed.insert(p)
        while p.count > 1 { p = (p as NSString).deletingLastPathComponent; parents.insert(p) }
    }
    func isCovered(_ url: URL) -> Bool {
        var p = url.path.lowercased()
        while p.count > 1 { if claimed.contains(p) { return true }; p = (p as NSString).deletingLastPathComponent }
        return false
    }
    func containsClaimed(_ url: URL) -> Bool { parents.contains(url.path.lowercased()) }

    /// Orbit leaves its own files alone.
    static func isOwn(_ name: String) -> Bool { let n = name.lowercased(); return n == "orbit" || n.hasPrefix("com.kushal.orbit.") || n.hasPrefix("orbit.") }

    /// Adds one path to the item `key`, creating the item when needed. Returns false when the path may not be listed.
    @discardableResult
    func add(_ url: URL, group: String, key: String, title: String, subtitle: String? = nil, app: KnownApp? = nil, symbol: String? = nil,
             ticked: Bool, note: String? = nil, bytes: Int64? = nil, lastUsed: Date? = nil) -> Bool {
        guard let s = FS.info(url.path), !FS.isLink(s), !FS.isDataless(s), !Self.isOwn(url.lastPathComponent),
              !isCovered(url), !containsClaimed(url), policy.allows(url) else { return false }
        var ticked = ticked, note = note
        if let app, running.isRunning(app) {
            ticked = false; note = Self.join("\(app.name) is open. Quit it before removing this.", note)
        } else if running.isRunning(from: url) {
            ticked = false; note = Self.join("A program is running from here.", note)
        }
        reserve(url)
        append(PathEntry(url: url, bytes: bytes, isSelected: ticked, note: note), group: group, key: key, title: title, subtitle: subtitle, app: app, symbol: symbol, lastUsed: lastUsed)
        return true
    }
    /// Adds an entry as it is. Callers have already checked it.
    func append(_ entry: PathEntry, group: String, key: String, title: String, subtitle: String? = nil, app: KnownApp? = nil, symbol: String? = nil, lastUsed: Date? = nil) {
        let id = group + ":" + key
        if let i = position[id] { items[group]![i].paths.append(entry); return }
        position[id] = items[group, default: []].count
        items[group, default: []].append(ScanItem(id: id, title: title, subtitle: subtitle, iconURL: app?.url, symbol: symbol, paths: [entry], lastUsed: lastUsed))
    }
    func append(_ item: ScanItem, group: String) { items[group, default: []].append(item) }

    static func join(_ a: String, _ b: String?) -> String { b.map { a + " " + $0 } ?? a }
}
