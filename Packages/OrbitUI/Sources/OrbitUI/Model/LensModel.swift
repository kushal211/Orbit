import Foundation
import Observation
import OrbitCore

@MainActor @Observable
public final class LensModel {
    public enum Phase: Equatable, Sendable { case idle, mapping, browsing, working, done, failed(String) }
    public struct Root: Identifiable, Hashable, Sendable {
        public var id: String { url.path }
        public var url: URL, name: String, symbol: String
    }

    @ObservationIgnored let mapper: any SpaceMapping
    @ObservationIgnored let remover: SafeRemover
    @ObservationIgnored let settings: OrbitSettings

    public private(set) var volumes: [VolumeInfo] = []
    public private(set) var phase = Phase.idle
    public private(set) var progress = ScanProgress(step: "")
    /// Top folders in the order they were first reported, so arcs keep their colors while mapping.
    private(set) var scanOrder: [String] = []
    public var rootURL: URL
    /// Folders from the root to the one on screen.
    public private(set) var trail: [FolderNode] = []
    public private(set) var children: [FolderNode] = []
    public private(set) var isLoadingChildren = false
    public private(set) var selection: [String: FolderNode] = [:]
    public private(set) var outcome: ActionOutcome?
    public private(set) var restoreFailures: [ActionFailure] = []
    public private(set) var undoExpired = false

    @ObservationIgnored private var mapTask: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var blockCache: [String: String] = [:]

    init(mapper: any SpaceMapping, remover: SafeRemover, settings: OrbitSettings) {
        self.mapper = mapper; self.remover = remover; self.settings = settings
        rootURL = URL(fileURLWithPath: NSHomeDirectory())
    }

    public func refreshVolumes() async {
        let m = mapper
        volumes = await Task.detached { m.volumes() }.value
    }
    public var systemVolume: VolumeInfo? { volumes.first { $0.url.path == "/" } ?? volumes.first(where: \.isInternal) }
    public var roots: [Root] {
        [Root(url: URL(fileURLWithPath: NSHomeDirectory()), name: "Home folder", symbol: "house")]
            + volumes.map { Root(url: $0.url, name: $0.name, symbol: $0.isInternal ? "internaldrive" : "externaldrive") }
    }
    public var root: Root { roots.first { $0.url.path == rootURL.path } ?? roots[0] }
    public var current: FolderNode? { trail.last }

    public func choose(_ r: Root) {
        guard r.url != rootURL else { return }
        cancel(); rootURL = r.url; trail = []; children = []; selection = [:]; phase = .idle
    }

    public func startMapping() {
        guard phase != .mapping, phase != .working else { return }
        run += 1
        let mine = run, url = rootURL, mapper = mapper, name = root.name
        phase = .mapping; progress = ScanProgress(step: "Starting"); selection = [:]; blockCache = [:]; outcome = nil; scanOrder = []
        mapTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await runReporting({ p in
                    guard self.run == mine else { return }
                    self.scanOrder += p.groupBytes.filter { $0.value > 0 && !self.scanOrder.contains($0.key) }.sorted { $0.value > $1.value }.map(\.key)
                    self.progress = p
                }) { try await mapper.map(url, progress: $0) }
                guard run == mine, !Task.isCancelled else { return }
                await show([FolderNode(url: url, name: name, bytes: 0, isDirectory: true)])
                guard run == mine else { return }
                phase = .browsing
            } catch {
                guard run == mine else { return }
                phase = error is CancellationError ? .idle : .failed(error.localizedDescription)
            }
        }
    }
    public func cancel() {
        guard phase == .mapping else { return }
        run += 1; mapTask?.cancel()
        phase = trail.isEmpty ? .idle : .browsing
    }

    // MARK: Moving around

    public func open(_ node: FolderNode) async {
        guard node.isDirectory, !node.isUnreadable, phase == .browsing, !trail.contains(node) else { return }
        await show(trail + [node])
    }
    public func goBack(to index: Int) async {
        guard trail.indices.contains(index), index < trail.count - 1 else { return }
        await show(Array(trail[...index]))
    }
    public func goUp() async { await goBack(to: trail.count - 2) }

    private func show(_ t: [FolderNode]) async {
        guard let last = t.last else { return }
        isLoadingChildren = true
        let c = await mapper.children(of: last.url)
        isLoadingChildren = false
        trail = t; children = c
        if trail.count == 1 { trail[0].bytes = c.reduce(0) { $0 + $1.bytes } }
    }

    // MARK: Selection

    /// Nil when the item may be removed, otherwise why not.
    public func blockReason(_ n: FolderNode) -> String? {
        if let r = n.protectedReason { return r }
        if settings.isIgnored(n.url) { return "In your ignored list" }
        if let known = blockCache[n.id] { return known.isEmpty ? nil : known }
        var why = ""
        do { try remover.policy.check(n.url) } catch let r as RemovalRefusal {
            // Something that vanished since the map was drawn is refused, with that reason, when it is removed.
            why = switch r { case .missing: ""; case .outsideAllowedFolders: "Orbit never removes files here"; case .mountPoint: "A disk, not a folder"; case .symlinkedParent: "Behind a link"; default: "Protected by Orbit" }
        } catch { why = "Protected by Orbit" }
        blockCache[n.id] = why
        return why.isEmpty ? nil : why
    }
    public func isSelected(_ n: FolderNode) -> Bool { selection[n.id] != nil || coveringFolder(n) != nil }
    /// A ticked folder already includes everything inside it.
    func coveringFolder(_ n: FolderNode) -> FolderNode? { selection.values.first { n.url.path.hasPrefix($0.url.path + "/") } }

    public func toggle(_ n: FolderNode) {
        if selection.removeValue(forKey: n.id) != nil { return }
        guard coveringFolder(n) == nil, blockReason(n) == nil else { return }
        for k in selection.keys where k.hasPrefix(n.url.path + "/") { selection[k] = nil }
        selection[n.id] = n
    }
    public func clearSelection() { selection = [:] }
    public var selectedBytes: Int64 { selection.values.reduce(0) { $0 + $1.bytes } }

    func makeReview() -> ReviewModel? {
        let items = selection.values.sorted { $0.bytes > $1.bytes }.map { n in
            ScanItem(id: n.id, title: n.name, iconURL: n.url, symbol: n.isDirectory ? "folder" : "doc", paths: [PathEntry(url: n.url, bytes: n.bytes, isSelected: true)])
        }
        let r = ReviewModel(kind: .spaceLens, parts: [.init(id: "lens", section: .spaceLens, title: "Space Lens", items: items)])
        return r.items.isEmpty ? nil : r
    }

    func perform(_ review: ReviewModel) async {
        guard phase == .browsing else { return }
        phase = .working; progress = ScanProgress(fraction: 0, step: "Moving to Trash"); restoreFailures = []; undoExpired = false
        let remover = remover, items = review.items.map { SectionModel.applyIgnored($0, settings.ignoredPaths) }
        let o = (try? await runReporting({ [weak self] in self?.progress = $0 }) { h in await remover.trash(items, progress: h) }) ?? ActionOutcome()
        outcome = o; selection = [:]
        if !o.trashed.isEmpty { await mapper.forget(o.trashed.map(\.original)) }
        await show(trail)
        await refreshVolumes()
        phase = .done
    }
    public var canUndo: Bool { outcome.map { !$0.trashed.isEmpty } == true && !undoExpired }
    /// Puts files back. The map no longer knows them, so it has to be drawn again.
    public func undo() async {
        guard canUndo, let o = outcome else { return }
        restoreFailures = await remover.restore(o.trashed)
        outcome = nil; phase = .browsing
        startMapping()
    }
    public func finish() { outcome = nil; phase = .browsing }
    func expireUndo() { if outcome != nil { undoExpired = true } }
    public func dismissRestoreFailures() { restoreFailures = [] }
}
