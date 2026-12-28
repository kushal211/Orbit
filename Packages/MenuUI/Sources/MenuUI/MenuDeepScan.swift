import OrbitCore
import Foundation
import Observation

/// Starts a deep scan as administrator from the panel and follows it. The scan only reads.
@Observable @MainActor
public final class MenuDeepScan {
    public enum Phase: Equatable { case idle, password, running(DeepProgress), stopping }
    public private(set) var phase: Phase = .idle
    /// Why the last start did not work.
    public private(set) var problem: String?
    /// A script is chosen and is still the version the user approved.
    public private(set) var isReady = false
    public var isActive: Bool { phase != .idle }

    @ObservationIgnored private let provider: any DeepScanning
    @ObservationIgnored private let announce: (DeepReport) -> Void
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    public init(_ provider: any DeepScanning, announce: @escaping (DeepReport) -> Void = { _ in }) {
        self.provider = provider; self.announce = announce
        refresh()
    }
    /// Reads the script, so it is called when the panel opens and not with every update.
    public func refresh() { let r = provider.state().isReady; if r != isReady { isReady = r } }

    /// Returns when the scan has ended. False when nothing ran because of a problem, which the panel then shows.
    @discardableResult func scan() async -> Bool {
        guard !isActive else { return true }
        refresh(); problem = nil
        phase = .password
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Deep scan")
        defer { activity.map(ProcessInfo.processInfo.endActivity); activity = nil; phase = .idle }
        for await e in provider.run(.adminScan) {
            switch e {
            case .started: if phase == .password { phase = .running(DeepProgress(done: 0, total: 0, step: "Starting")) }
            case .progress(let p): if phase != .stopping { phase = .running(p) }
            case .finished(let r): announce(r)
            case .cancelled: break
            case .failed(let why): problem = why
            }
        }
        return problem == nil
    }
    public func stop() {
        guard isActive else { return }
        phase = .stopping
        provider.stop()
    }
}
