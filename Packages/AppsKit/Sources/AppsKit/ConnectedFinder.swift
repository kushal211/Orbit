import Foundation
import OrbitCore

/// Decides which files belong to one app.
///
/// certain   ticked: an exact identifier, a declared group, or a launch job that starts a program inside the app
/// uncertain unticked with a note: a name, a vendor or the start of an identifier
/// shared    shown only: another installed app uses it too, so selecting everything can never include it
struct ConnectedFinder: Sendable {
    enum Match: Equatable, Sendable { case certain, uncertain(String), shared(String), display(String) }
    enum Kind: Sendable { case data, code, info }
    struct Hit: Sendable { var url: URL, match: Match, kind: Kind }

    let target: AppFacts
    let others: [AppFacts]
    let snapshot: LibrarySnapshot
    let env: AppsEnvironment
    let policy: RemovalPolicy
    /// Other apps by identifier, by folder name and by developer, so thousands of files can be checked quickly.
    private let byID: [String: [AppFacts]]
    private let byName: [String: [AppFacts]]
    private let siblings: [AppFacts]

    init(target: AppFacts, installed: [AppFacts], snapshot: LibrarySnapshot, env: AppsEnvironment, policy: RemovalPolicy) {
        self.target = target; self.snapshot = snapshot; self.env = env; self.policy = policy
        var rest = installed.filter { $0.realPath.lowercased() != target.realPath.lowercased() }
        // A second copy elsewhere, for example in Downloads, uses the same data.
        if let id = target.id, target.idIsTrusted {
            for u in env.locate(target.app.bundleID ?? id) {
                let real = Paths.real(u.path)
                guard Paths.exists(real), !Paths.isInTrash(real), real.lowercased() != target.realPath.lowercased(), !Paths.isInside(real, target.realPath),
                      !rest.contains(where: { $0.realPath.lowercased() == real.lowercased() }),
                      (try? u.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly != true || real.hasPrefix("/System/") else { continue }
                let a = InstalledApp(name: "the copy at " + PathEntry(url: u, isSelected: false).displayPath, bundleID: id, version: nil, url: u, appBytes: 0,
                                     lastOpened: nil, source: .unknown, isRunning: false, protectedReason: nil)
                rest.append(AppFacts(app: a, realPath: real, id: id))
            }
        }
        others = rest
        byID = rest.reduce(into: [:]) { d, a in for i in a.allIDs { d[i, default: []].append(a) } }
        byName = rest.reduce(into: [:]) { d, a in for n in a.names { d[n, default: []].append(a) } }
        let prefix = target.id.flatMap(BundleID.vendorPrefix)
        siblings = rest.filter { o in
            (target.team != nil && o.team == target.team) || (prefix != nil && o.id.flatMap(BundleID.vendorPrefix) == prefix)
        }
    }

    private var name: String { target.app.name }
    private func label(_ a: AppFacts) -> String {
        guard a.app.name.lowercased() == name.lowercased() else { return a.app.name }
        return "the copy at " + PathEntry(url: a.app.url, isSelected: false).displayPath
    }
    private func shared(_ with: [AppFacts]) -> Match { .shared("Also used by \(list(with)), so it stays.") }
    private func list(_ apps: [AppFacts]) -> String {
        var seen = Set<String>()
        let n = apps.map(label).filter { seen.insert($0).inserted }.sorted()
        return n.count > 3 ? n.prefix(3).joined(separator: ", ") + " and \(n.count - 3) more" : n.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
    private func owners(of id: String) -> [AppFacts] { byID[id] ?? [] }
    /// The other apps whose identifier is the closest one above `child`, with the length of that identifier.
    private func nearest(above child: String) -> (length: Int, apps: [AppFacts]) {
        var p = child
        while let dot = p.lastIndex(of: ".") {
            p = String(p[..<dot])
            if let a = byID[p], BundleID.isChild(child, of: p) { return (p.count, a) }
        }
        return (0, [])
    }
    static func longest(_ ids: Set<String>, above child: String) -> Int {
        ids.filter { BundleID.isChild(child, of: $0) }.map(\.count).max() ?? 0
    }

    /// Classifies something named by an identifier. Nil means it has nothing to do with this app.
    func classify(id raw: String, allowVendor: Bool = true) -> Match? {
        let id = raw.lowercased(), rivals = owners(of: id)
        if target.certainIDs.contains(id) { return rivals.isEmpty ? .certain : shared(rivals) }
        if target.allIDs.contains(id) {
            if !rivals.isEmpty { return shared(rivals) }
            if BundleID.isApple(id) { return nil }
            return .uncertain("\(name) contains a part with this identifier, but other software may use it too.")
        }
        guard rivals.isEmpty, BundleID.isValid(id) else { return nil }
        // The most specific identifier wins, so data of com.a.app.pro never counts as data of com.a.app.
        let mine = Self.longest(target.certainIDs, above: id)
        let (best, theirs) = nearest(above: id)
        if best > mine { return nil }
        if mine > 0 {
            if best == mine { return shared(theirs) }
            // Squirrel, a common updater, keeps its files under the app identifier plus this suffix.
            if id.hasSuffix(".shipit"), target.certainIDs.contains(String(id.dropLast(7))) { return .certain }
            return .uncertain("The name starts with the identifier of \(name), but it could be a separate product.")
        }
        guard allowVendor, target.idIsTrusted, !BundleID.isApple(id), let v = target.id.flatMap(BundleID.vendorPrefix), id == v || id.hasPrefix(v + ".") else { return nil }
        return vendor()
    }
    private func vendor() -> Match {
        let s = siblings
        return s.isEmpty ? .uncertain("Matched by developer only. It may belong to other software from the same developer.")
            : .shared("From the same developer as \(list(s)), so it stays.")
    }

    /// Classifies a shared container or its preference file.
    func classify(group raw: String) -> Match? {
        let g = raw.lowercased(), rivals = others.filter { $0.groups.contains(g) }
        let split = BundleID.splitTeam(raw), rest = BundleID.withoutGroup(split?.rest ?? raw).lowercased()
        if BundleID.isApple(rest), !target.groups.contains(g) { return nil }
        if target.groups.contains(g) {
            if !rivals.isEmpty { return shared(rivals) }
            // Anyone can write a group into a signature, so a foreign team or identifier is not proof.
            if let split, split.team != target.team { return .uncertain("The group belongs to a different developer team.") }
            let mine = target.certainIDs.contains(rest) ? rest.count : Self.longest(target.certainIDs, above: rest)
            let above = nearest(above: rest), named = !owners(of: rest).isEmpty ? owners(of: rest) : above.length > mine ? above.apps : []
            return named.isEmpty ? .certain : shared(named)
        }
        guard rivals.isEmpty else { return nil }
        if let split {
            guard split.team == target.team else { return nil }
            switch classify(id: rest, allowVendor: false) {
            case .some(let m): return m
            case nil:
                if !owners(of: rest).isEmpty || nearest(above: rest).length > 0 { return nil }
                return vendor()
            }
        }
        switch classify(id: rest) {
        case .certain where raw.lowercased().hasPrefix("group."): return .certain
        case let m: return m
        }
    }

    /// Classifies a folder that carries a plain name.
    func classify(name raw: String) -> Match? {
        let n = raw.lowercased()
        if target.idIsTrusted, n == target.idName {
            let rivals = others.filter { $0.names.contains(n) || $0.idName == n }
            return rivals.isEmpty ? .uncertain("Named after the identifier of \(name). Check that it belongs to it.") : shared(rivals)
        }
        guard target.names.contains(n) else { return nil }
        return byNameOnly(byName[n] ?? [], key: n, "Matched by name only. Check that it belongs to \(name).")
    }
    /// The app that carries the exact name on disk may offer the folder, unticked, even if another app uses that name internally.
    private func byNameOnly(_ rivals: [AppFacts], key: String, _ note: String) -> Match {
        if rivals.isEmpty { return .uncertain(note) }
        if key == name.lowercased(), !rivals.contains(where: { $0.app.name.lowercased() == key }) {
            return .uncertain("Matched by name only. \(list(rivals)) may use it too, so check before you remove it.")
        }
        return shared(rivals)
    }

    private func isInsideTarget(_ p: String) -> Bool { Paths.isInside(p, target.app.url.path) || Paths.isInside(Paths.real(p), target.realPath) }

    func classify(job j: LaunchJob) -> Match? {
        let ids = ([j.label].compactMap { $0 } + [j.url.deletingPathExtension().lastPathComponent]).map { $0.lowercased() }
        let rivalPrograms = others.filter { o in j.programs.contains { Paths.isInside($0, o.app.url.path) || Paths.isInside(Paths.real($0), o.realPath) } }
        if let first = j.programs.first, isInsideTarget(first) { return rivalPrograms.isEmpty ? .certain : shared(rivalPrograms) }
        if !rivalPrograms.isEmpty { return nil }
        if j.programs.contains(where: isInsideTarget) { return .uncertain("It mentions a file inside \(name), but starts a different program.") }
        // A helper installed for this app.
        for p in j.programs.prefix(1) where Paths.isInside(p, env.library.appending(path: "PrivilegedHelperTools").path) {
            if let m = classify(id: (p as NSString).lastPathComponent, allowVendor: false) { return m }
        }
        let owned = j.owners.filter { target.certainIDs.contains($0) }
        if !owned.isEmpty {
            let rivals = others.filter { o in j.owners.contains { o.allIDs.contains($0) } }
            return rivals.isEmpty ? .certain : shared(rivals)
        }
        if j.owners.contains(where: { !owners(of: $0).isEmpty }) { return nil }
        for id in ids { if let m = classify(id: id) { return m } }
        return nil
    }

    func classify(report r: CrashReport) -> Match? {
        if let id = r.id {
            guard target.certainIDs.contains(id) else { return nil }
            let rivals = owners(of: id)
            return rivals.isEmpty ? .certain : shared(rivals)
        }
        let n = r.name.lowercased()
        guard target.executables.contains(n), !AppInventory.vagueNames.contains(n) else { return nil }
        let rivals = others.filter { $0.executables.contains(n) }
        return rivals.isEmpty ? .uncertain("Matched by name only. Check that it belongs to \(name).") : shared(rivals)
    }

    // MARK: Collecting

    func hits() -> [Hit] {
        var out: [Hit] = [], seen = Set<String>()
        func add(_ u: URL, _ m: Match?, _ kind: Kind) {
            guard let m, seen.insert(u.path.lowercased()).inserted else { return }
            out.append(Hit(url: u, match: m, kind: kind))
        }
        for e in snapshot.entries {
            var m: Match?
            switch e.place {
            case .groupContainers: m = classify(group: e.key)
            case .scripts, .preferences, .byHost:
                let looksLikeGroup = BundleID.splitTeam(e.key) != nil || e.key.lowercased().hasPrefix("group.") || target.groups.contains(e.key.lowercased())
                m = looksLikeGroup ? classify(group: e.key) : classify(id: e.key)
            default: m = classify(id: e.key)
            }
            let owned = !owners(of: e.key.lowercased()).isEmpty
            if m == nil, !owned, [.support, .caches, .logs, .preferences].contains(e.place) {
                m = classify(name: e.key)
                if m == nil, e.place != .preferences { vendorFolder(e, add: add) }
            }
            add(e.url, m, .data)
        }
        for u in Paths.names(in: env.home.appending(path: "Library/Application Support/CrashReporter")) ?? [] {
            guard let i = u.lastIndex(of: "_"), u.lowercased().hasSuffix(".plist") else { continue }
            add(env.home.appending(path: "Library/Application Support/CrashReporter").appending(path: u), classify(name: String(u[..<i])), .data)
        }
        for r in snapshot.reports { add(r.url, classify(report: r), .data) }
        for u in snapshot.userCaches {
            switch classify(id: u.lastPathComponent, allowVendor: false) {
            case .some(let m):
                // Browsers keep a clone of themselves here while they run.
                add(u, u.pathExtension == "code_sign_clone" ? .uncertain("A temporary copy of \(name). It shares its space with the app, so removing it frees little.") : m, .data)
            case nil: break
            }
        }
        dotFolders(add: add)
        if target.idIsTrusted, target.id == "com.apple.dt.xcode" {
            let dev = env.home.appending(path: "Library/Developer")
            for n in Paths.names(in: dev) ?? [] where ["Xcode", "CoreSimulator", "XCPGDevices", "XCTestDevices", "CoreDevice", "DVTDownloads"].contains(n) {
                add(dev.appending(path: n), .uncertain(n == "Xcode" ? "Build data, archives and your Xcode settings. Command line builds use it too." : "Simulators and device support. Command line builds use them too."), .data)
            }
        }
        for j in snapshot.jobs { add(j.url, classify(job: j), .code) }
        for h in snapshot.helpers { add(h, classify(id: h.lastPathComponent), .code) }
        for p in snapshot.plugIns { add(p.url, p.id.flatMap { classify(id: $0, allowVendor: false) } ?? (p.id.map { owners(of: $0).isEmpty } ?? true ? classify(name: p.name) : nil), .code) }
        for r in snapshot.receipts {
            switch classify(id: r.deletingPathExtension().lastPathComponent, allowVendor: false) {
            case .certain, .uncertain: add(r, .display("Installer record kept by macOS. Shown for information."), .info)
            default: break
            }
        }
        for l in target.loginItems { add(l, .display("Login item inside the app. It goes when the app is removed."), .info) }
        // Never list a folder and something inside it twice.
        let folders = Set(out.map { $0.url.path.lowercased() })
        return out.filter { h in
            if h.kind == .info { return true }
            var p = (h.url.path.lowercased() as NSString).deletingLastPathComponent
            while p.count > 1 { if folders.contains(p) { return false }; p = (p as NSString).deletingLastPathComponent }
            return true
        }
    }

    /// "Application Support/Vendor/App" is offered on its own. The vendor folder is listed only when no such folder is found.
    private func vendorFolder(_ e: LibrarySnapshot.Entry, add: (URL, Match?, Kind) -> Void) {
        guard target.idIsTrusted, let id = target.id, let v = BundleID.vendorName(id), e.key.lowercased() == v else { return }
        var short = target.names
        for n in target.names where n.hasPrefix(v + " ") { short.insert(String(n.dropFirst(v.count + 1))) }
        short = short.filter { $0.count >= 3 && !AppInventory.vagueNames.contains($0) }
        var found = false
        for c in Paths.names(in: e.url) ?? [] {
            let k = c.lowercased()
            if let m = classify(id: k, allowVendor: false) { add(e.url.appending(path: c), m, .data); found = true; continue }
            guard short.contains(k) else { continue }
            let rivals = others.filter { o in o.names.contains(k) || (siblings.contains(o) && o.names.contains(v + " " + k)) }
            add(e.url.appending(path: c), rivals.isEmpty ? .uncertain("Matched by developer and name. Check that it belongs to \(name).") : shared(rivals), .data)
            found = true
        }
        guard !found else { return }
        let named = byName[v] ?? []
        add(e.url, named.isEmpty ? vendor() : shared(named), .data)
    }

    /// A command with this name that is installed separately, not one that only opens the app.
    private func hasOwnTool(_ name: String) -> Bool {
        ([env.home.appending(path: ".local/bin")] + env.toolFolders).contains { f in
            let p = f.appending(path: name).path
            return Paths.exists(p) && !isInsideTarget(p)
        }
    }

    private func dotFolders(add: (URL, Match?, Kind) -> Void) {
        func variants(_ names: Set<String>) -> Set<String> {
            Set(names.flatMap { [$0, $0.replacingOccurrences(of: " ", with: "-"), $0.replacingOccurrences(of: " ", with: "")] })
        }
        let mine = variants(target.names)
        for (folder, dotted) in [("", true), (".config", false), (".cache", false), (".local/share", false)] {
            let base = folder.isEmpty ? env.home : env.home.appending(path: folder)
            for n in Paths.names(in: base) ?? [] {
                guard !dotted || n.hasPrefix(".") else { continue }
                let k = (dotted ? String(n.dropFirst()) : n).lowercased()
                guard mine.contains(k), !AppInventory.vagueNames.contains(k) else { continue }
                // ~/.claude belongs to the claude command, not to the app of the same name.
                if hasOwnTool(k) { add(base.appending(path: n), .shared("Used by the \(k) command line tool, so it stays."), .data); continue }
                let rivals = others.filter { variants($0.names).contains(k) }
                add(base.appending(path: n), byNameOnly(rivals, key: k, "Matched by name only. Command line tools may use it too."), .data)
            }
        }
    }

    // MARK: Building the item

    static func entry(_ u: URL, bytes: Int64?, selected: Bool, removable: Bool, note: String?, policy: RemovalPolicy) -> PathEntry {
        guard removable else { return PathEntry(url: u, bytes: bytes, isSelected: false, isRemovable: false, note: note) }
        do { try policy.check(u); return PathEntry(url: u, bytes: bytes, isSelected: selected, note: note) }
        catch { return PathEntry(url: u, bytes: bytes, isSelected: false, isRemovable: false, note: (error as? RemovalRefusal)?.message ?? error.localizedDescription) }
    }
    /// Size of a path, or nil when reading it would need a permission the app does not have.
    static func size(_ u: URL, env: AppsEnvironment) -> Int64? {
        let lib = env.home.appending(path: "Library").path
        if !env.canReadContainers(), ["Containers", "Group Containers", "Cookies"].contains(where: { Paths.isInside(u.path, lib + "/" + $0) }) { return nil }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue, !Paths.isLink(u.path), Paths.names(in: u) == nil { return nil }
        return FileSizer.allocatedBytes(of: u)
    }
    /// Why a size is missing.
    static func noSize(_ u: URL, env: AppsEnvironment) -> String {
        !env.canReadContainers() && Paths.isInside(u.path, env.home.path) ? "Its size cannot be read without Full Disk Access." : "Its size could not be read."
    }

    /// `certainOnly` leaves out everything that needs a closer look.
    func entries(data: Bool, code: Bool, certainOnly: Bool = false) async -> [PathEntry] {
        let wanted = hits().filter { h in
            if certainOnly, h.match != .certain { return false }
            return h.kind == .data ? data : code
        }
        let built = await parallelMap(wanted, limit: 4) { h -> (Int, PathEntry) in
            let bytes = h.kind == .info ? nil : Self.size(h.url, env: env)
            func make(_ order: Int, selected: Bool, removable: Bool, _ note: String?) -> (Int, PathEntry) {
                let n = [note, bytes == nil && h.kind != .info ? Self.noSize(h.url, env: env) : nil].compactMap { $0 }.joined(separator: " ")
                return (order, Self.entry(h.url, bytes: bytes, selected: selected, removable: removable, note: n.isEmpty ? nil : n, policy: policy))
            }
            switch h.match {
            case .certain:
                let holdsDocuments = ["Containers", "Group Containers"].contains { Paths.isInside(h.url.path, env.home.appending(path: "Library").path + "/" + $0) }
                return make(0, selected: true, removable: true, holdsDocuments ? "Holds everything saved in the app, such as chats, documents or databases." : nil)
            case .uncertain(let n): return make(1, selected: false, removable: true, n)
            case .shared(let n): return make(2, selected: false, removable: false, n)
            case .display(let n): return make(3, selected: false, removable: false, n)
            }
        }
        // Things that vanished meanwhile are left out.
        return built.filter { $0.1.identity != nil }.sorted { ($0.0, $0.1.url.path) < ($1.0, $1.1.url.path) }.map(\.1)
    }
}
