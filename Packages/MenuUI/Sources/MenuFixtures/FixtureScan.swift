import OrbitCore
import Foundation

/// A deep scan that does what the test tells it to. It runs nothing.
public final class FixtureScan: DeepScanning, @unchecked Sendable {
    public var script: DeepScriptState = .ready(URL(fileURLWithPath: "/Users/Shared/scan.sh"), approved: Date(timeIntervalSince1970: 1_790_000_000))
    public private(set) var modes: [DeepMode] = [], stops = 0
    private var out: AsyncStream<DeepEvent>.Continuation?
    public init() {}
    public func send(_ e: DeepEvent) {
        out?.yield(e)
        switch e { case .started, .progress: break; default: out?.finish() }
    }
    public func state() -> DeepScriptState { script }
    public func run(_ mode: DeepMode) -> AsyncStream<DeepEvent> { modes.append(mode); let (s, o) = AsyncStream<DeepEvent>.makeStream(); out = o; return s }
    public func stop() -> Bool { stops += 1; return true }
    public func approve(_ script: URL) throws {}
    public func forget() {}
    public var scope: URL? { nil }
    public func setScope(_ folder: URL?) {}
    public var schedule: DeepSchedule { DeepSchedule() }
    public func setSchedule(_ s: DeepSchedule) {}
    public var last: DeepLast? { nil }
    public var canClean: Bool { false }
    public func history() async -> [DeepRun] { [] }
    public func report(for run: DeepRun) async -> DeepReport? { nil }
}
