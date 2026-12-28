import Foundation
import Observation
import OrbitCore

/// Runs the other sections together and shows one line for each.
@MainActor @Observable
public final class SmartCareModel {
    public enum Phase: Equatable, Sendable { case idle, scanning, results, working, done }
    public struct Row: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable { case waiting, scanning, ready, attention, clear, failed }
        public var id: SectionID { section }
        public let section: SectionID, title: String, detail: String, value: String, state: State
        /// Group to open, when one group is what the line is about.
        public let groupID: String?
    }
    public static let order: [SectionID] = [.cleanup, .clutter, .protection, .performance, .applications]

    @ObservationIgnored let sections: [SectionID: SectionModel]
    @ObservationIgnored let apps: AppsModel
    public internal(set) var phase = Phase.idle
    public private(set) var finished: Set<SectionID> = []
    public private(set) var hasReport = false
    public private(set) var outcomes: [SectionID: ActionOutcome] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var run = 0

    init(sections: [SectionID: SectionModel], apps: AppsModel) { self.sections = sections; self.apps = apps }

    private func child(_ s: SectionID) -> SectionModel? { sections[s].flatMap { $0.phase == .unavailable ? nil : $0 } }
    private var children: [SectionModel] { Self.order.filter { $0 != .applications }.compactMap(child) }

    public func startScan() {
        guard phase != .scanning, phase != .working, !children.contains(where: { $0.phase == .working }) else { return }
        run += 1
        let mine = run
        phase = .scanning; finished = []; outcomes = [:]
        let children = children
        task = Task {
            await withTaskGroup(of: SectionID.self) { g in
                for c in children { g.addTask { await c.scanAndWait(); return c.section } }
                g.addTask { [apps] in _ = await apps.updatesNow(); return .applications }
                for await s in g where run == mine { finished.insert(s) }
            }
            guard run == mine else { return }
            hasReport = true; phase = .results
        }
    }
    public func cancelScan() {
        guard phase == .scanning else { return }
        run += 1
        task?.cancel()
        for c in children where c.phase == .scanning { c.cancelScan() }
        hasReport = hasReport || !finished.isEmpty
        phase = hasReport ? .results : .idle
    }

    /// Average of every part, so the ring never jumps back.
    public var fraction: Double {
        let c = children
        let parts = c.map { finished.contains($0.section) ? 1 : min($0.phase == .scanning ? $0.progress.fraction ?? 0 : 0, 1) } + [finished.contains(.applications) ? 1 : 0]
        return parts.reduce(0, +) / Double(parts.count)
    }
    public var currentStep: ScanProgress? { children.first { $0.phase == .scanning && !finished.contains($0.section) }?.progress }

    /// For clutter only exact duplicates count here; similar photos and large files need the user's eye.
    private func duplicates(_ m: SectionModel) -> ScanGroup? { m.groups.first { $0.id.lowercased().contains("duplicate") } }

    public var rows: [Row] {
        Self.order.map { s in
            if s == .applications {
                let n = apps.updates.count
                if phase == .scanning, !finished.contains(s) { return Row(section: s, title: s.title, detail: "Checking for updates", value: "", state: .scanning, groupID: nil) }
                guard apps.updatesState == .loaded else { return Row(section: s, title: s.title, detail: "Not checked yet", value: "", state: .waiting, groupID: nil) }
                return Row(section: s, title: s.title, detail: n == 0 ? "No updates found" : "Updates available", value: n == 0 ? "" : countText(n, "update"), state: n == 0 ? .clear : .ready, groupID: nil)
            }
            guard let m = child(s) else { return Row(section: s, title: s.title, detail: "Not available in this build", value: "", state: .failed, groupID: nil) }
            if case .failed(let why) = m.phase { return Row(section: s, title: s.title, detail: why, value: "", state: .failed, groupID: nil) }
            if m.phase == .scanning { return Row(section: s, title: s.title, detail: m.progress.step, value: !m.countsItems && m.progress.bytesFound > 0 ? ByteText.string(m.progress.bytesFound) : "", state: .scanning, groupID: nil) }
            guard m.hasReport else { return Row(section: s, title: s.title, detail: "Not checked yet", value: "", state: .waiting, groupID: nil) }
            switch s {
            case .cleanup:
                return Row(section: s, title: s.title, detail: m.totalBytes == 0 ? "Nothing to clean" : "\(ByteText.string(m.selectedBytes)) selected", value: m.totalBytes == 0 ? "" : ByteText.string(m.totalBytes), state: m.totalBytes == 0 ? .clear : .ready, groupID: nil)
            case .clutter:
                let d = duplicates(m), b = d?.totalBytes ?? 0
                return Row(section: s, title: s.title, detail: b == 0 ? "No duplicate files found" : "\(ByteText.string(d?.selectedBytes ?? 0)) selected", value: b == 0 ? "" : ByteText.string(b), state: b == 0 ? .clear : .ready, groupID: b == 0 ? nil : d?.id)
            case .protection:
                let n = max(m.selectedItems.count, m.threatCount), all = m.groups.reduce(0) { $0 + $1.items.count }
                return Row(section: s, title: s.title, detail: n > 0 ? "Needs your attention" : all > 0 ? "No known threats found, \(countText(all, "item")) to look over" : "No known threats found", value: n > 0 ? countText(n, "item") : "", state: n > 0 ? .attention : .clear, groupID: nil)
            default:
                let n = m.selectedItems.count, all = m.groups.reduce(0) { $0 + $1.items.count }
                return Row(section: s, title: s.title, detail: n > 0 ? "Suggested maintenance" : "\(countText(all, "item")) to look over", value: n > 0 ? countText(n, "task") : "", state: n > 0 ? .ready : .clear, groupID: nil)
            }
        }
    }

    // MARK: Act

    /// Ticked items of every checked section. Emptying the Trash is left out: it belongs to Cleanup, on its own.
    private func parts() -> [ReviewModel.Part] {
        children.filter { $0.hasReport && !$0.isBusy }.compactMap { m in
            var items = m.selectedItems.filter { !$0.isEmptyTrash }
            if m.section == .clutter { items = duplicates(m)?.items.filter { $0.selection != .none } ?? [] }
            return items.isEmpty ? nil : .init(id: m.section.rawValue, section: m.section, title: m.section.title, items: items)
        }
    }
    public var readyBytes: Int64 { parts().reduce(0) { $0 + $1.items.reduce(0) { $0 + $1.selectedBytes } } }
    public var readyTasks: Int { parts().reduce(0) { $0 + $1.items.filter(\.isTask).count } }
    public var hasWork: Bool { !parts().isEmpty }

    func makeReview() -> ReviewModel? {
        let p = parts()
        guard !p.isEmpty else { return nil }
        var remarks: [String] = []
        if !apps.updates.isEmpty { remarks.append("App updates are not included. Open Applications to install them.") }
        if child(.cleanup)?.selectedItems.contains(where: \.isEmptyTrash) == true { remarks.append("Emptying the Trash is not included. Do that in Cleanup.") }
        return ReviewModel(kind: .smartCare, parts: p, remarks: remarks)
    }

    func perform(_ review: ReviewModel) async {
        guard phase == .results else { return }
        phase = .working; outcomes = [:]
        for p in review.parts {
            guard let m = child(p.section) else { continue }
            await m.perform(p.items)
            outcomes[p.section] = m.outcome
        }
        phase = .done
    }
    public var workingProgress: ScanProgress? { children.first { $0.phase == .working }?.progress }
    public var total: ActionOutcome { outcomes.values.reduce(into: ActionOutcome()) { $0.merge($1) } }
    public var canUndo: Bool { children.contains { outcomes[$0.section] != nil && $0.canUndo } }
    public func undo() async {
        for m in children where outcomes[m.section] != nil { if m.canUndo { await m.undo() } else { m.finish() } }
        outcomes = [:]; phase = .results
    }
    public func finish() {
        for m in children where outcomes[m.section] != nil { m.finish() }
        outcomes = [:]; phase = .results
    }
}
