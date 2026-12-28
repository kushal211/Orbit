import Foundation
import Observation
import OrbitCore

@MainActor @Observable
public final class BackupModel {
    public enum Phase: Sendable { case picking, preparing, review, running(BackupProgress), done(BackupReport) }
    public private(set) var phase = Phase.picking
    public var isShowingRestore = false
    public private(set) var suggestions: [BackupItem] = []
    public private(set) var hasLoaded = false
    /// The folders Finder shows in Home. Library is hidden there, so it is not one of them.
    public private(set) var homeFolders: [BrowserEntry] = []
    public private(set) var choices: BackupChoices { didSet { settings.backupChoices = choices } }
    /// The folder that is open in the browser, and its content. Nil when it cannot be read.
    public private(set) var folder: String
    public private(set) var entries: [BrowserEntry]? = []
    /// Bytes by path, or by id for a suggestion. Missing until measured.
    public private(set) var sizes: [String: Int64] = [:]
    public var plan: BackupPlan?
    public var password = ""
    public var passwordAgain = ""
    /// Why the last step did not work.
    public var problem: String?
    /// Unfinished files from an earlier run.
    public private(set) var leftovers: [URL] = []

    /// The ticked item whose files are open while picking, by its id in `chosen`.
    public private(set) var viewing: String?
    /// Items whose files are open in the review.
    public private(set) var opened: Set<String> = []
    private var openFolders: Set<String> = []
    private var inside: [String: [BrowserEntry]] = [:]
    private var isFolder: [String: Bool] = [:]
    /// What was just taken out of the review, and the choices before that.
    public private(set) var lastRemoval: (title: String, before: BackupChoices)?
    /// The review is looked at again after a change.
    public private(set) var isUpdating = false
    /// Everything is saved and checked, and the ring closes.
    public private(set) var isFinishing = false
    static let finishTime = Duration.milliseconds(1_100)

    @ObservationIgnored private let provider: any BackupProviding
    @ObservationIgnored private let settings: OrbitSettings
    @ObservationIgnored let home: String
    /// True while a restore runs. Only one of the two may run.
    @ObservationIgnored var isOtherRunning: () -> Bool = { false }
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private var browsing = 0
    @ObservationIgnored private var measuresAll = false
    /// What each size was measured without, so a change measures again.
    @ObservationIgnored private var measured: [String: [String]] = [:]

    init(_ provider: any BackupProviding, settings: OrbitSettings, home: String = NSHomeDirectory()) {
        self.provider = provider; self.settings = settings; self.home = home; folder = home; choices = settings.backupChoices
    }

    // MARK: Picking

    /// - Parameter measuresAll: false without Full Disk Access, because looking into every folder would make macOS ask again and again.
    public func load(measuresAll: Bool) async {
        self.measuresAll = measuresAll
        suggestions = await provider.suggestions()
        homeFolders = (await provider.contents(of: home, showsHidden: false) ?? []).filter { $0.isFolder && $0.lockedReason == nil }
        hasLoaded = true
        await open(folder)
        await findLeftovers()
    }
    public func open(_ path: String) async {
        browsing += 1; let mine = browsing
        let e = await provider.contents(of: path, showsHidden: choices.showsHidden)
        guard mine == browsing else { return }
        folder = path; entries = e
        measure()
    }
    public func setShowsHidden(_ on: Bool) { choices.showsHidden = on; Task { await open(folder) } }
    /// The folders from the top down to the open one.
    public var trail: [(name: String, path: String)] {
        var out: [(String, String)] = [], p = folder
        while p != "/", !p.isEmpty {
            out.append((p == home ? "Home" : (p as NSString).lastPathComponent, p)); if p == home { break }
            p = (p as NSString).deletingLastPathComponent
        }
        if folder != home, !folder.hasPrefix(home + "/") { out.append(("Mac", "/")) }
        return out.reversed()
    }

    public func item(_ id: String) -> BackupItem? { suggestions.first { $0.id == id } }
    public func isTicked(_ i: BackupItem) -> ScanItem.Selection {
        if i.kind != .folder { return !choices.groups.contains(i.id) ? .none : choices.partsLeftOut(i.paths).isEmpty ? .all : .some }
        return i.paths.first.map(choices.state) ?? .none
    }
    public func toggle(_ i: BackupItem) {
        if i.kind == .folder { if let p = i.paths.first { choices.toggle(p) } }
        else { switch isTicked(i) { case .all: drop(i.id); case .some: choices.includeAllParts(i.paths); case .none: choices.groups.insert(i.id) } }
        edited()
    }
    /// Unticks a group. Ticking it again starts with all of it.
    private func drop(_ id: String) { choices.groups.remove(id); if let g = item(id) { choices.includeAllParts(g.paths) } }
    private func edited() {
        lastRemoval = nil
        if let v = viewing, !chosen.contains(where: { $0.id == v }) { viewing = nil }
        if case .review = phase { refresh() } else { measure() }
    }

    // MARK: Looking inside

    public struct PartRow: Identifiable, Hashable, Sendable {
        public let id: String, name: String, depth: Int, isFolder: Bool, isOpen: Bool, state: ScanItem.Selection
        /// Non-nil when another item decides about it.
        public var coveredBy: String?
    }
    private func roots(_ id: String) -> [String] { suggestions.first { $0.id == id && $0.kind == .group }?.paths ?? (choices.roots.contains(id) ? [id] : []) }
    private func isGroup(_ id: String) -> Bool { choices.groups.contains(id) }
    /// Certificates are entries of the keychain, not files to look at.
    public func canLookInside(_ id: String) -> Bool { !roots(id).isEmpty }

    public func view(_ id: String?) { viewing = id; if let id { Task { await lookInside(id) } } }
    public func toggleOpened(_ id: String) { if opened.remove(id) == nil { opened.insert(id); Task { await lookInside(id) } } }
    func lookInside(_ id: String) async {
        let r = roots(id)
        for p in r where isFolder[p] == nil { isFolder[p] = await provider.isFolder(p) }
        if r.count == 1, isFolder[r[0]] == true, !openFolders.contains(r[0]) { await openPart(r[0]) } else { measure() }
    }
    public func openPart(_ path: String) async {
        if openFolders.remove(path) != nil { return }
        inside[path] = await provider.contents(of: path, showsHidden: true)
        openFolders.insert(path); measure()
    }
    /// Nil when an open folder can be read.
    public func isUnreadable(_ path: String) -> Bool { openFolders.contains(path) && inside[path] == nil }

    /// The files of an item, as far as folders are open. A folder that is left out stays closed.
    public func parts(of id: String) -> [PartRow] {
        let group = isGroup(id)
        var out: [PartRow] = []
        func add(_ path: String, _ name: String, _ folder: Bool, _ depth: Int) {
            let other = group ? nil : coveredBy(path)
            let s: ScanItem.Selection = other != nil ? .all : group ? choices.partState(path) : choices.covers(path) ? choices.state(path) : .none
            let open = folder && other == nil && s != .none && openFolders.contains(path)
            out.append(PartRow(id: path, name: name, depth: depth, isFolder: folder && other == nil && s != .none, isOpen: open, state: s, coveredBy: other))
            if open { for e in inside[path] ?? [] { add(e.path, e.name, e.isFolder, depth + 1) } }
        }
        for r in roots(id) { add(r, tilde(r), isFolder[r] ?? false, 0) }
        return out
    }
    public func togglePart(_ row: PartRow, of id: String) {
        guard row.coveredBy == nil else { return }
        if isGroup(id) {
            choices.togglePart(row.id)
            if roots(id).allSatisfy({ choices.partState($0) == .none }) { drop(id) }
        } else { choices.toggle(row.id) }
        if choices.isEmpty, case .review = phase { back() } else { edited() }
    }
    private func without(_ path: String, _ id: String) -> [String] { isGroup(id) ? choices.partsLeftOut([path]) : choices.exclusions(under: path) }
    /// What is backed up of it, or all of it when it is left out. Nil until measured.
    public func size(_ row: PartRow, of id: String) -> Int64? { sizes[row.state == .some ? "part:" + row.id : row.id] }

    // MARK: AI agents

    /// Shows the list of agents in place of the files.
    public var isShowingAgents = false
    public var agents: [BackupItem] { suggestions.filter(\.isAgent) }
    /// The suggestions that have a tile of their own.
    public var otherSuggestions: [BackupItem] { suggestions.filter { !$0.isAgent } }
    public var agentState: ScanItem.Selection {
        let n = agents.filter { choices.groups.contains($0.id) }.count
        return n == 0 ? .none : n == agents.count ? .all : .some
    }
    public func toggleAgents() {
        let ids = agents.map(\.id)
        if agentState == .all { ids.forEach(drop) } else { choices.groups.formUnion(ids) }
        edited()
    }
    /// Nil until every agent is measured.
    public var agentBytes: Int64? {
        let all = agents.map { sizes[$0.id] }
        return all.isEmpty || all.contains(nil) ? nil : all.reduce(0) { $0 + ($1 ?? 0) }
    }

    /// A folder with parts left out counts as ticked, so ticking all does not undo that choice.
    private func isIncluded(_ e: BrowserEntry) -> Bool { coveredBy(e.path) != nil || choices.roots.contains(e.path) || choices.state(e.path) == .all }
    public var homeState: ScanItem.Selection {
        let n = homeFolders.filter(isIncluded).count
        return n == 0 ? (homeFolders.contains { choices.state($0.path) != .none } ? .some : .none) : n == homeFolders.count ? .all : .some
    }
    /// Ticks every folder in Home, or unticks them when all are ticked. Each one gets its own archive.
    public func toggleHome() {
        if homeState == .all {
            if choices.roots.contains(home) { choices.toggle(home) }
            for e in homeFolders where coveredBy(e.path) == nil && choices.state(e.path) != .none { if choices.state(e.path) != .all { choices.toggle(e.path) }; choices.toggle(e.path) }
        } else { for e in homeFolders where !isIncluded(e) { choices.toggle(e.path) } }
        measure()
    }
    /// Nil until every folder is measured.
    public var homeBytes: Int64? {
        let all = homeFolders.map { sizes[$0.path] }
        return all.isEmpty || all.contains(nil) ? nil : all.reduce(0) { $0 + ($1 ?? 0) }
    }
    /// Non-nil when a ticked suggestion already covers the path.
    public func coveredBy(_ path: String) -> String? {
        suggestions.first { g in g.kind == .group && choices.groups.contains(g.id) && g.paths.contains { path == $0 || path.hasPrefix($0 + "/") } }?.title
    }
    public func toggle(_ e: BrowserEntry) { if e.lockedReason == nil, coveredBy(e.path) == nil { choices.toggle(e.path); measure() } }
    /// Ticks things that were dragged in.
    public func add(_ urls: [URL]) {
        for u in urls where u.isFileURL {
            let p = u.standardizedFileURL.path
            if BackupChoices.wholePlaces.contains(p) { problem = "\(p) cannot be backed up as a whole. Open it below and tick what is inside."; continue }
            if coveredBy(p) == nil, choices.state(p) != .all { choices.toggle(p) }
        }
        measure()
    }
    public func setSaveFolder(_ u: URL) { choices.folder = u.path; problem = nil; Task { await findLeftovers() } }
    private func findLeftovers() async { leftovers = if let f = choices.folder { await provider.leftovers(in: URL(fileURLWithPath: f)) } else { [] } }

    public struct Chosen: Identifiable, Hashable, Sendable { public let id: String, title: String, detail: String, bytes: Int64?, leftOut: Int }
    /// What the backup will hold, one row for each archive.
    public var chosen: [Chosen] {
        let groups = suggestions.filter { $0.kind != .folder && choices.groups.contains($0.id) }.map { g in
            Chosen(id: g.id, title: g.title, detail: g.kind == .certificates ? "Login keychain" : g.paths.count == 1 ? tilde(g.paths[0]) : countText(g.paths.count, "location"), bytes: g.kind == .certificates ? nil : sizes[g.id], leftOut: choices.partsLeftOut(g.paths).count)
        }
        return groups + choices.roots.filter { coveredBy($0) == nil }.map { r in
            Chosen(id: r, title: r == home ? "Home" : (r as NSString).lastPathComponent, detail: tilde(r), bytes: sizes[key(r)], leftOut: choices.exclusions(under: r).count)
        }
    }
    public func remove(_ c: Chosen) {
        take(c.id); edited()
    }
    private func take(_ id: String) { if isGroup(id) { drop(id) } else { if choices.state(id) != .all { choices.toggle(id) }; choices.toggle(id) } }
    public func tilde(_ p: String) -> String { p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p }
    public var chosenBytes: Int64 { chosen.reduce(0) { $0 + ($1.bytes ?? 0) } }
    public var isMeasuring: Bool { chosen.contains { $0.bytes == nil && $0.id != "certificates" } }
    /// Suggested folders share their size with the browser.
    private func key(_ path: String) -> String { choices.exclusions(under: path).isEmpty ? path : "part:" + path }
    public func size(_ i: BackupItem) -> Int64? { i.kind == .folder ? i.paths.first.flatMap { sizes[$0] } : sizes[i.id] }

    private func measure() {
        measuring?.cancel()
        var jobs: [(key: String, paths: [String], without: [String])] = []
        for g in suggestions where g.kind == .group && choices.groups.contains(g.id) {
            let without = choices.partsLeftOut(g.paths)
            jobs.append((g.id, g.paths.filter { !without.contains($0) }, without))
        }
        for r in choices.roots {
            let without = choices.exclusions(under: r)
            jobs.append((key(r), [r], without))
        }
        for id in opened.union(viewing.map { [$0] } ?? []).sorted() {
            for row in parts(of: id) where measuresAll || row.state != .none {
                if row.state == .some { jobs.append(("part:" + row.id, [row.id], without(row.id, id))) } else { jobs.append((row.id, [row.id], [])) }
            }
        }
        if measuresAll {
            for g in suggestions where g.kind == .group && !choices.groups.contains(g.id) { jobs.append((g.id, g.paths, [])) }
            for g in suggestions where g.kind == .folder { jobs.append((g.paths[0], g.paths, [])) }
            for e in entries ?? [] where e.lockedReason == nil { jobs.append((e.path, [e.path], [])) }
        }
        jobs.removeAll { measured[$0.key] == $0.without }
        for j in jobs { sizes[j.key] = nil }
        measuring = Task { [provider] in
            // Shown together a few times a second, so a folder with thousands of files does not redraw for each one.
            var ready: [String: (Int64, [String])] = [:], shown = ContinuousClock.now
            @MainActor func show() { for (k, v) in ready { sizes[k] = v.0; measured[k] = v.1 }; ready = [:]; shown = .now }
            for j in jobs where measured[j.key] != j.without && ready[j.key] == nil {
                let b = await provider.measure(j.paths, excluding: j.without)
                if Task.isCancelled { return }
                ready[j.key] = (b, j.without)
                if ContinuousClock.now - shown > .milliseconds(150) { show() }
            }
            show()
        }
    }

    // MARK: Review

    public func prepare() {
        guard case .picking = phase else { return }
        problem = nil; phase = .preparing; measuring?.cancel(); opened = []; lastRemoval = nil
        let c = choices
        preparing = Task { [provider] in
            do {
                let p = try await provider.prepare(c)
                if Task.isCancelled { return }
                plan = p; password = ""; passwordAgain = ""; phase = .review
            } catch { if !Task.isCancelled { problem = error.localizedDescription; phase = .picking; measure() } }
        }
    }
    /// The id in `chosen` for something in the plan.
    public func chosenID(_ i: BackupPlanItem) -> String { i.item.kind == .folder ? i.item.paths.first ?? i.id : i.id }
    /// Takes an item out of the backup that is about to start.
    public func removeFromReview(_ i: BackupPlanItem) {
        guard case .review = phase else { return }
        let before = choices, id = chosenID(i)
        take(id); opened.remove(id)
        if chosen.isEmpty { back(); return }
        edited(); lastRemoval = (i.item.title, before)
    }
    public func undoRemoval() { guard case .review = phase, let l = lastRemoval else { return }; choices = l.before; edited() }
    public func dismissRemoval() { lastRemoval = nil }
    /// Looks at the files again after a change, so every number and warning stays exact.
    private func refresh() {
        preparing?.cancel(); isUpdating = true
        let c = choices
        preparing = Task { [provider] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                var p = try await provider.prepare(c)
                guard !Task.isCancelled, let old = plan else { return }
                p.leftOut = old.leftOut.intersection(p.earlier.map(\.path)); p.leavesOutCloudFiles = old.leavesOutCloudFiles && p.cloudFiles > 0
                plan = p; isUpdating = false
                if !opened.isEmpty { measure() }
            } catch { if !Task.isCancelled { back(); problem = error.localizedDescription } }
        }
    }
    /// Back to picking, from everywhere but a run.
    public func back() {
        if isRunning { return }
        preparing?.cancel(); plan = nil; isUpdating = false; lastRemoval = nil; opened = []; password = ""; passwordAgain = ""; phase = .picking
        // Files may have changed since.
        measured = [:]; measure()
        Task { await findLeftovers() }
    }
    public func toggleLeftOut(_ e: EarlierBackup) { if plan?.leftOut.remove(e.path) == nil { plan?.leftOut.insert(e.path) } }
    public func leaveOutAllEarlier(_ on: Bool) { if let p = plan { plan?.leftOut = on ? Set(p.earlier.map(\.path)) : [] } }
    /// Why the backup cannot start, or nil.
    public var blockedBecause: String? {
        guard let p = plan else { return "" }
        if isOtherRunning() { return "A restore is running. Wait until it has finished." }
        if isUpdating { return "Checking the files again." }
        if p.needsPassword { if password.isEmpty { return "Enter a password for the certificates." }; if password != passwordAgain { return "The two passwords are not the same." } }
        return nil
    }
    public func start() {
        guard case .review = phase, let p = plan, blockedBecause == nil else { return }
        let word = p.needsPassword ? password : nil
        password = ""; passwordAgain = ""; lastRemoval = nil; phase = .running(BackupProgress(count: p.items.count))
        Task { [provider] in
            for await e in provider.run(p, password: word) {
                switch e {
                case .progress(let x): phase = .running(x)
                case .finished(let r):
                    if r.isComplete { isFinishing = true; phase = .running(BackupProgress(index: p.items.count, count: p.items.count, step: .checking, fraction: 1)); try? await Task.sleep(for: Self.finishTime); isFinishing = false }
                    plan = nil; phase = .done(r)
                }
            }
            if isRunning { phase = .done(BackupReport(results: [], wasStopped: true)) }
        }
    }
    public func stop() { if isRunning, !isFinishing { provider.stop() } }
    public var isRunning: Bool { if case .running = phase { true } else { false } }
    var busyFraction: Double? { switch phase { case .running(let p): p.fraction; case .preparing: 0.1; default: nil } }
}
