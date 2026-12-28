import OrbitCore
import Foundation
import SweepCore

/// Runs the script the user chose, and only the version they approved.
public final class DeepScanService: DeepScanning, @unchecked Sendable {
    static let scopeKey = "deep.scope", scheduleKey = "deep.schedule", scheduleSinceKey = "deep.scheduleSince"
    static let busyMessage = "Another deep scan is running. Try again when it has finished."
    static let changedMessage = "The script changed after you approved it, so it was not started."

    private struct Preview: Equatable { let approval: ScriptApproval, scope: String? }

    let defaults: UserDefaults
    private let work: URL, lockFile: URL, home: URL
    private let user: any Elevating, administrator: any Elevating
    private let isDryRun: Bool, hasAccess: @Sendable () -> Bool
    private let mutex = NSLock()
    // Guarded by `mutex`.
    private var runner: ScriptRunner?, runningMode: DeepMode?, wasStopped = false, preview: Preview?, store: HistoryStore?

    public convenience init(defaults: UserDefaults) {
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Orbit")
        self.init(defaults: defaults, workDirectory: folder.appendingPathComponent("DeepScan"), lockFile: folder.appendingPathComponent("deepscan.lock"),
                  home: FileManager.default.homeDirectoryForCurrentUser, user: DirectElevator(), administrator: OsascriptElevator(), isDryRun: Orbit.isDryRun, hasAccess: { Permissions.hasFullDiskAccess })
    }
    init(defaults: UserDefaults, workDirectory: URL, lockFile: URL, home: URL, user: any Elevating, administrator: any Elevating, isDryRun: Bool, hasAccess: @escaping @Sendable () -> Bool) {
        self.defaults = defaults; work = workDirectory; self.lockFile = lockFile; self.home = home
        self.user = user; self.administrator = administrator; self.isDryRun = isDryRun; self.hasAccess = hasAccess
    }

    // MARK: Script

    public func state() -> DeepScriptState {
        guard let a = ScriptApproval.load(defaults) else {
            let usual = home.appendingPathComponent("scripts/scan-me/scan-and-clean-malware.sh")
            return .none(suggestion: (try? ScriptApproval(approving: usual)) == nil ? nil : usual)
        }
        return switch a.check() { case .same: .ready(a.url, approved: a.date); case .changed: .changed(a.url); case .missing: .missing(a.url) }
    }
    public func approve(_ script: URL) throws { try ScriptApproval(approving: script).save(defaults); mutex.withLock { preview = nil } }
    public func forget() { defaults.removeObject(forKey: ScriptApproval.key); defaults.removeObject(forKey: DeepLast.key); mutex.withLock { preview = nil } }

    public var scope: URL? { defaults.string(forKey: Self.scopeKey).map { URL(fileURLWithPath: $0) } }
    public func setScope(_ folder: URL?) {
        if let folder { defaults.set(folder.path, forKey: Self.scopeKey) } else { defaults.removeObject(forKey: Self.scopeKey) }
        mutex.withLock { preview = nil }
    }

    // MARK: Schedule

    public var schedule: DeepSchedule { defaults.data(forKey: Self.scheduleKey).flatMap { try? JSONDecoder().decode(DeepSchedule.self, from: $0) } ?? DeepSchedule() }
    public func setSchedule(_ s: DeepSchedule) {
        guard s != schedule else { return }
        // A new time counts from now, so choosing one that has passed today does not start a scan at once.
        defaults.set(Date(), forKey: Self.scheduleSinceKey)
        defaults.set(try? JSONEncoder().encode(s), forKey: Self.scheduleKey)
    }

    public var last: DeepLast? { DeepLast.read(defaults) }

    // MARK: Runs

    public var canClean: Bool {
        guard !isDryRun, let a = ScriptApproval.load(defaults), a.check() == .same else { return false }
        return mutex.withLock { preview } == Preview(approval: a, scope: scope?.path)
    }
    /// True while any copy of Orbit runs the script.
    public var isBusy: Bool { RunLock.isTaken(lockFile) }

    public func run(_ mode: DeepMode) -> AsyncStream<DeepEvent> {
        let (stream, out) = AsyncStream<DeepEvent>.makeStream()
        func refuse(_ why: String) -> AsyncStream<DeepEvent> { out.yield(.failed(why)); out.finish(); return stream }

        guard let approval = ScriptApproval.load(defaults) else { return refuse("Choose your malware script in Settings first.") }
        switch approval.check() {
        case .same: break
        case .changed: return refuse(Self.changedMessage)
        case .missing: return refuse("The script is no longer at \(approval.path).")
        }
        let folder = scope?.path
        if let p = ScriptRunner.scopeProblem(folder) { return refuse(p) }
        if mode == .clean {
            if isDryRun { return refuse("This is a test run, so nothing is cleaned.") }
            guard canClean else { return refuse("Preview the clean first.") }
        }
        // Another copy may be looking at the lock for a moment.
        guard let lock = RunLock(lockFile) ?? { usleep(50_000); return RunLock(lockFile) }() else { return refuse(Self.busyMessage) }

        let elevator = VerifyingElevator(base: mode.needsPassword ? administrator : user, approval: approval, token: lock.token)
        let r = ScriptRunner(elevator: elevator, workDirectory: work)
        mutex.withLock { runner = r; runningMode = mode; wasStopped = false }
        let kept = mutex.withLock { () -> Preview? in defer { preview = nil }; return preview }, access = hasAccess()
        let events = r.run(script: approval.url, mode: mode.runMode, scope: folder)
        let began = Date()
        // Not tied to whoever listens: the result is recorded even if the window has gone.
        Task.detached { [self] in
            var parser = LogParser(), result: DeepEvent = .failed("The script did not start.")
            for await e in events {
                switch e {
                case .started: out.yield(.started)
                case .output(let text): parser.consume(text); out.yield(.progress(Self.progress(parser, mode)))
                case .cancelledAtPrompt: result = .cancelled; mutex.withLock { preview = kept }
                case .failed(let why): result = .failed(why)
                case .finished(let status):
                    parser.finish()
                    result = finished(parser.report, status, mode, began, Preview(approval: approval, scope: folder), access)
                }
            }
            mutex.withLock { runner = nil; runningMode = nil }
            // Released before the last event, so whoever gets it can start the next run.
            lock.unlock()
            out.yield(result); out.finish()
        }
        return stream
    }

    private func finished(_ r: SweepCore.ScanReport, _ status: Int32?, _ mode: DeepMode, _ began: Date, _ p: Preview, _ access: Bool) -> DeepEvent {
        let stopped = mutex.withLock { wasStopped }, silent = r.sections.isEmpty && r.logPath == nil
        if silent, status == VerifyingElevator.refusedStatus { return .failed(Self.changedMessage) }
        if silent, stopped { return .cancelled }
        var report = DeepReport(r, mode: mode, endedNormally: status == 0, stopped: stopped, date: began)
        report.scope = folderOnly(p.scope)
        // The script's searches pass over folders they may not read, without a word.
        if !access { report.lackedAccess = true; if report.verdict == .clean { report.verdict = .incomplete } }
        if mode == .preview, report.verdict == .preview, !r.stepSections.isEmpty { mutex.withLock { preview = p } }
        if mode != .preview, report.verdict != .stopped { record(DeepLast(date: report.date, verdict: report.verdict, problems: report.count(.hit), warnings: report.count(.warning), scope: report.scope)) }
        return .finished(report)
    }

    private static func progress(_ p: LogParser, _ mode: DeepMode) -> DeepProgress {
        let r = p.report, title = p.currentSection?.title ?? "Starting"
        if let s = r.stepSections.last, case .step(let i, let n) = s.kind, r.checkSections.isEmpty { return DeepProgress(done: max(i - 1, 0), total: n, step: title, line: p.lastDetailLine) }
        let seen = r.checkSections.count
        return DeepProgress(done: max(seen - 1, 0), total: max(CheckCategory.knownCheckCount, seen), step: title, line: p.lastDetailLine)
    }

    private func record(_ new: DeepLast) { if last?.isSettled(by: new) ?? true { new.write(defaults) } }
    /// Nil for the home folder, which is what a scan covers unless told otherwise.
    private func folderOnly(_ scope: String?) -> String? { scope.flatMap { URL(fileURLWithPath: $0).standardizedFileURL.path == home.standardizedFileURL.path ? nil : $0 } }

    @discardableResult public func stop() -> Bool {
        let (r, mode) = mutex.withLock { () -> (ScriptRunner?, DeepMode?) in
            // A clean that goes on was not stopped, and its result has to say how it ended.
            if runner != nil, runningMode != .clean { wasStopped = true }
            return (runner, runningMode)
        }
        guard let r else { return true }
        if mode == .clean { return r.cancelPrompt() }
        r.stop(); return true
    }

    // MARK: History

    public func history() async -> [DeepRun] {
        guard let a = ScriptApproval.load(defaults) else { return [] }
        var list = await logs(of: a).summaries()
        // A run in progress has no verdict yet.
        if isBusy, let first = list.first, first.verdict == .unknown { list.removeFirst() }
        // Scans started in Terminal or Sweep count too.
        if let n = list.first(where: { $0.kind != .dryRun && $0.verdict != .unknown }), n.date > (last?.date ?? .distantPast).addingTimeInterval(2) {
            record(DeepLast(date: n.date, verdict: DeepRun(n).verdict, problems: n.tally.hits, warnings: n.tally.review, scope: folderOnly(n.scope)))
        }
        return list.map { DeepRun($0, scope: folderOnly($0.scope)) }
    }
    public func report(for run: DeepRun) async -> DeepReport? {
        guard let a = ScriptApproval.load(defaults), let r = try? await logs(of: a).report(for: run.url) else { return nil }
        var d = DeepReport(r, mode: DeepMode(r.kind, asRoot: r.runningAsRoot), endedNormally: true, date: run.date, logURL: run.url)
        d.scope = folderOnly(r.scope); return d
    }
    private func logs(of a: ScriptApproval) -> HistoryStore {
        let folder = a.url.deletingLastPathComponent().appendingPathComponent("log")
        return mutex.withLock {
            if let store, store.logDirectory == folder { return store }
            let s = HistoryStore(logDirectory: folder); store = s; return s
        }
    }
}
