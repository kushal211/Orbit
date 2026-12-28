import Foundation
import OrbitCore

/// Collects progress from any thread. The UI reads the latest value a few times a second, however often an engine reports.
final class ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: ScanProgress?
    func put(_ p: ScanProgress) { lock.withLock { latest = p } }
    func take() -> ScanProgress? { lock.withLock { defer { latest = nil }; return latest } }
}

/// Runs work off the main thread while delivering throttled progress on it. Cancelling the caller cancels the work.
@MainActor func runReporting<T: Sendable>(_ onProgress: @escaping @MainActor (ScanProgress) -> Void,
                                          _ work: @escaping @Sendable (@escaping ProgressHandler) async throws -> T) async throws -> T {
    let relay = ProgressRelay()
    let pump = Task { @MainActor in
        while !Task.isCancelled {
            if let p = relay.take() { onProgress(p) }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }
    defer { pump.cancel() }
    let job = Task.detached(priority: .userInitiated) { try await work { relay.put($0) } }
    return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
}

public enum ItemSort: String, CaseIterable, Sendable, Identifiable {
    case size, name, lastUsed
    public var id: String { rawValue }
    public var title: String { switch self { case .size: "Size"; case .name: "Name"; case .lastUsed: "Last opened" } }
}

extension ScanItem {
    /// The only thing in Orbit that deletes for good. It always gets its own confirmation.
    var isEmptyTrash: Bool {
        guard case .task(let t) = action else { return false }
        return t.lowercased().filter(\.isLetter).contains("emptytrash")
    }
    var isTask: Bool { if case .task = action { true } else { false } }
    /// Duplicate and similar sets: more than one path, all of which could be ticked.
    func isKeepOneSet(in section: SectionID) -> Bool { section == .clutter && paths.count > 1 && paths.allSatisfy(\.isRemovable) }
    func uiSelection(in section: SectionID) -> Selection {
        guard isKeepOneSet(in: section), protectedReason == nil else { return selection }
        let n = paths.filter(\.isSelected).count
        return n == 0 ? .none : n >= paths.count - 1 ? .all : .some
    }
}

struct ByteParts: Equatable {
    let number: String, unit: String
    init(_ b: Int64) {
        guard b > 0 else { number = "0"; unit = "GB"; return }
        let s = ByteText.string(b)
        if let i = s.lastIndex(where: { $0 == " " || $0 == "\u{a0}" || $0 == "\u{202f}" }) {
            number = String(s[..<i]); unit = String(s[s.index(after: i)...])
        } else { number = s; unit = "" }
    }
}

func countText(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n.formatted()) \(n == 1 ? one : many ?? one + "s")" }
