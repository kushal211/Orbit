import Foundation
import Observation
import OrbitCore

@MainActor @Observable
public final class RestoreModel {
    public enum Phase: Sendable { case choosing, reading(RestoreProgress), place, comparing(RestoreProgress), review, running(RestoreProgress), done(RestoreReport) }
    public enum Filter: String, CaseIterable, Sendable { case different, new, same, blocked }
    public private(set) var phase = Phase.choosing
    public private(set) var info: ArchiveInfo?
    /// Nil until the user picked one. Orbit does not choose for them.
    public private(set) var place: RestorePlace?
    public private(set) var plan: RestorePlan?
    /// Use the backup's version where a file is different, and set the current one aside.
    public var replacesDifferent = true
    public var filter = Filter.new
    public var query = ""
    public var problem: String?
    /// Everything is in place, and the ring closes.
    public private(set) var isFinishing = false
    @ObservationIgnored private let provider: any BackupProviding
    /// True while a backup runs. Only one of the two may run.
    @ObservationIgnored var isOtherRunning: () -> Bool = { false }
    @ObservationIgnored private var work: Task<Void, Never>?
    /// More rows than anyone reads would only slow the list down. Search reaches the rest.
    static let shownRows = 2_000

    /// Backups in the folder to save in, newest first, and the folder they were found in.
    public private(set) var saved: [SavedBackup] = []
    public private(set) var savedFolder: String?

    init(_ provider: any BackupProviding) { self.provider = provider }

    /// Looks for earlier backups. Without any, the user chooses a file.
    public func look(in folder: String?) async {
        let found = if let folder { await provider.savedBackups(in: URL(fileURLWithPath: folder)) ?? [] } else { [SavedBackup]() }
        if !Task.isCancelled { saved = found; savedFolder = folder }
    }
    /// Backups that were made in one go.
    public var savedRuns: [(date: Date, items: [SavedBackup])] {
        var out: [(date: Date, items: [SavedBackup])] = []
        for s in saved { if out.last?.date == s.date { out[out.count - 1].items.append(s) } else { out.append((s.date, [s])) } }
        return out
    }

    public func choose(_ u: URL) {
        guard !isRunning else { return }
        work?.cancel(); problem = nil; info = nil; plan = nil; place = nil; phase = .reading(RestoreProgress())
        work = Task { [provider] in
            do {
                let i = try await provider.inspect(u) { p in Task { @MainActor in if case .reading = self.phase { self.phase = .reading(p) } } }
                if Task.isCancelled { return }
                info = i; phase = .place
            } catch { if !Task.isCancelled { problem = error.localizedDescription; phase = .choosing } }
        }
    }
    public func pick(_ p: RestorePlace) { if case .place = phase { place = p; problem = nil } }
    public func compare() {
        guard case .place = phase, let info, let place else { return }
        problem = nil; phase = .comparing(RestoreProgress(step: .comparing))
        work = Task { [provider] in
            do {
                let p = try await provider.prepareRestore(info, to: place) { p in Task { @MainActor in if case .comparing = self.phase { self.phase = .comparing(p) } } }
                if Task.isCancelled { return }
                plan = p; query = ""; replacesDifferent = true
                filter = p.count(.different) > 0 ? .different : p.count(.new) > 0 ? .new : p.blocked > 0 ? .blocked : .same
                phase = .review
            } catch { if !Task.isCancelled { problem = error.localizedDescription; phase = .place } }
        }
    }
    public func count(_ f: Filter) -> Int {
        guard let plan else { return 0 }
        return switch f { case .different: plan.count(.different); case .new: plan.count(.new); case .same: plan.count(.same); case .blocked: plan.blocked }
    }
    public var matching: [RestoreChange] {
        (plan?.changes ?? []).filter { c in
            let ok = switch (filter, c.state) { case (.different, .different), (.new, .new), (.same, .same), (.blocked, .blocked): true; default: false }
            return ok && (query.isEmpty || c.path.localizedCaseInsensitiveContains(query))
        }
    }
    /// Files that will be written with the current choice.
    public var willRestore: Int { (plan?.count(.new) ?? 0) + (replacesDifferent ? plan?.count(.different) ?? 0 : 0) }
    /// Why the restore cannot start, or nil.
    public var blockedBecause: String? {
        guard let plan else { return "" }
        if isOtherRunning() { return "A backup is running. Wait until it has finished." }
        if !plan.openApps.isEmpty { return "Quit \(plan.openApps.joined(separator: " and ")) first. Then check again." }
        if !plan.hasRoom { return "Not enough free space. \(ByteText.string(plan.neededBytes)) is needed to unpack, \(ByteText.string(plan.freeBytes)) is free." }
        return willRestore == 0 ? "There is nothing to restore." : nil
    }
    /// Looks again, for example after an app was quit.
    public func checkAgain() { if case .review = phase { phase = .place; compare() } }
    public func start() {
        guard case .review = phase, let plan, blockedBecause == nil else { return }
        phase = .running(RestoreProgress(step: .unpacking))
        let replaces = replacesDifferent
        work = Task { [provider] in
            for await e in provider.restore(plan, replacesDifferent: replaces) {
                switch e { case .progress(let p): phase = .running(p); 
                case .finished(let r):
                    if r.isComplete { isFinishing = true; phase = .running(RestoreProgress(step: .checking, fraction: 1)); try? await Task.sleep(for: BackupModel.finishTime); isFinishing = false }
                    self.plan = nil; phase = .done(r)
                }
            }
            if isRunning { var r = RestoreReport(); r.wasStopped = true; phase = .done(r) }
        }
    }
    public func stop() { if isRunning, !isFinishing { provider.stop() } }
    /// One step back, or to the start after a run.
    public func back() {
        guard !isRunning else { return }
        work?.cancel(); plan = nil
        switch phase { case .review, .comparing: phase = .place; default: info = nil; place = nil; phase = .choosing }
    }
    public var isRunning: Bool { if case .running = phase { true } else { false } }
    var busyFraction: Double? { switch phase { case .running(let p), .reading(let p), .comparing(let p): p.fraction ?? 0.1; default: nil } }
}
