import Foundation
import Observation
import OrbitCore

@MainActor @Observable
public final class StartupModel {
    public enum Tab: String, CaseIterable, Sendable { case all, on, off }
    public enum LoadState: Equatable, Sendable { case idle, loading, loaded, failed }
    public private(set) var items: [StartupItem] = []
    public private(set) var state = LoadState.idle
    /// Items whose switch was just used, until macOS confirms the change.
    public private(set) var changing: Set<String> = []
    public private(set) var failures: [String: String] = [:]
    public var tab = Tab.all
    public var query = ""
    public internal(set) var expanded: Set<String> = []
    @ObservationIgnored private let provider: (any StartupProviding)?
    @ObservationIgnored private var generation = 0

    init(provider: (any StartupProviding)?) { self.provider = provider }

    public func loadIfNeeded() { if state == .idle { reload() } }
    public func reload() { if state != .loading { state = .loading; failures = [:]; Task { await read() } } }
    private func read() async {
        generation += 1
        let mine = generation, found = await provider?.startupItems()
        guard mine == generation else { return }
        if let found { items = found; state = .loaded } else { state = .failed }
    }

    public func count(_ t: Tab) -> Int { t == .all ? items.count : items.filter { $0.isOn == (t == .on) }.count }
    public var visible: [StartupItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return items.filter { i in
            (tab == .all || i.isOn == (tab == .on)) && (q.isEmpty || i.title.localizedCaseInsensitiveContains(q) || i.label.localizedCaseInsensitiveContains(q))
        }
        .sorted { a, b in
            if a.isOn != b.isOn { return a.isOn }
            let o = a.title.localizedStandardCompare(b.title)
            return o == .orderedSame ? a.id < b.id : o == .orderedAscending
        }
    }
    public func toggleExpanded(_ id: String) { if expanded.remove(id) == nil { expanded.insert(id) } }

    /// Returns what to tell the user.
    @discardableResult public func set(_ item: StartupItem, on: Bool) async -> String? {
        guard let provider, item.control == .toggle, item.isOn != on, changing.insert(item.id).inserted else { return nil }
        failures[item.id] = nil
        let problem = await provider.setStartup(item, on: on)
        // The list always shows what macOS reports, not what was asked for.
        await read()
        changing.remove(item.id)
        if let problem { failures[item.id] = problem; return "\(item.title) was not fully changed" }
        return Orbit.isDryRun ? "Test run, nothing was changed" : "\(item.title) is \(on ? "on" : "off")"
    }
}
