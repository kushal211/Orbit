import Foundation
import Observation
import OrbitCore

/// Looks for a newer Orbit, once a day by itself or when asked, and installs it after a click.
@MainActor @Observable
public final class UpdateModel {
    public enum Phase: Equatable { case idle, checking, working(OrbitUpdateStep), installed, failed(String) }
    public private(set) var phase = Phase.idle
    /// The newer version that was found, also when it is skipped.
    public private(set) var found: OrbitUpdate?
    /// Why this copy cannot install it by itself.
    public private(set) var obstacle: String?
    public private(set) var isShowing = false
    /// The result of the last check, for Settings.
    public private(set) var status: String?
    /// Returns why Orbit must not restart now. App/ sets it.
    @ObservationIgnored public var busyReason: @MainActor () -> String? = { nil }
    /// Opens the new version. App/ sets it.
    @ObservationIgnored public var restart: @MainActor () -> Void = {}
    @ObservationIgnored var say: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored private let provider: any OrbitUpdating
    @ObservationIgnored private let settings: OrbitSettings
    @ObservationIgnored private var work: Task<Void, Never>?
    static let interval: TimeInterval = 86_400

    init(_ provider: any OrbitUpdating, settings: OrbitSettings) { self.provider = provider; self.settings = settings }

    public var current: String { provider.current }
    public var isWorking: Bool { if case .working = phase { true } else { false } }
    /// Shown in the side menu, unless this version is skipped.
    public var offered: OrbitUpdate? { found.flatMap { $0.version == settings.skippedUpdate ? nil : $0 } }

    /// The daily check. It says nothing when there is no news, or no connection.
    public func checkIfDue(now: Date = Date(), mayShow: Bool = true) async {
        guard settings.checksForUpdates, phase == .idle, !Orbit.isDryRun else { return }
        // A date in the future comes from a clock that was wrong.
        if let last = settings.lastUpdateCheck, now.timeIntervalSince(last) < Self.interval, last <= now { return }
        guard await look(now) == nil, let u = offered else { return }
        if mayShow, busyReason() == nil { show() } else { status = "Version \(u.version) is available." }
    }
    /// Check for updates, clicked by the user. Shows a skipped version again.
    public func checkNow() async {
        guard phase == .idle || phase == .checking || isFailed else { isShowing = true; return }
        guard phase != .checking else { return }
        if let problem = await look(Date()) { say(problem) } else if found != nil { show() } else if let status { say(status) }
    }
    private var isFailed: Bool { if case .failed = phase { true } else { false } }
    /// Returns what went wrong.
    private func look(_ now: Date) async -> String? {
        phase = .checking; status = nil
        defer { phase = .idle }
        do {
            found = try await provider.latest(); settings.lastUpdateCheck = now
            obstacle = found == nil ? nil : await provider.obstacle()
            status = found.map { "Version \($0.version) is available." } ?? "Orbit \(current) is the newest version."
            return nil
        } catch {
            let m = (error as? OrbitUpdateError)?.message ?? "The check for updates did not work. Try again later."
            status = m; return m
        }
    }

    public func show() { if found != nil { isShowing = true } }
    /// Closes the window. The side menu keeps showing the version.
    public func later() { guard !isWorking, phase != .installed else { return }; phase = .idle; isShowing = false }
    public func skip() { guard let u = found, !isWorking, phase != .installed else { return }; settings.skippedUpdate = u.version; later() }
    public func cancel() { if case .working(.downloading) = phase { work?.cancel() } }

    public func install() {
        guard let u = found, u.download != nil, obstacle == nil, !isWorking, phase != .installed else { return }
        if let why = busyReason() { phase = .failed(why); return }
        phase = .working(.downloading(0))
        work = Task { [weak self, provider] in
            do {
                try await provider.install(u, mayReplace: { [weak self] in await self?.busyReason() }) { [weak self] s in Task { @MainActor in self?.moved(s) } }
                guard let self else { return }; phase = .installed
                if busyReason() == nil { restart() }
            } catch is CancellationError { self?.phase = .idle }
            catch { self?.phase = .failed((error as? OrbitUpdateError)?.message ?? error.localizedDescription) }
        }
    }
    /// Steps arrive one after another but may be delivered late, so they only go forward.
    private func moved(_ s: OrbitUpdateStep) {
        guard case .working(let now) = phase else { return }
        func rank(_ s: OrbitUpdateStep) -> Double { switch s { case .downloading(let f): f; case .checking: 2; case .installing: 3 } }
        if rank(s) > rank(now) { phase = .working(s) }
    }
}

/// The part of the release notes that matters inside the app: from the first heading on.
enum UpdateNotes {
    enum Line: Equatable { case heading(String), bullet(String), text(String) }
    static func lines(_ raw: String) -> [Line] {
        let all = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let start = all.firstIndex { $0.hasPrefix("#") } ?? 0
        return all[start...].prefix(80).map { l in
            if l.hasPrefix("#") { return .heading(l.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)) }
            if l.hasPrefix("- ") || l.hasPrefix("* ") { return .bullet(String(l.dropFirst(2))) }
            return .text(l)
        }
    }
}
