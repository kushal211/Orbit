import AppKit
import Observation
import OrbitCore

/// The state of the main window. App/ creates one and hands it to RootView, SettingsView and OrbitCommands.
@MainActor @Observable
public final class OrbitAppModel: AssistantContext {
    public private(set) var section: SectionID = .smartCare
    public let sections: [SectionID: SectionModel]
    public let smartCare: SmartCareModel
    public let apps: AppsModel
    public let lens: LensModel
    public let startup: StartupModel
    public let settings: OrbitSettings
    @ObservationIgnored public let assistant: any AssistantViewModel
    @ObservationIgnored public let loginItem: (any LoginItemControlling)?
    @ObservationIgnored let remover: SafeRemover

    public internal(set) var review: ReviewModel?
    public internal(set) var toast: String?
    /// Nil in a build without it.
    public let deepScan: DeepScanModel?
    /// Nil in a build without it.
    public let backup: BackupModel?
    public let restore: RestoreModel?
    /// Nil in a build without it.
    public let updates: UpdateModel?
    public var shownSections: [SectionID] { SectionID.allCases.filter { $0 != .backup || backup != nil } }
    public internal(set) var hasFullDiskAccess: Bool
    public var isShowingOnboarding: Bool
    /// Raised by Cmd-F; the visible search field takes focus.
    public private(set) var searchRequest = 0

    /// Called after a section finished a scan, and with .applications after an update check.
    /// App/ uses it to tell the menu bar app what was found.
    @ObservationIgnored public var onReport: (@MainActor (SectionID) -> Void)?

    @ObservationIgnored private let checkAccess: @Sendable () -> Bool
    @ObservationIgnored private let revealInFinder: @MainActor (URL) -> Void
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    /// - Parameters:
    ///   - engines: cleanup, protection, performance and clutter. Smart Care combines them; a missing one is shown as not available.
    ///   - loginItem: controls "open the menu bar app at login"; nil hides the switch.
    public init(engines: [SectionID: any SectionEngine], apps: any AppsProviding, space: any SpaceMapping, startup: (any StartupProviding)? = nil, remover: SafeRemover,
                assistant: any AssistantViewModel, settings: OrbitSettings? = nil, loginItem: (any LoginItemControlling)? = nil, deepScan: (any DeepScanning)? = nil, backup: (any BackupProviding)? = nil, updates: (any OrbitUpdating)? = nil,
                hasFullDiskAccess: @escaping @Sendable () -> Bool = { Permissions.hasFullDiskAccess },
                revealInFinder: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
                openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        let settings = settings ?? OrbitSettings()
        var s: [SectionID: SectionModel] = [:]
        for id in [SectionID.cleanup, .protection, .performance, .clutter] { s[id] = SectionModel(section: id, engine: engines[id], remover: remover, settings: settings) }
        sections = s
        self.settings = settings; self.remover = remover; self.assistant = assistant; self.loginItem = loginItem
        self.deepScan = deepScan.map { DeepScanModel($0) }
        self.backup = backup.map { BackupModel($0, settings: settings) }
        self.restore = backup.map { RestoreModel($0) }
        self.updates = updates.map { UpdateModel($0, settings: settings) }
        self.backup?.isOtherRunning = { [weak r = self.restore] in r?.isRunning == true }
        self.restore?.isOtherRunning = { [weak b = self.backup] in b?.isRunning == true }
        self.apps = AppsModel(provider: apps, remover: remover, settings: settings)
        self.startup = StartupModel(provider: startup)
        lens = LensModel(mapper: space, remover: remover, settings: settings)
        smartCare = SmartCareModel(sections: s, apps: self.apps)
        checkAccess = hasFullDiskAccess; self.revealInFinder = revealInFinder; self.openURL = openURL
        self.hasFullDiskAccess = hasFullDiskAccess()
        isShowingOnboarding = !settings.onboardingDone
        for m in s.values { m.onReport = { [weak self] in self?.onReport?($0) } }
        self.apps.onUpdates = { [weak self] in self?.onReport?(.applications) }
        self.updates?.say = { [weak self] in self?.say($0) }
        assistant.attach(self)
    }

    // MARK: Navigation

    public func select(_ s: SectionID) {
        guard !isCovered, s != .backup || backup != nil else { return }
        section = s
        if s == .applications { apps.loadIfNeeded() }
        if s == .startup { startup.loadIfNeeded() }
    }
    public func open(_ s: SectionID, groupID: String? = nil) {
        select(s)
        guard section == s else { return }
        if s == .protection { deepScan?.isShowing = groupID == Self.deepGroupID }
        if let m = sections[s], m.hasReport { m.openGroupID = m.groups.contains { $0.id == groupID } ? groupID : nil }
        if s == .backup, let g = groupID { backup?.isShowingRestore = g == Self.restoreGroupID }
        if s == .applications, let g = groupID, let t = AppsModel.Tab(rawValue: g) { apps.tab = t }
    }
    func openFromSmartCare(_ r: SmartCareModel.Row) { open(r.section, groupID: r.section == .applications ? AppsModel.Tab.updates.rawValue : r.groupID) }
    /// The group name that stands for the Deep scan tab, also in orbitapp:// links.
    public static let deepGroupID = "deep"
    public static let restoreGroupID = "restore"
    public func showDeepScan() { open(.protection, groupID: Self.deepGroupID) }
    public func focusSearch() { searchRequest += 1 }

    /// Cmd-R.
    public func scanCurrent() { startScan(section) }
    public func startScan(_ s: SectionID) {
        guard !isCovered else { return }
        refreshAccess()
        switch s {
        case .smartCare: if smartCare.phase != .working { smartCare.startScan() }
        case .applications: if apps.phase == .browsing { apps.refreshAll() }
        case .spaceLens: lens.startMapping()
        case .startup: startup.reload()
        case .assistant, .backup: break
        case .protection where deepScan?.isShowing == true: deepScan?.scan()
        default: sections[s]?.startScan()
        }
    }

    // MARK: Reviews

    /// Opens the last screen before anything changes. `only` limits it to one group.
    public func reviewSection(_ s: SectionID, only groupID: String? = nil) {
        guard review == nil, let m = sections[s], !m.isBusy else { return }
        let items = groupID.flatMap { id in m.groups.first { $0.id == id }?.items } ?? m.groups.flatMap(\.items)
        present(ReviewModel(kind: .section(s), parts: [.init(id: s.rawValue, section: s, title: s.title, items: items)]))
    }
    public func reviewSmartCare() { if smartCare.phase == .results { present(smartCare.makeReview()) } }
    public func reviewUninstall(_ list: [InstalledApp]) { Task { present(await apps.prepareUninstall(list), empty: "No removable files were found.") } }
    public func reviewReset(_ app: InstalledApp) { Task { present(await apps.prepareReset(app), empty: "\(app.name) has no saved data to reset.") } }
    public func reviewLeftovers() { present(ReviewModel(kind: .leftovers, parts: [.init(id: "leftovers", section: .applications, title: "Leftovers", items: apps.selectedLeftovers)])) }
    public func reviewSpaceLens() { present(lens.makeReview()) }

    private func present(_ r: ReviewModel?, empty: String = "Nothing is selected.") {
        guard review == nil else { return }
        guard let r, r.canConfirm else { say(empty); return }
        review = r
    }
    public func cancelReview() { review = nil }

    /// The button on the review. Emptying the Trash asks once more, by itself, before anything starts.
    public func confirmReview() {
        guard let r = review, r.canConfirm, !r.isAskingPermanent else { return }
        if r.emptyTrashItem != nil { r.isAskingPermanent = true } else { run(r) }
    }
    public func answerPermanentDeletion(_ yes: Bool) {
        guard let r = review, r.isAskingPermanent else { return }
        r.isAskingPermanent = false
        if !yes { r.dropEmptyTrash() }
        if r.canConfirm { run(r) } else { review = nil }
    }
    private func run(_ r: ReviewModel) { review = nil; Task { await perform(r) } }

    func perform(_ r: ReviewModel) async {
        review = nil
        let empties = r.emptyTrashItem != nil
        // Files removed earlier sit in the Trash that is about to be emptied.
        if empties && !Orbit.isDryRun { for m in sections.values { m.expireUndo() }; apps.expireUndo(); lens.expireUndo() }
        switch r.kind {
        case .section(let s): await sections[s]?.perform(r.items)
        case .smartCare: await smartCare.perform(r)
        case .uninstall, .reset, .leftovers: await apps.perform(r)
        case .spaceLens: await lens.perform(r)
        }
        await lens.refreshVolumes()
    }

    /// The window with a newer version. A review that is open goes first.
    var shownUpdate: OrbitUpdate? { review == nil && !isShowingOnboarding && updates?.isShowing == true ? updates?.found : nil }
    /// Something covers the main window and has to be answered first.
    var isCovered: Bool { review != nil || shownUpdate != nil }

    // MARK: Small things

    public func say(_ s: String) {
        toast = s; toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(3.2)); if !Task.isCancelled { toast = nil } }
    }
    public func reveal(_ url: URL) {
        if FileIdentity(path: url.path) == nil { say("It is no longer there.") } else { revealInFinder(url) }
    }
    public func visit(_ url: URL) {
        // Update links come from the network; only let harmless kinds through.
        guard let s = url.scheme?.lowercased(), ["https", "http", "macappstore", "macappstores", "x-apple.systempreferences"].contains(s) else { say("That link cannot be opened."); return }
        openURL(url)
    }
    func launch(_ app: InstalledApp) { openURL(app.url) }
    public func ignore(_ url: URL) {
        settings.ignore(url)
        for m in sections.values { m.reapplyIgnored() }
        say("Added to the ignored list. Remove it in Settings.")
    }
    public func refreshAccess() { let v = checkAccess(); if v != hasFullDiskAccess { hasFullDiskAccess = v } }
    public func openAccessSettings() { visit(Permissions.fullDiskAccessSettings) }
    func openLoginItems() { visit(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!) }
    public func finishOnboarding() { settings.onboardingDone = true; isShowingOnboarding = false }

    // MARK: AssistantContext

    public func summary(of s: SectionID) -> SectionSummary {
        guard let m = sections[s], m.hasReport else { return SectionSummary(section: s, isScanned: false, groups: [], selectedBytes: 0, notices: []) }
        return SectionSummary(section: s, isScanned: true, groups: m.groups.map { g in
            .init(id: g.id, title: g.title, bytes: g.totalBytes, itemCount: g.items.count, topItems: g.items.sorted { $0.totalBytes > $1.totalBytes }.prefix(5).map(\.title))
        }, selectedBytes: m.selectedBytes, notices: m.notices)
    }
    public func installedApps() -> [InstalledApp] { apps.apps }
    public func volumes() -> [VolumeInfo] { lens.volumes }
}
