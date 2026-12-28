import Foundation
import Observation
import OrbitCore

@MainActor @Observable
public final class AppsModel {
    public enum Tab: String, CaseIterable, Sendable, Identifiable {
        case all, unused, large, leftovers, updates
        public var id: String { rawValue }
        public var title: String { switch self { case .all: "All apps"; case .unused: "Unused"; case .large: "Large"; case .leftovers: "Leftovers"; case .updates: "Updates" } }
    }
    public enum Phase: Equatable, Sendable { case browsing, preparing, quitting(String), working, done }
    public enum LoadState: Equatable, Sendable { case idle, loading, loaded }

    @ObservationIgnored let provider: any AppsProviding
    @ObservationIgnored let remover: SafeRemover
    @ObservationIgnored let settings: OrbitSettings

    public private(set) var apps: [InstalledApp] = []
    public private(set) var appsState = LoadState.idle
    public private(set) var leftovers: [ScanItem] = []
    public private(set) var leftoversState = LoadState.idle
    public private(set) var updates: [AppUpdate] = []
    public private(set) var updatesState = LoadState.idle
    public internal(set) var phase = Phase.browsing
    public private(set) var progress = ScanProgress(step: "")
    public private(set) var outcome: ActionOutcome?
    public private(set) var outcomeTitle = ""
    public private(set) var restoreFailures: [ActionFailure] = []
    public private(set) var undoExpired = false

    public var tab = Tab.all { didSet { if oldValue != tab { refilter(); loadTab() } } }
    public var query = "" { didSet { if oldValue != query { refilter() } } }
    public var sort = ItemSort.size { didSet { refilter() } }
    public var showsSystemApps: Bool { get { settings.showsSystemApps } set { settings.showsSystemApps = newValue; refilter() } }
    /// All apps, without those of macOS when they are hidden.
    public var counted: [InstalledApp] { showsSystemApps ? apps : apps.filter { !$0.isSystem } }
    public var systemAppCount: Int { apps.count { $0.isSystem } }
    /// Apps shown for the current tab, search and sort.
    public private(set) var visible: [InstalledApp] = []
    public private(set) var visibleLeftovers: [ScanItem] = []
    public private(set) var selection: Set<String> = []
    public private(set) var expanded: Set<String> = []
    /// Connected files by app id, loaded when a row is opened.
    public private(set) var connected: [String: ScanItem] = [:]
    public private(set) var loadingConnected: Set<String> = []

    @ObservationIgnored var onUpdates: (() -> Void)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var leftoversTask: Task<Void, Never>?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    public static let unusedMonths = 6
    public static let largeBytes: Int64 = 1_000_000_000

    init(provider: any AppsProviding, remover: SafeRemover, settings: OrbitSettings) {
        self.provider = provider; self.remover = remover; self.settings = settings
    }

    // MARK: Loading

    public func loadIfNeeded() { if appsState == .idle { reload() } }

    public func reload() {
        loadTask?.cancel()
        appsState = .loading
        let provider = provider
        loadTask = Task {
            for await list in provider.installedApps() {
                if Task.isCancelled { return }
                apps = list
                let ids = Set(list.map(\.id))
                selection.formIntersection(ids); expanded.formIntersection(ids)
                refilter()
            }
            if !Task.isCancelled { appsState = .loaded }
        }
    }

    public func refreshAll() {
        connected = [:]; expanded = []
        leftoversState = .idle; updatesState = .idle
        reload(); loadTab()
    }

    private func loadTab() {
        if tab == .leftovers { loadLeftovers() }
        if tab == .updates { loadUpdates() }
    }

    func loadLeftovers() {
        guard leftoversState == .idle else { return }
        leftoversState = .loading
        let provider = provider
        leftoversTask = Task {
            let r = await provider.leftovers()
            leftovers = r.map { SectionModel.applyIgnored($0, settings.ignoredPaths) }
            leftoversState = .loaded; refilter()
        }
    }
    func loadUpdates() {
        guard updatesState == .idle else { return }
        updatesState = .loading
        let provider = provider
        updatesTask = Task { updates = await provider.updates(); updatesState = .loaded; onUpdates?() }
    }
    /// For Smart Care: a fresh answer, however many callers wait for it.
    func updatesNow() async -> [AppUpdate] {
        if updatesState == .loaded { updatesState = .idle }
        loadUpdates(); await updatesTask?.value
        return updates
    }

    private func refilter() {
        let q = query.trimmingCharacters(in: .whitespaces)
        let cutoff = Calendar.current.date(byAdding: .month, value: -Self.unusedMonths, to: Date()) ?? .distantPast
        var r = counted.filter { a in
            switch tab {
            // Unknown dates are never guessed to be unused, and built-in apps cannot be removed.
            case .unused: guard a.protectedReason == nil, let d = a.lastOpened, d < cutoff else { return false }
            case .large: guard a.totalBytes >= Self.largeBytes else { return false }
            default: break
            }
            return q.isEmpty || a.name.localizedCaseInsensitiveContains(q) || a.bundleID?.localizedCaseInsensitiveContains(q) == true
        }
        func byName(_ a: InstalledApp, _ b: InstalledApp) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        switch sort {
        case .size: r.sort { $0.totalBytes == $1.totalBytes ? byName($0, $1) : $0.totalBytes > $1.totalBytes }
        case .name: r.sort(by: byName)
        case .lastUsed: r.sort { ($0.lastOpened ?? .distantPast) == ($1.lastOpened ?? .distantPast) ? byName($0, $1) : ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
        }
        visible = r
        visibleLeftovers = leftovers.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) || $0.paths.contains { $0.url.path.localizedCaseInsensitiveContains(q) } }
            .sorted { sort == .name ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : $0.totalBytes > $1.totalBytes }
    }

    /// Apps whose last use is not recorded; the Unused tab mentions them instead of guessing.
    public var unknownDateCount: Int { apps.filter { $0.protectedReason == nil && $0.lastOpened == nil }.count }

    // MARK: Selection

    public func toggle(_ app: InstalledApp) {
        guard app.protectedReason == nil else { return }
        if selection.remove(app.id) == nil { selection.insert(app.id) }
    }
    public func clearSelection() {
        selection = []
        for i in leftovers.indices { leftovers[i].setSelected(false) }
        refilter()
    }
    public func selectAllVisible() {
        if tab == .leftovers {
            let ids = Set(visibleLeftovers.map(\.id))
            for i in leftovers.indices where ids.contains(leftovers[i].id) { leftovers[i].setSelected(true) }
            refilter()
        } else { selection.formUnion(visible.filter { $0.protectedReason == nil }.map(\.id)) }
    }
    public var selectedApps: [InstalledApp] { apps.filter { selection.contains($0.id) } }
    public var selectedBytes: Int64 {
        if tab == .leftovers { return leftovers.reduce(0) { $0 + $1.selectedBytes } }
        return selectedApps.reduce(0) { $0 + (connected[$1.id]?.selectedBytes ?? $1.appBytes) }
    }
    public var selectedLeftovers: [ScanItem] { leftovers.filter { $0.selection != .none } }

    public var selectionText: String {
        let n = tab == .leftovers ? selectedLeftovers.count : selection.count
        let what = tab == .leftovers ? countText(n, "leftover") : countText(n, "app")
        return selectedBytes > 0 ? "\(what) selected, \(ByteText.string(selectedBytes))" : "\(what) selected"
    }

    public func toggleLeftover(_ id: String) {
        guard let i = leftovers.firstIndex(where: { $0.id == id }) else { return }
        leftovers[i].setSelected(leftovers[i].selection != .all); refilter()
    }
    public func toggleLeftoverPath(_ id: String, _ path: String) {
        guard let i = leftovers.firstIndex(where: { $0.id == id }), let p = leftovers[i].paths.firstIndex(where: { $0.id == path }), leftovers[i].paths[p].isRemovable else { return }
        leftovers[i].paths[p].isSelected.toggle(); refilter()
    }

    public func toggleExpanded(_ id: String) {
        if expanded.remove(id) != nil { return }
        expanded.insert(id)
        if let app = apps.first(where: { $0.id == id }), connected[id] == nil, !loadingConnected.contains(id) { Task { _ = await loadConnected(app) } }
    }
    private func loadConnected(_ app: InstalledApp) async -> ScanItem {
        if let c = connected[app.id] { return c }
        loadingConnected.insert(app.id)
        let raw = await provider.connectedItem(for: app)
        loadingConnected.remove(app.id)
        // Someone else may have finished first, and the user may have ticked things since.
        if let c = connected[app.id] { return c }
        let item = SectionModel.applyIgnored(raw, settings.ignoredPaths)
        connected[app.id] = item
        return item
    }
    /// Ticks every file that can go, including the ones matched by name only, or goes back to the app's own safe choice.
    public func selectAllPaths(_ app: String) {
        guard var item = connected[app] else { return }
        item.setSelected(true); connected[app] = item
    }
    public func toggleConnectedPath(_ app: String, _ path: String) {
        guard var item = connected[app], item.protectedReason == nil, let p = item.paths.firstIndex(where: { $0.id == path }), item.paths[p].isRemovable else { return }
        item.paths[p].isSelected.toggle(); connected[app] = item
    }

    // MARK: Act

    func prepareUninstall(_ list: [InstalledApp]) async -> ReviewModel? {
        await prepare(list, kind: .uninstall) { await self.loadConnected($0) }
    }
    func prepareReset(_ app: InstalledApp) async -> ReviewModel? {
        await prepare([app], kind: .reset) { SectionModel.applyIgnored(await self.provider.resetItem(for: $0), self.settings.ignoredPaths) }
    }
    private func prepare(_ list: [InstalledApp], kind: ReviewModel.Kind, _ load: (InstalledApp) async -> ScanItem) async -> ReviewModel? {
        let list = list.filter { $0.protectedReason == nil }
        guard phase == .browsing, !list.isEmpty else { return nil }
        phase = .preparing
        defer { phase = .browsing }
        var items: [ScanItem] = []
        for (n, a) in list.enumerated() {
            progress = ScanProgress(fraction: Double(n) / Double(list.count), step: "Finding files of \(a.name)")
            items.append(await load(a))
        }
        let r = ReviewModel(kind: kind, parts: [.init(id: "apps", section: .applications, title: "Applications", items: items)], runningApps: list.filter(\.isRunning))
        return r.items.isEmpty ? nil : r
    }

    func perform(_ review: ReviewModel) async {
        guard phase == .browsing else { return }
        var items = review.items.filter { $0.selection != .none }
        guard !items.isEmpty else { return }
        restoreFailures = []; undoExpired = false
        var early: [ActionFailure] = []
        for app in review.runningApps where !Orbit.isDryRun {
            phase = .quitting(app.name)
            if await provider.quit(app) == false {
                // An app that stays open keeps all of its files.
                early.append(.init(name: app.name, reason: "It is still open. Save your work, quit it and try again."))
                items.removeAll { i in Self.item(i, belongsTo: app) }
            }
        }
        phase = .working; progress = ScanProgress(fraction: 0, step: "Moving to Trash")
        var total = ActionOutcome()
        if !items.isEmpty {
            let provider = provider, remover = remover, items = items.map { SectionModel.applyIgnored($0, settings.ignoredPaths) }
            if let r = try? await runReporting({ [weak self] in self?.progress = $0 }, { h in await provider.perform(items, remover: remover, progress: h) }) { total = r }
        }
        total.failures = early + total.failures
        outcome = total
        switch review.kind {
        case .reset: outcomeTitle = "App data moved to Trash"
        case .leftovers: outcomeTitle = "Leftovers moved to Trash"
        default: outcomeTitle = countText(total.trashed.filter { $0.original.pathExtension == "app" }.count, "app") + " uninstalled"
        }
        if total.wasDryRun { outcomeTitle = "Test run, nothing was changed" }
        else if total.trashed.isEmpty { outcomeTitle = "Nothing was removed" }
        else {
            let gone = Set(total.trashed.map(\.original.path))
            apps.removeAll { gone.contains($0.url.path) }
            for i in leftovers.indices { leftovers[i].paths.removeAll { gone.contains($0.url.path) } }
            leftovers.removeAll(where: \.paths.isEmpty)
            updates.removeAll { gone.contains($0.app.url.path) }
            selection = []; connected = [:]; expanded = []; refilter()
        }
        phase = .done
    }
    static func item(_ i: ScanItem, belongsTo app: InstalledApp) -> Bool {
        i.id == app.id || i.iconURL?.standardizedFileURL.path == app.url.standardizedFileURL.path || i.title == app.name || i.paths.contains { $0.url.path == app.url.path }
    }

    public var canUndo: Bool { outcome.map { !$0.trashed.isEmpty } == true && !undoExpired }
    public func undo() async {
        guard canUndo, let o = outcome else { return }
        restoreFailures = await remover.restore(o.trashed)
        finish()
    }
    public func finish() {
        outcome = nil; phase = .browsing
        connected = [:]; expanded = []; leftoversState = .idle
        reload()
        if tab == .leftovers { loadLeftovers() }
    }
    func expireUndo() { if outcome != nil { undoExpired = true } }
    public func dismissRestoreFailures() { restoreFailures = [] }
}
