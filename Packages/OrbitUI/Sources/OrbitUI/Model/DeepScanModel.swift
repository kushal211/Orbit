import OrbitCore
import Foundation
import Observation

/// The Deep scan tab of Protection: the user's own malware script.
@MainActor @Observable public final class DeepScanModel {
    public enum Phase: Equatable { case idle, running(DeepMode), result(DeepReport), failed(String) }
    public enum Side: Hashable, Sendable { case results, history }

    /// Which tab Protection shows.
    public var isShowing = false
    public private(set) var phase: Phase = .idle
    public private(set) var progress = DeepProgress(done: 0, total: 0, step: "")
    public private(set) var script: DeepScriptState = .none(suggestion: nil)
    public private(set) var scope: URL?
    public private(set) var schedule = DeepSchedule()
    public private(set) var last: DeepLast?
    public private(set) var canClean = false
    public private(set) var runs: [DeepRun] = []
    public private(set) var historyLoaded = false
    /// The result on screen comes from the run that just ended, not from the history.
    public private(set) var isFresh = false
    public var side: Side = .history
    public var onlyProblems = false
    public var openSections: Set<String> = []
    public var isConfirmingClean = false
    /// Why the last file the user picked was refused.
    public var scriptProblem: String?

    private let provider: any DeepScanning
    public init(_ provider: any DeepScanning) { self.provider = provider; refresh() }

    public var isRunning: Bool { if case .running = phase { true } else { false } }
    /// The password prompt is up. Nothing has started yet.
    public private(set) var isWaitingForPassword = false
    /// A clean that quitting cannot stop.
    public var isCleaning: Bool { phase == .running(.clean) && !isWaitingForPassword }
    public var report: DeepReport? { if case .result(let r) = phase { r } else { nil } }
    /// Clean is offered only on the preview the user just made.
    public var offersClean: Bool { canClean && isFresh && report?.mode == .preview }
    public var shownRuns: [DeepRun] { onlyProblems ? runs.filter(\.isProblem) : runs }

    public func refresh() {
        script = provider.state(); scope = provider.scope; schedule = provider.schedule; last = provider.last; canClean = provider.canClean
    }
    public func loadHistory() async { runs = await provider.history(); historyLoaded = true; last = provider.last }

    // MARK: Settings

    public func choose(_ u: URL) {
        do { try provider.approve(u); scriptProblem = nil } catch { scriptProblem = error.localizedDescription }
        runs = []; historyLoaded = false; refresh()
        Task { await loadHistory() }
    }
    public func forget() { provider.forget(); runs = []; historyLoaded = false; if !isRunning { phase = .idle }; refresh() }
    public func setScope(_ u: URL?) { provider.setScope(u); refresh() }
    public func setSchedule(_ s: DeepSchedule) { provider.setSchedule(s); refresh() }

    // MARK: Runs

    public func scan() { start(.scan) }
    public func scanAsAdministrator() { start(.adminScan) }
    public func previewClean() { start(.preview) }
    /// Asks first. Nothing is removed before `confirmClean`.
    public func askToClean() { refresh(); if offersClean, !isRunning { isConfirmingClean = true } }
    public func confirmClean() { guard isConfirmingClean else { return }; isConfirmingClean = false; start(.clean) }
    /// Returns false when a clean goes on.
    @discardableResult public func stop() -> Bool {
        let stopped = provider.stop()
        if !stopped { isWaitingForPassword = false }
        return stopped
    }

    private func start(_ mode: DeepMode) {
        refresh()
        guard !isRunning, script.isReady, mode != .clean || canClean else { return }
        phase = .running(mode); isWaitingForPassword = mode.needsPassword; openSections = []
        progress = DeepProgress(done: 0, total: 0, step: mode.needsPassword ? "Waiting for your password" : "Starting")
        let events = provider.run(mode)
        Task {
            for await e in events {
                switch e {
                case .started: isWaitingForPassword = false; progress.step = "Starting"
                case .progress(let p): progress = p
                case .finished(let r): isWaitingForPassword = false; refresh(); show(r, fresh: true)
                case .cancelled: isWaitingForPassword = false; phase = .idle
                case .failed(let why): isWaitingForPassword = false; phase = .failed(why)
                }
            }
            isWaitingForPassword = false; refresh(); await loadHistory()
        }
    }
    private func show(_ r: DeepReport, fresh: Bool) {
        isFresh = fresh; phase = .result(r); side = .results
        // Problems are open from the start.
        openSections = Set(r.groups.flatMap { g in g.sections.filter { $0.status == .hit }.map { Self.key(g, $0) } })
    }
    public func open(_ run: DeepRun) { guard !isRunning else { return }; Task { if let r = await provider.report(for: run), !isRunning { show(r, fresh: false) } } }
    public func closeReport() { if !isRunning { phase = .idle; side = .history } }
    static func key(_ g: DeepGroup, _ s: DeepSection) -> String { "\(g.id)/\(s.id)" }
    public func toggle(_ g: DeepGroup, _ s: DeepSection) { openSections.formSymmetricDifference([Self.key(g, s)]) }
}

extension DeepVerdict {
    var title: String {
        switch self {
        case .clean: "Nothing detected"
        case .incomplete: "Nothing detected, some checks skipped"
        case .problems: "Problems found"
        case .preview: "Preview"
        case .stopped: "Stopped"
        case .unknown: "No result"
        }
    }
    var symbol: String {
        switch self {
        case .clean: "checkmark"; case .incomplete: "checkmark.circle.badge.questionmark"; case .problems: "exclamationmark.triangle"
        case .preview: "list.bullet.clipboard"; case .stopped: "stop.circle"; case .unknown: "questionmark.circle"
        }
    }
    var color: RGB {
        switch self { case .clean: OrbitColor.good; case .problems: OrbitColor.danger; case .incomplete, .unknown: OrbitColor.button; case .preview, .stopped: OrbitColor.rest }
    }
}
extension DeepMode {
    var title: String { switch self { case .scan: "Scan"; case .adminScan: "Scan as administrator"; case .preview: "Preview"; case .clean: "Clean" } }
}
extension DeepStatus {
    var symbol: String { switch self { case .pass: "checkmark.circle.fill"; case .info: "info.circle"; case .skipped: "forward.circle"; case .warning: "exclamationmark.circle.fill"; case .hit: "xmark.octagon.fill" } }
    var color: RGB { switch self { case .pass: OrbitColor.good; case .info, .skipped: OrbitColor.rest; case .warning: OrbitColor.button; case .hit: OrbitColor.danger } }
    var spoken: String { switch self { case .pass: "Passed"; case .info: "Information"; case .skipped: "Skipped"; case .warning: "Worth a look"; case .hit: "Problem" } }
}
