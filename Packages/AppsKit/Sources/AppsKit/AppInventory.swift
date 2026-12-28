import AppKit
import Foundation
import OrbitCore

/// A component inside an app bundle that has its own identifier.
struct EmbeddedBundle: Sendable, Hashable { var url: URL, id: String, team: String?, isLoginItem: Bool }

/// Everything known about one installed app that helps decide which files are its own.
struct AppFacts: Sendable, Hashable {
    var app: InstalledApp
    /// Resolved path, used for comparisons.
    var realPath: String
    var isSystem = false
    var id: String?
    var team: String?
    /// Lowercased names the app uses for folders.
    var names: Set<String> = []
    /// The last word of the identifier. Apps that were renamed often keep using it: ChatGPT stores its data under "Codex".
    var idName: String?
    var executables: Set<String> = []
    /// Identifiers of embedded parts that clearly belong to this app.
    var ownParts: Set<String> = []
    /// Identifiers of embedded parts that other software may ship too.
    var looseParts: Set<String> = []
    var groups: Set<String> = []
    var loginItems: [URL] = []
    /// False when the app claims an Apple identifier without Apple's signature.
    var idIsTrusted = true

    var allIDs: Set<String> { ownParts.union(looseParts).union(id.map { [$0] } ?? []) }
    var certainIDs: Set<String> { ownParts.union(idIsTrusted ? id.map { [$0] } ?? [] : []) }
}

enum Processes {
    /// Resolved executable path by process id.
    static func executables() -> [pid_t: String] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard got > 0 else { return [:] }
        var out: [pid_t: String] = [:], buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(Int(got)) where pid > 0 {
            if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 { out[pid] = String(cString: buf) }
        }
        return out
    }
}

struct AppInventory: Sendable {
    let env: AppsEnvironment

    static func infoURL(of app: URL) -> URL? {
        // The second and third forms are iPhone and iPad apps on Apple silicon.
        ["Contents/Info.plist", "WrappedBundle/Info.plist", "Info.plist"].map { app.appending(path: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
    static func info(of app: URL) -> [String: Any]? { infoURL(of: app).flatMap { PropertyList.read($0) } }

    struct Found: Sendable { var url: URL, isSystem: Bool }
    /// Every app bundle in the configured folders. `isComplete` is false when a main folder could not be read.
    func discover() -> (apps: [Found], isComplete: Bool) {
        var out: [Found] = [], seen = Set<String>(), complete = true
        func add(_ url: URL, system: Bool) {
            let real = Paths.real(url.path)
            guard FileManager.default.fileExists(atPath: real), seen.insert(real.lowercased()).inserted else { return }
            let isSystem = system || real.hasPrefix("/System/")
            out.append(Found(url: Paths.isLink(url.path) ? URL(fileURLWithPath: real, isDirectory: true) : url, isSystem: isSystem))
        }
        func walk(_ folder: URL, depth: Int, system: Bool) {
            guard !Task.isCancelled else { complete = false; return }
            guard let names = Paths.names(in: folder) else {
                if Paths.exists(folder.path) { complete = false }
                return
            }
            for n in names where !n.hasPrefix(".") {
                let u = folder.appending(path: n)
                if n.lowercased().hasSuffix(".app") { add(u, system: system); continue }
                var isDir: ObjCBool = false
                guard depth < 4, !Paths.isLink(u.path), FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue,
                      u.pathExtension.isEmpty || !["framework", "bundle", "plugin", "photoslibrary"].contains(u.pathExtension.lowercased()) else { continue }
                walk(u, depth: depth + 1, system: system)
            }
        }
        // The first folder must exist: without it nothing can be said about what is installed.
        if let main = env.applicationFolders.first, !Paths.exists(main.path) { complete = false }
        for f in env.applicationFolders { walk(f, depth: 0, system: false) }
        for f in env.protectedFolders { walk(f, depth: 0, system: true) }
        return (out, complete)
    }

    /// App names inside Homebrew cask records, lowercased, mapped to the cask name.
    func casks() -> [String: String] {
        var out: [String: String] = [:]
        for room in env.caskrooms {
            for token in Paths.names(in: room) ?? [] where !token.hasPrefix(".") {
                let meta = room.appending(path: token).appending(path: ".metadata")
                for version in Paths.names(in: meta) ?? [] {
                    let v = meta.appending(path: version)
                    for stamp in Paths.names(in: v) ?? [] {
                        let base = v.appending(path: stamp).appending(path: "Casks")
                        if let d = try? Data(contentsOf: base.appending(path: token + ".json")) {
                            for a in Self.appNames(json: d) { out[a.lowercased()] = token }
                        } else if let s = try? String(contentsOf: base.appending(path: token + ".rb"), encoding: .utf8) {
                            for a in Self.appNames(ruby: s) { out[a.lowercased()] = token }
                        }
                    }
                }
            }
        }
        return out
    }
    static func appNames(json: Data) -> [String] {
        guard let d = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let parts = d["artifacts"] as? [[String: Any]] else { return [] }
        return parts.flatMap { part -> [String] in
            guard let list = part["app"] as? [Any] else { return [] }
            // {"target": "New name.app"} replaces the original name.
            if let t = list.compactMap({ ($0 as? [String: Any])?["target"] as? String }).first { return [(t as NSString).lastPathComponent] }
            return list.compactMap { ($0 as? String).map { ($0 as NSString).lastPathComponent } }
        }
    }
    static func appNames(ruby: String) -> [String] {
        ruby.split(separator: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("app \"") else { return nil }
            let quoted = t.split(separator: "\"", omittingEmptySubsequences: false)
            guard quoted.count > 1 else { return nil }
            return ((t.contains("target:") && quoted.count > 3 ? String(quoted[3]) : String(quoted[1])) as NSString).lastPathComponent
        }
    }

    static func mainExecutable(of app: URL, info: [String: Any]?) -> String? {
        guard let name = info?["CFBundleExecutable"] as? String, !name.isEmpty, let i = infoURL(of: app) else { return nil }
        let base = i.deletingLastPathComponent()
        let u = base.lastPathComponent == "Contents" ? base.appending(path: "MacOS").appending(path: name) : base.appending(path: name)
        return Paths.real(u.path)
    }
    static func isRunning(_ app: URL, info: [String: Any]? = nil, processes: [pid_t: String]? = nil) -> Bool {
        // A launcher that only links to a tool elsewhere is not open because that tool runs.
        guard let exe = mainExecutable(of: app, info: info ?? self.info(of: app))?.lowercased(), Paths.isInside(exe, Paths.real(app.path)) else { return false }
        return (processes ?? Processes.executables()).values.contains { $0.lowercased() == exe }
    }

    func list(policy: RemovalPolicy) async -> (apps: [InstalledApp], isComplete: Bool) {
        let found = discover(), casks = casks(), running = Processes.executables()
        let apps = await parallelMap(found.apps, limit: 6) { f -> InstalledApp in
            let info = Self.info(of: f.url), sign = f.isSystem ? Signing(kind: .apple) : env.signing(f.url)
            let id = (info?["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let file = f.url.lastPathComponent
            var source: InstalledApp.Source = switch sign.kind {
            case .apple: .apple
            case .appStore: .appStore
            case .developer: .identifiedDeveloper
            case .none: .unknown
            }
            if source == .identifiedDeveloper, ["Contents/_MASReceipt/receipt", "Wrapper/iTunesMetadata.plist"].contains(where: { Paths.exists(f.url.appending(path: $0).path) }) { source = .appStore }
            if casks[file.lowercased()] != nil, source != .apple, source != .appStore { source = .homebrew }
            var reason: String?
            if f.isSystem { reason = "Part of macOS, so it cannot be removed." }
            else if Paths.real(Bundle.main.bundlePath) == Paths.real(f.url.path) || file.lowercased() == "orbit.app" || (id?.lowercased().hasPrefix("com.kushal.orbit.") ?? false) { reason = "This is Orbit." }
            else {
                do { try policy.check(f.url) } catch let r as RemovalRefusal { reason = r.message } catch { reason = error.localizedDescription }
            }
            var a = InstalledApp(name: file.lowercased().hasSuffix(".app") ? String(file.dropLast(4)) : file, bundleID: id,
                                version: (info?["CFBundleShortVersionString"] as? String) ?? (info?["CFBundleVersion"] as? String),
                                url: f.url, appBytes: 0, lastOpened: env.lastOpened(f.url), source: source,
                                isRunning: Self.isRunning(f.url, info: info, processes: running), protectedReason: reason)
            a.isSystem = f.isSystem
            if !f.isSystem { a.signature = sign.signature }
            a.copyright = (info?["NSHumanReadableCopyright"] as? String).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
            return a
        }
        return (apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, found.isComplete)
    }

    // MARK: Facts

    /// Names that say nothing about which app a folder belongs to.
    static let vagueNames: Set<String> = ["app", "apps", "electron", "helper", "launcher", "main", "applet", "droplet", "java", "python", "updater", "update", "installer",
        "setup", "agent", "library", "caches", "cache", "preferences", "logs", "data", "config", "local", "share", "bin", "temp", "tmp", "test", "default", "user", "users",
        "apple", "system", "desktop", "documents", "downloads", "containers", "ssh", "trash", "metadata", "homebrew", "crashreporter", "wrapper", "stub", "run", "start", "unity",
        "shared", "common", "mac", "macos", "osx", "client", "service", "daemon", "group"]

    func facts(for app: InstalledApp) -> AppFacts {
        let real = Paths.real(app.url.path), info = Self.info(of: app.url)
        let system = real.hasPrefix("/System/") || env.protectedFolders.contains { Paths.isInside(real, Paths.real($0.path)) }
        var f = AppFacts(app: app, realPath: real, isSystem: system)
        let rawNames = [app.name, info?["CFBundleName"] as? String, info?["CFBundleDisplayName"] as? String, info?["CFBundleExecutable"] as? String]
        f.names = Set(rawNames.compactMap { $0?.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { $0.count >= 3 && !Self.vagueNames.contains($0) && !$0.contains("/") && !$0.hasPrefix(".") })
        f.executables = Set([app.name, info?["CFBundleExecutable"] as? String].compactMap { $0?.lowercased() }.filter { !$0.isEmpty })
        if let raw = (info?["CFBundleIdentifier"] as? String ?? app.bundleID)?.lowercased(), BundleID.isValid(raw) {
            f.id = raw
            if let n = raw.split(separator: ".").last.map(String.init), n.count >= 4, !Self.vagueNames.contains(n), !f.names.contains(n) { f.idName = n }
        }
        guard !system else { return f }

        let sign = env.signing(app.url)
        f.team = sign.team
        let fromApple = sign.kind == .apple || (sign.kind == .appStore && f.id.map(BundleID.isApple) == true)
        if let id = f.id, (BundleID.isApple(id) && !fromApple) || BundleID.isGeneric(id) { f.idIsTrusted = false }
        f.groups = Set(sign.groups.map { $0.lowercased() })

        for part in embedded(in: app.url) {
            f.groups.formUnion(env.signing(part.url).groups.map { $0.lowercased() })
            if part.isLoginItem { f.loginItems.append(part.url) }
            guard BundleID.isValid(part.id), part.id != f.id else { continue }
            if belongs(part.id, team: part.team, to: f, fromApple: fromApple) { f.ownParts.insert(part.id) }
            else if !BundleID.isApple(part.id) { f.looseParts.insert(part.id) }
        }
        // Privileged helpers are named by the app itself.
        var helpers = Set(((info?["SMPrivilegedExecutables"] as? [String: Any])?.keys).map(Array.init) ?? [])
        helpers.formUnion((Paths.names(in: app.url.appending(path: "Contents/Library/LaunchServices")) ?? []).filter { !$0.hasPrefix(".") })
        for h in helpers.map({ $0.lowercased() }) where BundleID.isValid(h) {
            if belongs(h, team: f.team, to: f, fromApple: fromApple) { f.ownParts.insert(h) } else if !BundleID.isApple(h) { f.looseParts.insert(h) }
        }
        if !fromApple { f.groups = f.groups.filter { !BundleID.isApple($0) } }
        return f
    }

    private func belongs(_ part: String, team: String?, to f: AppFacts, fromApple: Bool) -> Bool {
        guard f.idIsTrusted, let id = f.id, !BundleID.isGeneric(part) else { return false }
        if BundleID.isChild(part, of: id) { return true }
        if BundleID.isApple(part) { return false }
        if let t = f.team { return team == t }
        return BundleID.vendorPrefix(id) != nil && BundleID.vendorPrefix(id) == BundleID.vendorPrefix(part)
    }

    /// Helper apps, extensions and services inside a bundle. Looks only where macOS lets them live.
    func embedded(in app: URL) -> [EmbeddedBundle] {
        var out: [EmbeddedBundle] = [], budget = 4000
        let kinds: Set<String> = ["app", "appex", "xpc", "systemextension", "dext"]
        let skipped: Set<String> = ["_CodeSignature", "Headers", "PrivateHeaders", "Modules", "Resources", "SharedSupport"]
        func note(_ u: URL, login: Bool) {
            guard let id = Self.info(of: u)?["CFBundleIdentifier"] as? String else { return }
            out.append(EmbeddedBundle(url: u, id: id.lowercased(), team: env.signing(u).team, isLoginItem: login))
        }
        func walk(_ folder: URL, depth: Int, login: Bool, flat: Bool = false) {
            guard budget > 0, !Task.isCancelled, let names = Paths.names(in: folder) else { return }
            budget -= 1
            for n in names where !n.hasPrefix(".") && !skipped.contains(n) {
                let u = folder.appending(path: n), ext = (n as NSString).pathExtension.lowercased()
                if ["lproj", "dylib", "plist", "json", "js", "png", "icns", "strings", "nib", "pak", "bin", "car"].contains(ext) || Paths.isLink(u.path) { continue }
                if kinds.contains(ext) {
                    note(u, login: login)
                    if depth < 8 { contents(u, depth: depth + 1) }
                } else if !flat, depth < 8 {
                    var d: ObjCBool = false
                    if FileManager.default.fileExists(atPath: u.path, isDirectory: &d), d.boolValue { walk(u, depth: depth + 1, login: login) }
                }
            }
        }
        func contents(_ bundle: URL, depth: Int) {
            let c = bundle.appending(path: "Contents")
            for n in ["MacOS", "Frameworks", "PlugIns", "XPCServices", "Extensions", "Helpers", "Applications"] { walk(c.appending(path: n), depth: depth, login: false) }
            walk(c.appending(path: "Library/LoginItems"), depth: depth, login: true)
            for n in ["Library/SystemExtensions", "Library/LaunchServices", "Library/QuickLook", "Library/Spotlight", "Library/Helpers"] { walk(c.appending(path: n), depth: depth, login: false) }
            walk(c.appending(path: "Resources"), depth: depth, login: false, flat: true)
        }
        contents(app, depth: 0)
        for n in ["WrappedBundle/PlugIns", "WrappedBundle/Extensions"] { walk(app.appending(path: n), depth: 1, login: false) }
        return out
    }
}
