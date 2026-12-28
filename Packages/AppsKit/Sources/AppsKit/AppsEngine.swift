import AppKit
import Foundation
import OrbitCore

/// Lists, uninstalls, resets and updates apps. Reading never changes anything; removal goes through SafeRemover only.
public final class AppsEngine: AppsProviding {
    public var section: SectionID { .applications }
    private let env: AppsEnvironment
    private let policy: RemovalPolicy
    private let inventory: AppInventory
    private let memory = Memory()

    /// Apps not opened for this long are listed as unused.
    static let unusedAfter: TimeInterval = 182 * 86400
    static let largeFrom: Int64 = 1_000_000_000
    static let updateTask = "update-app"

    public init(environment: AppsEnvironment = .live, policy: RemovalPolicy = RemovalPolicy()) {
        env = environment; self.policy = policy; inventory = AppInventory(env: environment)
    }

    private actor Memory {
        struct Stamp: Hashable { var path: String, identity: FileIdentity?, modified: Date? }
        private var sizes: [Stamp: (bytes: Int64, at: Date)] = [:]
        private var facts: [Stamp: AppFacts] = [:]
        private var updates: [String: UpdateResult.Found] = [:]
        nonisolated static func stamp(_ u: URL) -> Stamp {
            Stamp(path: u.path, identity: FileIdentity(path: u.path), modified: AppInventory.infoURL(of: u).flatMap { Paths.modified($0.path) })
        }
        func size(_ s: Stamp) -> Int64? { sizes[s].flatMap { Date().timeIntervalSince($0.at) < 300 ? $0.bytes : nil } }
        func keep(size: Int64, _ s: Stamp) { sizes[s] = (size, Date()) }
        func facts(_ s: Stamp) -> AppFacts? { facts[s] }
        func keep(facts f: AppFacts, _ s: Stamp) { facts[s] = f }
        func keep(updates r: UpdateResult) { updates = Dictionary(r.found.map { ($0.update.app.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        func update(_ path: String) -> UpdateResult.Found? { updates[path] }
        func forgetSizes() { sizes = [:] }
    }

    private func size(_ u: URL) async -> Int64 {
        let s = Memory.stamp(u)
        if let b = await memory.size(s) { return b }
        let b = FileSizer.allocatedBytes(of: u)
        if !Task.isCancelled { await memory.keep(size: b, s) }
        return b
    }
    private func facts(_ a: InstalledApp) async -> AppFacts {
        let s = Memory.stamp(a.url)
        if let f = await memory.facts(s), f.app.name == a.name { return f }
        let f = inventory.facts(for: a)
        if !Task.isCancelled { await memory.keep(facts: f, s) }
        return f
    }
    /// Everything needed to compare one app with all others.
    private func survey(_ apps: [InstalledApp]? = nil) async -> (facts: [AppFacts], snapshot: LibrarySnapshot, isComplete: Bool) {
        var list = apps ?? [], complete = inventory.discover().isComplete
        if apps == nil { (list, complete) = await inventory.list(policy: policy) }
        async let snapshot = LibrarySnapshot.read(env)
        let f = await parallelMap(list, limit: 6) { await self.facts($0) }
        return (f, await snapshot, complete && !Task.isCancelled)
    }

    // MARK: All apps

    public func installedApps() -> AsyncStream<[InstalledApp]> {
        AsyncStream { out in
            let work = Task.detached(priority: .userInitiated) { [self] in
                var apps = await inventory.list(policy: policy).apps
                if Task.isCancelled { out.finish(); return }
                for i in apps.indices { if let b = await memory.size(Memory.stamp(apps[i].url)) { apps[i].appBytes = b } }
                out.yield(apps)
                let todo = apps.indices.filter { apps[$0].appBytes == 0 }
                var last = Date()
                await withTaskGroup(of: (Int, Int64).self) { group in
                    var next = 0
                    func add() {
                        guard next < todo.count, !Task.isCancelled else { return }
                        let i = todo[next], u = apps[i].url
                        next += 1
                        group.addTask { (i, await self.size(u)) }
                    }
                    for _ in 0..<4 { add() }
                    while let (i, b) = await group.next() {
                        apps[i].appBytes = b; add()
                        if Date().timeIntervalSince(last) > 0.2, !Task.isCancelled { out.yield(apps); last = Date() }
                    }
                }
                if Task.isCancelled { out.finish(); return }
                out.yield(apps)
                // Then the files each app keeps elsewhere, which are often far larger than the app itself.
                let s = await survey(apps), mine = apps.indices.filter { apps[$0].protectedReason == nil }
                last = Date()
                await withTaskGroup(of: (Int, Int64).self) { group in
                    var next = 0
                    func add() {
                        guard next < mine.count, !Task.isCancelled else { return }
                        let i = mine[next], a = apps[i]
                        next += 1
                        group.addTask {
                            let item = await self.connected(a, facts: s.facts, snapshot: s.snapshot)
                            return (i, item.paths.reduce(0) { $0 + ($1.isRemovable && $1.url.path != a.url.path ? $1.bytes ?? 0 : 0) })
                        }
                    }
                    for _ in 0..<3 { add() }
                    while let (i, b) = await group.next() {
                        apps[i].dataBytes = b; add()
                        if Date().timeIntervalSince(last) > 0.4, !Task.isCancelled { out.yield(apps); last = Date() }
                    }
                }
                if !Task.isCancelled { out.yield(apps) }
                out.finish()
            }
            out.onTermination = { _ in work.cancel() }
        }
    }

    // MARK: Connected files

    public func connectedItem(for app: InstalledApp) async -> ScanItem {
        if let reason = protection(of: app) { return await blocked(app, id: "app:", reason: reason) }
        let s = await survey()
        return await connected(app, facts: s.facts, snapshot: s.snapshot)
    }

    public func resetItem(for app: InstalledApp) async -> ScanItem {
        if let reason = protection(of: app) { return ScanItem(id: "reset:" + app.url.path, title: app.name, iconURL: app.url, protectedReason: reason) }
        let s = await survey(), mine = await facts(app)
        let finder = ConnectedFinder(target: mine, installed: s.facts, snapshot: s.snapshot, env: env, policy: policy)
        return ScanItem(id: "reset:" + app.url.path, title: app.name, subtitle: "Settings and data only. The app stays.", iconURL: app.url,
                        paths: await finder.entries(data: true, code: false), lastUsed: app.lastOpened)
    }

    private func protection(of app: InstalledApp) -> String? {
        if let r = app.protectedReason { return r }
        if Paths.real(app.url.path).hasPrefix("/System/") { return "Part of macOS, so it cannot be removed." }
        do { try policy.check(app.url); return nil } catch { return (error as? RemovalRefusal)?.message ?? error.localizedDescription }
    }
    private func blocked(_ app: InstalledApp, id: String, reason: String) async -> ScanItem {
        ScanItem(id: id + app.url.path, title: app.name, subtitle: subtitle(app), iconURL: app.url,
                 paths: [PathEntry(url: app.url, bytes: await size(app.url), isSelected: false, isRemovable: false, note: reason)], lastUsed: app.lastOpened, protectedReason: reason)
    }
    private func subtitle(_ a: InstalledApp) -> String? {
        let parts = [a.version.map { "Version \($0)" }, a.isRunning ? "Open now" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    private func connected(_ app: InstalledApp, facts all: [AppFacts], snapshot: LibrarySnapshot, prefix: String = "app:", certainOnly: Bool = false) async -> ScanItem {
        let finder = ConnectedFinder(target: await facts(app), installed: all, snapshot: snapshot, env: env, policy: policy)
        let bundle = PathEntry(url: app.url, bytes: await size(app.url), isSelected: true)
        return ScanItem(id: prefix + app.url.path, title: app.name, subtitle: subtitle(app), iconURL: app.url,
                        paths: [bundle] + (await finder.entries(data: true, code: true, certainOnly: certainOnly)), lastUsed: app.lastOpened)
    }

    // MARK: Leftovers and updates

    public func leftovers() async -> [ScanItem] {
        let s = await survey()
        return await leftovers(s.facts, s.snapshot, isComplete: s.isComplete)
    }
    private func leftovers(_ facts: [AppFacts], _ snapshot: LibrarySnapshot, isComplete: Bool) async -> [ScanItem] {
        // Without a full list of installed apps, living data could look abandoned.
        guard isComplete, !facts.isEmpty else { return [] }
        return await LeftoverFinder(installed: facts, snapshot: snapshot, env: env, policy: policy).find()
    }

    public func updates() async -> [AppUpdate] {
        let r = await UpdateChecker(env: env).check(await inventory.list(policy: policy).apps)
        if !Task.isCancelled { await memory.keep(updates: r) }
        return r.found.map(\.update)
    }

    // MARK: Quit

    public func quit(_ app: InstalledApp) async -> Bool {
        let info = AppInventory.info(of: app.url)
        if Orbit.isDryRun { return !AppInventory.isRunning(app.url, info: info) }
        let real = Paths.real(app.url.path)
        for (pid, path) in Processes.executables() where Paths.isInside(path, real) {
            // Only real apps, which includes menu bar helpers, get the normal request to quit.
            NSRunningApplication(processIdentifier: pid)?.terminate()
        }
        for _ in 0..<50 {
            if !AppInventory.isRunning(app.url, info: info) { return true }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
        }
        return !AppInventory.isRunning(app.url, info: info)
    }

    // MARK: Scan

    public func scan(progress: @escaping ProgressHandler) async throws -> ScanReport {
        progress(ScanProgress(fraction: 0, step: "Installed apps"))
        var (apps, complete) = await inventory.list(policy: policy)
        try Task.checkCancellation()
        let names = apps.count
        let sizes = await withTaskGroup(of: (Int, Int64).self) { group in
            var out = [Int64](repeating: 0, count: names), next = 0, done = 0
            func add() {
                guard next < names, !Task.isCancelled else { return }
                let i = next, u = apps[i].url
                next += 1
                group.addTask { (i, await self.size(u)) }
            }
            for _ in 0..<4 { add() }
            while let (i, b) = await group.next() {
                out[i] = b; done += 1
                progress(ScanProgress(fraction: 0.35 * Double(done) / Double(max(names, 1)), step: "App sizes", currentPath: apps[i].url.path))
                add()
            }
            return out
        }
        for i in apps.indices { apps[i].appBytes = sizes[i] }
        try Task.checkCancellation()

        progress(ScanProgress(fraction: 0.36, step: "Connected files"))
        let s = await survey(apps)
        complete = complete && s.isComplete
        let own = apps.filter { $0.protectedReason == nil }, now = Date()
        let unused = own.filter { a in
            guard !a.isRunning else { return false }
            if let d = a.lastOpened { return now.timeIntervalSince(d) > Self.unusedAfter }
            // No record of being opened only counts when the app has been here for long.
            return env.dateAdded(a.url).map { now.timeIntervalSince($0) > Self.unusedAfter } ?? false
        }
        let unusedIDs = Set(unused.map(\.id))
        let large = own.filter { $0.appBytes >= Self.largeFrom && !unusedIDs.contains($0.id) }.sorted { $0.appBytes > $1.appBytes }

        var totals: [String: Int64] = [:]
        func items(_ list: [InstalledApp], group: String, from: Double, span: Double) async throws -> [ScanItem] {
            var out: [ScanItem] = []
            for (n, a) in list.enumerated() {
                try Task.checkCancellation()
                progress(ScanProgress(fraction: from + span * Double(n) / Double(list.count), step: "Connected files", currentPath: a.url.path, bytesFound: totals.values.reduce(0, +), groupBytes: totals))
                // Whole apps are never ticked for the user, and only certain files are offered here.
                var i = await connected(a, facts: s.facts, snapshot: s.snapshot, prefix: group + ":", certainOnly: true)
                i.setSelected(false)
                if group == "unused" { i.subtitle = a.lastOpened == nil ? "No record of being opened" : "Not opened in 6 months" }
                out.append(i); totals[group, default: 0] += i.totalBytes
            }
            return out
        }
        let unusedItems = try await items(unused, group: "unused", from: 0.45, span: 0.15).sorted { $0.totalBytes > $1.totalBytes }
        let largeItems = try await items(large, group: "large", from: 0.6, span: 0.1)

        progress(ScanProgress(fraction: 0.7, step: "Leftovers", bytesFound: totals.values.reduce(0, +), groupBytes: totals))
        let left = await leftovers(s.facts, s.snapshot, isComplete: complete)
        try Task.checkCancellation()
        totals["leftovers"] = left.reduce(0) { $0 + $1.totalBytes }

        let found = totals
        progress(ScanProgress(fraction: 0.8, step: "Updates", bytesFound: found.values.reduce(0, +), groupBytes: found))
        let up = await UpdateChecker(env: env).check(apps) { f, step in
            progress(ScanProgress(fraction: 0.8 + 0.19 * f, step: "Updates: \(step)", bytesFound: found.values.reduce(0, +), groupBytes: found))
        }
        try Task.checkCancellation()
        await memory.keep(updates: up)
        let updateItems = up.found.map { f in
            ScanItem(id: "update:" + f.update.app.id, title: f.update.app.name, subtitle: updateText(f), iconURL: f.update.app.url,
                     paths: [PathEntry(url: f.update.app.url, isSelected: false, isRemovable: false)], action: .task(Self.updateTask), lastUsed: f.update.app.lastOpened)
        }

        var notices: [String] = []
        if !complete { notices.append("Some app folders could not be read, so leftovers were not searched.") }
        if !env.canReadContainers() { notices.append("Sizes of some app data are missing. Turn on Full Disk Access to see them.") }
        if !s.snapshot.unreadable.isEmpty { notices.append(s.snapshot.unreadable.count == 1 ? "1 folder could not be read." : "\(s.snapshot.unreadable.count) folders could not be read.") }
        if !up.failed.isEmpty { notices.append("Updates could not be checked for \(short(up.failed)).") }
        if !up.unclear.isEmpty { notices.append("The App Store lists a newer version of \(short(up.unclear)), but not whether it is for Mac. Check in the App Store.") }
        if up.unknownCount > 0 { notices.append(up.unknownCount == 1 ? "1 app does not share update information." : "\(up.unknownCount) apps do not share update information.") }
        progress(ScanProgress(fraction: 1, step: "Done", bytesFound: found.values.reduce(0, +), groupBytes: found))
        return ScanReport(section: .applications, groups: [
            ScanGroup(id: "unused", title: "Unused apps", subtitle: "Not opened in 6 months", symbol: "moon.zzz", items: unusedItems),
            ScanGroup(id: "large", title: "Large apps", subtitle: "1 GB or more on this Mac", symbol: "square.stack.3d.up", items: largeItems),
            ScanGroup(id: "leftovers", title: "Leftovers", subtitle: "Files from apps that are no longer installed", symbol: "shippingbox", items: left),
            ScanGroup(id: "updates", title: "Updates", subtitle: "Newer versions are available", symbol: "arrow.down.circle", unit: .count, items: updateItems),
        ], notices: notices)
    }
    private func short(_ names: [String]) -> String {
        let n = names.sorted()
        return n.count > 3 ? n.prefix(3).joined(separator: ", ") + " and \(n.count - 3) more" : n.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
    private func updateText(_ f: UpdateResult.Found) -> String {
        let v = "\(f.update.app.version ?? "Unknown version") to \(f.update.newVersion)"
        return switch f.origin {
        case .sparkle: v + ". Opens the developer's download."
        case .appStore: v + ". Opens the App Store."
        case .homebrew: v + ". Installs with Homebrew."
        }
    }

    // MARK: Perform

    public func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome {
        var out = ActionOutcome(wasDryRun: Orbit.isDryRun)
        var removals: [ScanItem] = []
        let running = Processes.executables()
        for i in items where i.protectedReason == nil && i.selection != .none {
            guard case .trashPaths = i.action else { continue }
            if let app = Self.appURL(of: i), AppInventory.isRunning(app, processes: running) {
                out.failures.append(.init(name: i.title, reason: "It is open. Quit it first, then try again."))
            } else { removals.append(i) }
        }
        if !removals.isEmpty {
            var gone = Set<String>()
            let count = Double(removals.count)
            for (n, item) in removals.enumerated() {
                if Task.isCancelled { out.failures.append(.init(name: "Remaining items", reason: "Stopped before they were removed.")); break }
                let before = out.bytes
                let r = await Self.remove(item, gone: gone, remover: remover) { p in
                    var p = p
                    p.fraction = (Double(n) + (p.fraction ?? 0)) / count; p.bytesFound += before
                    progress(p)
                }
                gone.formUnion(r.trashed.map { $0.original.path.lowercased() })
                out.merge(r)
            }
            await memory.forgetSizes()
        }
        for i in items where i.protectedReason == nil && i.isTaskSelected && i.action == .task(Self.updateTask) {
            if Task.isCancelled { break }
            progress(ScanProgress(step: "Updating \(i.title)"))
            await update(i, into: &out)
        }
        return out
    }
    /// The app goes first. When it has to stay, for example because the password was not given, its settings and data stay too.
    private static func remove(_ item: ScanItem, gone: Set<String>, remover: SafeRemover, progress: ProgressHandler) async -> ActionOutcome {
        var rest = item, out = ActionOutcome(wasDryRun: Orbit.isDryRun)
        // The user may have ticked one shared folder under two apps.
        for i in rest.paths.indices where gone.contains(rest.paths[i].url.path.lowercased()) { rest.paths[i].isSelected = false }
        if let app = appURL(of: item)?.standardizedFileURL.path, let b = rest.paths.firstIndex(where: { $0.url.path == app && $0.isSelected && $0.isRemovable }) {
            var bundle = rest
            bundle.paths = [rest.paths[b]]
            out = await remover.trash([bundle], progress: progress)
            guard out.failures.isEmpty else {
                out.failures = out.failures.map { .init(name: item.title, reason: $0.reason + " Its other files were left in place.") }
                return out
            }
            rest.paths.remove(at: b)
        }
        guard rest.selection != .none else { return out }
        out.merge(await remover.trash([rest], progress: progress))
        return out
    }
    static func appURL(of i: ScanItem) -> URL? {
        for p in ["app:", "reset:", "unused:", "large:"] where i.id.hasPrefix(p) { return URL(fileURLWithPath: String(i.id.dropFirst(p.count)), isDirectory: true) }
        return nil
    }

    private func update(_ item: ScanItem, into out: inout ActionOutcome) async {
        func fail(_ why: String) { out.failures.append(.init(name: item.title, reason: why)) }
        guard let f = await memory.update(String(item.id.dropFirst("update:".count))) else { return fail("Check for updates again first.") }
        if Orbit.isDryRun { out.completedTasks.append("\(item.title): nothing was changed (dry run)"); return }
        switch f.origin {
        case .sparkle, .appStore:
            guard let u = f.update.downloadURL else { return fail("The developer gives no download address.") }
            if await env.open(u) { out.completedTasks.append(f.origin == .appStore ? "Opened \(item.title) in the App Store" : "Opened the download for \(item.title)") }
            else { fail("The download could not be opened.") }
        case .homebrew(let token):
            guard let brew = env.brew else { return fail("Homebrew was not found.") }
            if AppInventory.isRunning(f.update.app.url) { return fail("It is open. Quit it first, then try again.") }
            let r = await Command.run(brew, ["upgrade", "--cask", "--greedy", token], environment: UpdateChecker.brewEnvironment(env), timeout: 1800)
            if let r, r.status == 0, !r.timedOut { out.completedTasks.append("Updated \(item.title) with Homebrew") }
            else if r?.timedOut == true { fail("Homebrew took too long and was stopped.") }
            else { fail("Homebrew could not update it. Try \"brew upgrade --cask \(token)\" in Terminal to see why.") }
        }
    }
}
