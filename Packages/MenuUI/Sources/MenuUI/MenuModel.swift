import AppKit
import OrbitCore
import Observation
import SwiftUI

@Observable @MainActor
public final class MenuModel {
    public enum Route: Equatable, Sendable { case home, detail(TileKind), settings }

    /// A quit request that waits for the user, or has just been answered.
    public struct PendingQuit: Equatable {
        public enum Stage: Equatable { case asking, quitting, stillOpen, notChanged(String) }
        public let process: ProcessUsage
        /// True when only a force quit makes sense, because the app does not respond.
        public let forceOnly: Bool
        public var stage: Stage = .asking
        let started: UInt64?
    }
    public enum SpeedTest: Equatable {
        case idle, running, failed(String)
        case done(download: Double, upload: Double?, latency: Double?, at: Date)
    }
    public enum NotificationState: Equatable, Sendable { case unknown, allowed, denied }

    // MARK: State
    public private(set) var snapshot: SystemSnapshot?
    public private(set) var history = History()
    public private(set) var status: SharedStatus
    public private(set) var preferences: MenuPreferences
    public private(set) var ignores: AlertIgnores
    public private(set) var alerts: [SystemAlert] = []
    public private(set) var isPanelOpen = false
    public private(set) var pendingQuit: PendingQuit?
    public private(set) var speedTest: SpeedTest = .idle
    public private(set) var ejecting: Set<URL> = []
    public private(set) var ejectMessage: String?
    public private(set) var notificationState: NotificationState = .unknown
    public var route: Route = .home

    /// Set by the panel controller.
    @ObservationIgnored var closePanel: () -> Void = {}
    @ObservationIgnored var openPanel: () -> Void = {}
    /// Quits the menu bar app. Set by the controller; the row is hidden when nil.
    @ObservationIgnored public var quitMenuApp: (() -> Void)?

    /// Nil when the app offers no deep scan.
    @ObservationIgnored public let deepScan: MenuDeepScan?
    @ObservationIgnored private let monitor: any SystemMonitoring
    /// Set by the app that owns the panel, for links that go deeper than a section, such as the leftovers of a deleted app.
    @ObservationIgnored public var openGroup: ((SectionID, String) -> Void)?
    @ObservationIgnored private let openMain: (SectionID?) -> Void
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let notifier: (any AlertNotifying)?
    @ObservationIgnored private let isDryRun: Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamInterval: Double?
    @ObservationIgnored private var speedTask: Task<Void, Never>?
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var gate = NotificationGate()

    public init(monitor: any SystemMonitoring, openMain: @escaping (SectionID?) -> Void, defaults: UserDefaults = MenuKeys.defaults,
                notifier: (any AlertNotifying)? = nil, deepScan: MenuDeepScan? = nil, isDryRun: Bool = Orbit.isDryRun, now: @escaping () -> Date = { Date() }) {
        self.monitor = monitor; self.openMain = openMain; self.defaults = defaults
        MenuTileUpgrade.run(defaults)
        self.deepScan = deepScan
        self.notifier = notifier; self.isDryRun = isDryRun; self.now = now
        status = SharedStatus(defaults: defaults)
        preferences = MenuPreferences(defaults: defaults)
        ignores = AlertIgnores(defaults: defaults)
        notifier?.onOpen = { [weak self] in self?.openPanel() }
    }
    deinit { streamTask?.cancel(); speedTask?.cancel() }

    // MARK: Updates
    public func start() {
        isStarted = true
        restartStream()
        if preferences.notifications { Task { await refreshNotificationPermission(ask: true) } }
    }
    public func stop() {
        isStarted = false
        restartStream()
        speedTask?.cancel()
    }
    /// Pauses while the display sleeps.
    public func setSuspended(_ on: Bool) { isSuspended = on; restartStream() }

    func panelDidOpen() {
        isPanelOpen = true
        deepScan?.refresh()
        reloadShared()
        restartStream()
        if preferences.notifications { Task { await refreshNotificationPermission(ask: false) } }
    }
    func panelDidClose() {
        isPanelOpen = false
        if pendingQuit?.stage != .quitting { pendingQuit = nil }
        ejectMessage = nil
        restartStream()
    }

    private func restartStream() {
        let interval: Double? = isStarted && !isSuspended ? preferences.interval(panelOpen: isPanelOpen) : nil
        guard interval != streamInterval else { return }
        streamInterval = interval
        streamTask?.cancel(); streamTask = nil
        guard let interval else { return }
        let stream = monitor.snapshots(every: interval)
        streamTask = Task { [weak self] in
            for await s in stream {
                guard !Task.isCancelled else { return }
                self?.receive(s)
            }
        }
    }

    public func receive(_ s: SystemSnapshot) {
        snapshot = s
        history.append(HistorySample(s))
        reloadShared()
        refreshAlerts(notify: true)
        if let p = pendingQuit, p.stage == .stillOpen, Self.startTime(p.process.pid) != p.started { pendingQuit = nil }
    }

    /// Picks up changes that the main app made to settings and scan results.
    func reloadShared() {
        let st = SharedStatus(defaults: defaults), pr = MenuPreferences(defaults: defaults), ig = AlertIgnores(defaults: defaults)
        if st != status { status = st }
        if ig != ignores { ignores = ig }
        if pr != preferences {
            let turnedOn = pr.notifications && !preferences.notifications
            preferences = pr
            restartStream()
            if turnedOn { Task { await refreshNotificationPermission(ask: true) } }
        }
    }

    private func refreshAlerts(notify: Bool) {
        let shown = ignores.visible(snapshot?.alerts ?? [], disabled: preferences.disabledAlerts, now: now())
        if shown != alerts { alerts = shown }
        guard notify else { return }
        let fresh = gate.fresh(shown, now: now())
        if preferences.notifications, notificationState == .allowed, !isPanelOpen { fresh.forEach { notifier?.post($0) } }
    }

    // MARK: Settings
    public func update(_ change: (inout MenuPreferences) -> Void) {
        var p = preferences
        change(&p)
        guard p != preferences else { return }
        let turnedOn = p.notifications && !preferences.notifications
        preferences = p
        p.save(to: defaults)
        refreshAlerts(notify: false)
        restartStream()
        if turnedOn { Task { await refreshNotificationPermission(ask: true) } }
    }
    private func refreshNotificationPermission(ask: Bool) async {
        guard let notifier else { notificationState = .denied; return }
        notificationState = await notifier.permission(ask: ask)
    }
    public func ignore(_ alert: SystemAlert, _ period: IgnorePeriod) {
        ignores.ignore(alert, period, now: now())
        ignores.save(to: defaults)
        refreshAlerts(notify: false)
    }
    public func stopIgnoring(_ key: String) {
        ignores.stopIgnoring(key)
        ignores.save(to: defaults)
        refreshAlerts(notify: false)
    }
    public var activeIgnores: [AlertIgnores.Entry] { var i = ignores; i.prune(now: now()); return i.entries }

    // MARK: Derived values
    public var currentDate: Date { now() }
    public var tiles: [TileKind] { TileLayout.visible(preferences, hasBattery: snapshot?.battery != nil) }
    public func content(_ kind: TileKind) -> TileContent {
        if kind == .deepScan, let phase = deepScan?.phase, phase != .idle { return .running(phase) }
        return .make(kind, snapshot: snapshot, status: status, now: now())
    }

    /// Text beside the menu bar icon, or nil for the icon alone.
    public var barText: String? { Self.barText(preferences.barValue, snapshot) }
    public static func barText(_ value: MenuBarValue, _ s: SystemSnapshot?) -> String? {
        guard value != .none else { return nil }
        guard let s else { return "–" }
        switch value {
        case .none: return nil
        case .cpu: return MenuFormat.percent(s.cpuPercent)
        case .memory: return s.memoryTotal > 0 ? MenuFormat.percent(Double(s.memoryUsed) / Double(s.memoryTotal) * 100) : "–"
        case .network: return "↓ " + MenuFormat.rate(s.downloadRate)
        case .battery: return s.battery.map { "\($0.percent)%" }
        }
    }
    /// How much of the icon's ring is filled, or nil for the plain icon.
    public var barGauge: Double? {
        guard let s = snapshot else { return nil }
        switch preferences.barValue {
        case .none, .network: return nil
        case .cpu: return min(max(s.cpuPercent / 100, 0), 1)
        case .memory: return s.memoryTotal > 0 ? min(Double(s.memoryUsed) / Double(s.memoryTotal), 1) : nil
        case .battery: return s.battery.map { Double($0.percent) / 100 }
        }
    }

    // MARK: Actions
    public func open(_ section: SectionID?) {
        closePanel()
        openMain(section)
    }
    /// Opens one group or tab inside a section, or the section when the app has not set `openGroup`.
    public func open(_ section: SectionID, group: String) {
        guard let openGroup else { open(section); return }
        closePanel()
        openGroup(section, group)
    }

    /// Closes the panel first, because it would cover the password prompt. Comes back only to explain a problem.
    public func scanAsAdministrator() {
        guard let deepScan, !deepScan.isActive else { return }
        closePanel()
        Task {
            let ok = await deepScan.scan()
            reloadShared()
            if !ok { openPanel(); route = .detail(.deepScan) }
        }
    }

    public func askToQuit(_ process: ProcessUsage, forceOnly: Bool = false) {
        guard process.canQuit, pendingQuit?.stage != .quitting else { return }
        pendingQuit = PendingQuit(process: process, forceOnly: forceOnly, started: Self.startTime(process.pid))
    }
    public func cancelQuit() { if pendingQuit?.stage != .quitting { pendingQuit = nil } }
    public func confirmQuit(force: Bool) async {
        guard var p = pendingQuit, p.stage == .asking || p.stage == .stillOpen else { return }
        // The process number may belong to something else by now.
        guard Self.startTime(p.process.pid) == p.started else { pendingQuit = nil; return }
        guard !isDryRun else {
            p.stage = .notChanged("Dry run is on, so \(p.process.name) was left open."); pendingQuit = p
            return
        }
        p.stage = .quitting; pendingQuit = p
        if await monitor.quit(pid: p.process.pid, force: force) { pendingQuit = nil } else { p.stage = .stillOpen; pendingQuit = p }
    }

    public func eject(_ volume: URL, name: String) async {
        guard !ejecting.contains(volume) else { return }
        guard !isDryRun else { ejectMessage = "Dry run is on, so \(name) was not ejected."; return }
        ejecting.insert(volume); ejectMessage = nil
        defer { ejecting.remove(volume) }
        do { try await monitor.eject(volume); ejectMessage = "\(name) can be unplugged now." }
        catch { ejectMessage = "\(name) could not be ejected. \(error.localizedDescription)" }
    }

    public func runSpeedTest() {
        guard speedTest != .running else { return }
        speedTest = .running
        speedTask = Task { [weak self, monitor] in
            let outcome: SpeedTest?
            do {
                let r = try await monitor.speedTest()
                outcome = .done(download: r.downloadMbps, upload: r.uploadMbps, latency: r.latencyMs, at: Date())
            } catch is CancellationError { outcome = .idle }
            catch { outcome = .failed(error.localizedDescription) }
            guard let self, let outcome else { return }
            self.speedTest = Task.isCancelled ? .idle : outcome
        }
    }
    public func cancelSpeedTest() { speedTask?.cancel(); speedTest = .idle }

    /// When a process started, used to notice that its number was reused. Nil when it cannot be read.
    private static func startTime(_ pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }
}
