import AppKit
import OrbitCore
import SweepCore

/// Starts scheduled scans from the menu bar app. Always read-only and without a password.
@MainActor public final class DeepScheduler {
    private let service: DeepScanService, now: () -> Date
    private let notify: (_ title: String, _ body: String) -> Void
    private var timer: Timer?, wake: NSObjectProtocol?, isRunning = false

    public init(service: DeepScanService, now: @escaping () -> Date = { Date() }, notify: @escaping (_ title: String, _ body: String) -> Void) {
        self.service = service; self.now = now; self.notify = notify
    }

    /// Due once when at least one planned time has passed since the last start, however many were missed.
    nonisolated static func isDue(_ s: DeepSchedule, since: Date, now: Date, calendar: Calendar = .current) -> Bool {
        guard let f = ScheduleFrequency(rawValue: s.frequency.rawValue) else { return false }
        let c = ScheduleConfig(enabled: true, frequency: f, minute: s.minute, hour: s.hour, weekday: s.weekday, day: s.day)
        return c.nextRun(after: since, calendar: calendar).map { $0 <= now } ?? false
    }

    public func start() {
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common); timer = t
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        check()
    }
    /// Ends the timer, and a scan in progress.
    public func invalidate() {
        timer?.invalidate(); timer = nil
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        wake = nil
        if isRunning { service.stop() }
    }
    private func check() { Task { await tick() } }

    func tick() async {
        let d = service.defaults, t = now(), s = service.schedule
        guard !isRunning, s.frequency != .off else { return }
        guard let since = d.object(forKey: DeepScanService.scheduleSinceKey) as? Date else { d.set(t, forKey: DeepScanService.scheduleSinceKey); return }
        // The clock was ahead when this was stored.
        guard since <= t else { d.set(t, forKey: DeepScanService.scheduleSinceKey); return }
        // While another run holds the lock the scan stays due and starts afterwards.
        guard Self.isDue(s, since: since, now: t), !service.isBusy else { return }
        isRunning = true
        defer { isRunning = false }
        d.set(t, forKey: DeepScanService.scheduleSinceKey)
        switch service.state() {
        case .ready: break
        case .none: return notify("Scheduled deep scan skipped", "No script is chosen. Choose one in Orbit's Settings.")
        case .missing: return notify("Scheduled deep scan skipped", "The script is no longer where it was. Choose it again in Orbit's Settings.")
        case .changed: return notify("Scheduled deep scan skipped", "The script changed. Approve it in Orbit's Settings to continue.")
        }
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Scheduled deep scan")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        // Counted from the end, so an hourly scan that takes longer than an hour still leaves a pause.
        defer { d.set(now(), forKey: DeepScanService.scheduleSinceKey) }
        for await e in service.run(.scan) {
            switch e {
            case .finished(let r): if let m = Self.message(r) { notify(m.title, m.body) }
            case .failed(let why): notify("Scheduled deep scan did not run", why)
            default: break
            }
        }
    }
    /// Nil when there is nothing to announce.
    public nonisolated static func message(_ r: DeepReport) -> (title: String, body: String)? {
        let n = r.count(.hit), w = r.count(.warning)
        let extra = (w > 0 ? "\(w) \(w == 1 ? "warning" : "warnings") to look at. " : "") + (r.lackedAccess ? "Full Disk Access is off, so some folders may not have been read. " : "")
        return switch r.verdict {
        case .clean: ("Deep scan: nothing detected", extra + "All checks ran.")
        case .incomplete: ("Deep scan: nothing detected", extra + (r.count(.skipped) > 0 ? "Some checks were skipped." + (r.mode == .adminScan ? "" : " Scan as administrator in Orbit to run them all.") : "Some checks could not run fully."))
        case .problems: ("Deep scan found \(n == 1 ? "1 problem" : n > 1 ? "\(n) problems" : "problems")", "Open Protection in Orbit to look at the details.")
        case .unknown: ("Deep scan ended without a result", "Open Protection in Orbit to see the log.")
        case .stopped, .preview: nil
        }
    }
}
