import Foundation
import Observation
import OrbitCore

/// Scan, review, act and undo for one section.
@MainActor @Observable
public final class SectionModel: Identifiable {
    public enum Phase: Equatable, Sendable { case unavailable, idle, scanning, results, working, done, failed(String) }

    public nonisolated let section: SectionID
    public nonisolated var id: SectionID { section }
    @ObservationIgnored let engine: (any SectionEngine)?
    @ObservationIgnored let remover: SafeRemover
    @ObservationIgnored let settings: OrbitSettings

    public internal(set) var phase: Phase
    public internal(set) var progress = ScanProgress(step: "")
    public private(set) var groups: [ScanGroup] = []
    public private(set) var notices: [String] = []
    public private(set) var hasReport = false
    public private(set) var outcome: ActionOutcome?
    /// Bytes deleted for good by emptying the Trash. `outcome` counts only what was moved.
    public private(set) var deletedBytes: Int64 = 0
    public private(set) var isRestoring = false
    /// Shown after an undo when some files could not go back.
    public private(set) var restoreFailures: [ActionFailure] = []
    public private(set) var undoExpired = false

    // Review state
    public var openGroupID: String? {
        didSet {
            guard oldValue != openGroupID else { return }
            query = ""; expanded = []
            rebuildRows()
            // The first entry starts open, so it is clear that every line has real paths behind it.
            if let r = rows.first, let i = item(r), !i.paths.isEmpty { expanded = [i.id]; rebuildRows() }
        }
    }
    public var query = "" { didSet { if oldValue != query { rebuildRows() } } }
    public var sort: ItemSort = .size { didSet { rebuildRows() } }
    public private(set) var expanded: Set<String> = []
    private(set) var rows: [ReviewRow] = []
    /// Ring arcs for all groups, and for the items of the open group. Ticking does not change them.
    private(set) var groupSegments: [RingSegment] = []
    private(set) var itemSegments: [RingSegment] = []
    private(set) var itemColors: [String: RGB] = [:]
    private(set) var largestItem: Int64 = 0
    /// Group ids in the order they were first reported, so an arc keeps its color for the whole scan.
    private(set) var scanOrder: [String] = []
    public var countsItems: Bool { section == .protection || section == .performance }

    @ObservationIgnored var onReport: ((SectionID) -> Void)?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var defaults: [String: ItemDefault] = [:]
    @ObservationIgnored private var beforeAction: [ScanGroup]?

    struct ItemDefault { var task: Bool; var paths: Set<String> }

    /// One line of the review list. Indexes stay valid because ticking never reorders anything.
    struct ReviewRow: Identifiable, Hashable {
        let id: String, group: Int, item: Int, path: Int?
        var isLastPath = false
    }

    init(section: SectionID, engine: (any SectionEngine)?, remover: SafeRemover, settings: OrbitSettings) {
        self.section = section; self.engine = engine; self.remover = remover; self.settings = settings
        phase = engine == nil ? .unavailable : .idle
    }

    public var isBusy: Bool { phase == .scanning || phase == .working }
    public var totalBytes: Int64 { groups.reduce(0) { $0 + $1.totalBytes } }
    public var selectedBytes: Int64 { groups.reduce(0) { $0 + $1.selectedBytes } }
    public var selectedItems: [ScanItem] { groups.flatMap(\.items).filter { $0.selection != .none } }
    public var selectedTaskCount: Int { groups.reduce(0) { $0 + $1.items.filter { $0.isTask && $0.selection != .none }.count } }
    public var selectedPathCount: Int {
        groups.reduce(0) { $0 + $1.items.reduce(0) { $0 + ($1.isTask || $1.protectedReason != nil ? 0 : $1.paths.filter(\.isSelected).count) } }
    }
    public var isEmptyResult: Bool { hasReport && groups.allSatisfy(\.items.isEmpty) }
    public var openGroup: ScanGroup? { openGroupID.flatMap { id in groups.first { $0.id == id } } }
    public var canUndo: Bool { outcome.map { !$0.trashed.isEmpty } == true && !undoExpired }

    /// Exact matches with known malware, ticked or not. Only Protection has them.
    public var threatCount: Int { section == .protection ? groups.first { $0.id == "threats" }?.items.count ?? 0 : 0 }

    // MARK: Scan

    public func startScan() {
        guard let engine, !isBusy else { return }
        run += 1
        let mine = run
        phase = .scanning; progress = ScanProgress(step: "Starting"); outcome = nil; beforeAction = nil; restoreFailures = []; openGroupID = nil
        scanOrder = groups.map(\.id)
        scanTask = Task { await scan(engine, mine) }
    }

    /// Joins a scan that is already running, so Smart Care and the section never scan twice.
    func scanAndWait() async {
        if !isBusy { startScan() }
        let t = scanTask
        await withTaskCancellationHandler { await t?.value } onCancel: { t?.cancel() }
    }

    public func cancelScan() {
        guard phase == .scanning else { return }
        run += 1
        scanTask?.cancel()
        phase = hasReport ? .results : .idle
    }

    private func scan(_ engine: any SectionEngine, _ mine: Int) async {
        do {
            let report = try await runReporting({ [weak self] p in if self?.run == mine { self?.show(p) } }) { try await engine.scan(progress: $0) }
            guard run == mine else { return }
            if Task.isCancelled { phase = hasReport ? .results : .idle; return }
            install(report)
            phase = .results
            onReport?(section)
        } catch {
            guard run == mine else { return }
            if error is CancellationError || Task.isCancelled { phase = hasReport ? .results : .idle }
            else { phase = .failed(error.localizedDescription) }
        }
    }

    private func show(_ p: ScanProgress) {
        scanOrder += p.groupBytes.filter { $0.value > 0 && !scanOrder.contains($0.key) }.keys.sorted()
        progress = p
    }

    func install(_ report: ScanReport) {
        let ignored = settings.ignoredPaths
        groups = report.groups.map { g in
            var g = g
            g.items = g.items.map { Self.keepingOne(Self.applyIgnored($0, ignored), in: section) }
            return g
        }
        notices = report.notices; hasReport = true; expanded = []
        defaults = [:]; openGroupID = nil
        for i in groups.flatMap(\.items) { defaults[i.id] = ItemDefault(task: i.isTaskSelected, paths: Set(i.paths.filter(\.isSelected).map(\.id))) }
        rebuildRows()
    }

    static func applyIgnored(_ item: ScanItem, _ ignored: [String]) -> ScanItem {
        guard !ignored.isEmpty, item.action == .trashPaths else { return item }
        var item = item
        for i in item.paths.indices where OrbitSettings.isIgnored(item.paths[i].url.path, by: ignored) {
            item.paths[i].isSelected = false; item.paths[i].isRemovable = false
            item.paths[i].note = "In your ignored list, so Orbit leaves it alone."
        }
        return item
    }

    /// Last line of defence: a duplicate set is never sent off with every copy ticked.
    static func keepingOne(_ item: ScanItem, in section: SectionID) -> ScanItem {
        guard item.isKeepOneSet(in: section), item.paths.allSatisfy(\.isSelected) else { return item }
        var item = item
        item.paths[0].isSelected = false
        return item
    }

    /// Applies a changed ignored list to results that are already on screen.
    func reapplyIgnored() {
        for g in groups.indices { groups[g].items = groups[g].items.map { Self.applyIgnored($0, settings.ignoredPaths) } }
    }

    // MARK: Selection

    func item(_ r: ReviewRow) -> ScanItem? {
        guard groups.indices.contains(r.group), groups[r.group].items.indices.contains(r.item) else { return nil }
        return groups[r.group].items[r.item]
    }

    public enum BulkSelection: Sendable { case all, recommended, none }

    public func select(_ how: BulkSelection, groupID: String) {
        guard let g = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let shown = query.isEmpty ? nil : Set(rows.map(\.item))
        for i in groups[g].items.indices where shown?.contains(i) ?? true { apply(how, g, i) }
    }

    private func apply(_ how: BulkSelection, _ g: Int, _ i: Int) {
        let item = groups[g].items[i]
        let base = defaults[item.id]
        switch how {
        case .none: groups[g].items[i].setSelected(false)
        // Emptying the Trash is never part of "All"; it has to be ticked by itself.
        case .all: if !item.isEmptyTrash { setItem(g, i, true) }
        case .recommended:
            guard let base else { return }
            groups[g].items[i].setSelected(false)
            if item.isTask { groups[g].items[i].setSelected(base.task); return }
            for p in item.paths.indices where item.paths[p].isRemovable { groups[g].items[i].paths[p].isSelected = base.paths.contains(item.paths[p].id) }
        }
    }

    private func setItem(_ g: Int, _ i: Int, _ on: Bool) {
        let item = groups[g].items[i]
        groups[g].items[i].setSelected(on)
        // One copy of every duplicate or similar set always stays: the one the engine left unticked.
        if on, item.protectedReason == nil, item.isKeepOneSet(in: section) {
            let base = defaults[item.id]?.paths ?? []
            let keep = item.paths.firstIndex { !base.contains($0.id) } ?? 0
            groups[g].items[i].paths[keep].isSelected = false
        }
    }

    public func toggleItem(groupID: String, itemID: String) {
        guard let g = groups.firstIndex(where: { $0.id == groupID }), let i = groups[g].items.firstIndex(where: { $0.id == itemID }) else { return }
        setItem(g, i, groups[g].items[i].uiSelection(in: section) != .all)
    }

    public enum ToggleResult: Sendable { case changed, keepsLastCopy, notAllowed }

    @discardableResult
    public func togglePath(groupID: String, itemID: String, pathID: String) -> ToggleResult {
        guard let g = groups.firstIndex(where: { $0.id == groupID }), let i = groups[g].items.firstIndex(where: { $0.id == itemID }),
              let p = groups[g].items[i].paths.firstIndex(where: { $0.id == pathID }) else { return .notAllowed }
        let item = groups[g].items[i]
        guard item.protectedReason == nil, !item.isTask, item.paths[p].isRemovable else { return .notAllowed }
        if !item.paths[p].isSelected, item.isKeepOneSet(in: section), item.paths.filter({ !$0.isSelected }).count == 1 { return .keepsLastCopy }
        groups[g].items[i].paths[p].isSelected.toggle()
        return .changed
    }

    public func toggleExpanded(_ itemID: String) {
        if expanded.remove(itemID) == nil { expanded.insert(itemID) }
        rebuildRows()
    }

    private func rebuildSegments() {
        let count = countsItems
        groupSegments = RingSegment.from(groups, id: \.id, value: { Double(count || $0.unit == .count ? Int64($0.items.count) : $0.totalBytes) }, label: \.title)
        let items = (openGroup?.items ?? []).map { (id: $0.id, title: $0.title, bytes: $0.totalBytes) }.sorted { $0.bytes > $1.bytes }
        itemSegments = RingSegment.from(items, id: \.id, value: { count ? 1 : Double($0.bytes) }, label: \.title)
        largestItem = items.first?.bytes ?? 0
        itemColors = Dictionary(items.enumerated().map { ($1.id, OrbitColor.segment($0)) }, uniquingKeysWith: { a, _ in a })
    }

    private func rebuildRows() {
        rebuildSegments()
        guard let id = openGroupID, let g = groups.firstIndex(where: { $0.id == id }) else { rows = []; return }
        let items = groups[g].items, q = query.trimmingCharacters(in: .whitespaces)
        var order = Array(items.indices)
        if !q.isEmpty {
            order = order.filter { i in
                items[i].title.localizedCaseInsensitiveContains(q) || items[i].subtitle?.localizedCaseInsensitiveContains(q) == true
                    || items[i].paths.contains { $0.url.path.localizedCaseInsensitiveContains(q) }
            }
        }
        switch sort {
        case .size: let b = items.map(\.totalBytes); order.sort { b[$0] == b[$1] ? $0 < $1 : b[$0] > b[$1] }
        case .name: order.sort { items[$0].title.localizedStandardCompare(items[$1].title) == .orderedAscending }
        case .lastUsed: order.sort { (items[$0].lastUsed ?? .distantPast) > (items[$1].lastUsed ?? .distantPast) }
        }
        var out: [ReviewRow] = []
        for i in order {
            out.append(ReviewRow(id: items[i].id, group: g, item: i, path: nil))
            guard expanded.contains(items[i].id) else { continue }
            for p in items[i].paths.indices {
                out.append(ReviewRow(id: items[i].id + "\n" + items[i].paths[p].id, group: g, item: i, path: p, isLastPath: p == items[i].paths.count - 1))
            }
        }
        rows = out
    }

    // MARK: Act

    /// Runs reviewed items. Emptying the Trash goes first, so it can never swallow files this same action moves there.
    func perform(_ items: [ScanItem]) async {
        guard let engine, !isBusy else { return }
        let ignored = settings.ignoredPaths, remover = remover
        let items = items.map { Self.keepingOne(Self.applyIgnored($0, ignored), in: section) }.filter { $0.selection != .none }
        guard !items.isEmpty else { return }
        run += 1
        let mine = run
        beforeAction = groups; deletedBytes = 0; restoreFailures = []; undoExpired = false
        phase = .working; progress = ScanProgress(fraction: 0, step: "Starting")
        let batches = [items.filter(\.isEmptyTrash), items.filter { !$0.isEmptyTrash }].filter { !$0.isEmpty }
        var total = ActionOutcome()
        for b in batches {
            let r = try? await runReporting({ [weak self] p in if self?.run == mine { self?.progress = p } }) { h in await engine.perform(b, remover: remover, progress: h) }
            if var r {
                if b[0].isEmptyTrash, !r.wasDryRun { deletedBytes = r.failures.isEmpty ? max(r.bytes, b.reduce(0) { $0 + $1.totalBytes }) : 0; r.bytes = 0 }
                total.merge(r)
            }
        }
        outcome = total
        await prune(total)
        phase = .done
    }

    /// Drops what is really gone from the results, so going back to them shows the truth.
    private func prune(_ o: ActionOutcome) async {
        guard !o.wasDryRun else { return }
        let trashed = Set(o.trashed.map(\.original.path))
        let all = groups, section = section
        let next = await Task.detached { () -> [ScanGroup] in
            all.map { g in
                var g = g
                g.items = g.items.compactMap { item in
                    var item = item
                    let wasSet = item.isKeepOneSet(in: section)
                    guard !item.paths.isEmpty, item.action == .trashPaths else { return item }
                    item.paths.removeAll { p in
                        if trashed.contains(p.url.path) || trashed.contains(where: { p.url.path.hasPrefix($0 + "/") }) { return true }
                        return p.isSelected && p.identity != nil && FileIdentity(path: p.url.path) == nil
                    }
                    // A set with one copy left is no longer a duplicate.
                    return item.paths.count <= (wasSet ? 1 : 0) ? nil : item
                }
                return g
            }
        }.value
        groups = next
        // Finished tasks start unticked next time, and an emptied Trash is gone from the list.
        let failed = Set(o.failures.map(\.name))
        if deletedBytes > 0 { for g in groups.indices { groups[g].items.removeAll(where: \.isEmptyTrash) } }
        for g in groups.indices { for i in groups[g].items.indices where groups[g].items[i].isTask && !failed.contains(groups[g].items[i].title) { groups[g].items[i].isTaskSelected = false } }
        rebuildRows()
    }

    public func undo() async {
        guard canUndo, !isRestoring, let o = outcome else { return }
        isRestoring = true
        restoreFailures = await remover.restore(o.trashed)
        isRestoring = false
        if restoreFailures.isEmpty, let b = beforeAction {
            groups = b
            // What was deleted for good does not come back.
            if deletedBytes > 0 { for g in groups.indices { groups[g].items.removeAll(where: \.isEmptyTrash) } }
            rebuildRows()
        }
        outcome = nil; beforeAction = nil
        phase = .results
    }

    public func finish() {
        guard phase == .done else { return }
        outcome = nil; beforeAction = nil; openGroupID = nil
        phase = .results
    }

    func expireUndo() { if outcome != nil { undoExpired = true } }
    public func dismissRestoreFailures() { restoreFailures = [] }

    /// Leaves an error behind.
    public func reset() { if case .failed = phase { phase = hasReport ? .results : .idle } }
}
