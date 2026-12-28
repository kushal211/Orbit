import AppKit
import Foundation

struct KnownApp: Hashable, Sendable {
    let id: String, name: String, url: URL
    var aliases: Set<String> = []
}

/// Installed apps, used to give cache folders a name and an icon.
struct AppIndex: Sendable {
    private let byID: [String: KnownApp]
    private let byAlias: [String: KnownApp]

    init(apps: [KnownApp]) {
        var ids: [String: KnownApp] = [:], names: [String: KnownApp] = [:]
        for a in apps {
            if ids[a.id.lowercased()] == nil { ids[a.id.lowercased()] = a }
            for n in a.aliases.union([a.name]) where Self.plain(n).count > 1 && names[Self.plain(n)] == nil { names[Self.plain(n)] = a }
        }
        byID = ids; byAlias = names
    }

    static func installed(home: URL) -> AppIndex {
        var found: [KnownApp] = []
        func look(_ folder: URL, depth: Int) {
            for u in FS.children(folder) {
                if u.pathExtension.lowercased() == "app" {
                    guard let p = FS.plist(u.sub("Contents/Info.plist")), let id = p["CFBundleIdentifier"] as? String else { continue }
                    let names = ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"].compactMap { p[$0] as? String }
                    found.append(KnownApp(id: id, name: u.deletingPathExtension().lastPathComponent, url: u, aliases: Set(names)))
                } else if depth > 0, FS.isFolder(u) { look(u, depth: depth - 1) }
            }
        }
        for f in [URL(fileURLWithPath: "/Applications"), home.sub("Applications"), URL(fileURLWithPath: "/System/Applications")] { look(f, depth: 1) }
        return AppIndex(apps: found)
    }

    static func plain(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
    /// Looks like "com.company.app".
    static func isBundleID(_ s: String) -> Bool { s.split(separator: ".").count >= 3 && !s.contains(" ") }

    subscript(id: String) -> KnownApp? { byID[id.lowercased()] }

    /// The app a support or cache folder belongs to. Helpers such as "com.maker.app.helper" belong to "com.maker.app".
    func owner(of folder: String) -> KnownApp? {
        var id = folder.lowercased()
        for ext in [".plist", ".savedstate", ".binarycookies"] where id.hasSuffix(ext) { id = String(id.dropLast(ext.count)) }
        if let a = byID[id] { return a }
        if Self.isBundleID(id) {
            while let dot = id.lastIndex(of: ".") {
                id = String(id[..<dot])
                guard id.split(separator: ".").count >= 3 || byID[id] != nil else { return nil }
                if let a = byID[id] { return a }
            }
            return nil
        }
        return byAlias[Self.plain(folder)]
    }
}

/// Which programs are running, by the path of their executable. This also catches helpers without a window.
struct RunningPrograms: Sendable {
    let paths: [String], bundleIDs: Set<String>
    init(paths: [String], bundleIDs: Set<String> = []) {
        self.paths = paths.map { $0.lowercased() }; self.bundleIDs = Set(bundleIDs.map { $0.lowercased() })
    }

    static func current() -> RunningPrograms {
        let bytes = proc_listallpids(nil, 0)
        guard bytes > 0 else { return RunningPrograms(paths: []) }
        var pids = [pid_t](repeating: 0, count: Int(bytes) + 256)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4), out = Set<String>(), ids = Set<String>()
        for pid in pids.prefix(Int(max(0, n))) where pid > 0 {
            if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 { out.insert(String(cString: buffer)) }
        }
        for a in NSWorkspace.shared.runningApplications {
            if let p = a.bundleURL?.path { out.insert(p + "/") }
            if let id = a.bundleIdentifier { ids.insert(id) }
        }
        return RunningPrograms(paths: Array(out), bundleIDs: ids)
    }
    func isRunning(_ app: KnownApp) -> Bool { bundleIDs.contains(app.id.lowercased()) || isRunning(from: app.url) }
    /// True when a program is running from this file or from inside this folder.
    func isRunning(from url: URL) -> Bool {
        let p = url.path.lowercased(), real = FS.real(url.path)?.lowercased() ?? p
        return paths.contains { $0 == p || $0 == real || $0.hasPrefix(p + "/") || $0.hasPrefix(real + "/") }
    }
    func isRunning(named name: String) -> Bool { paths.contains { ($0 as NSString).lastPathComponent == name.lowercased() } }
}
