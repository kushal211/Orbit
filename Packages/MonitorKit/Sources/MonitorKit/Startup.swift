import OrbitCore
import Foundation

extension PerformanceEngine: StartupProviding {
    public func startupItems() async -> [StartupItem]? {
        guard let state = await launch.state() else { return nil }
        let files = launch.entries().found, systemOff = await launch.systemOverrides()
        let entries = files + (await launch.unexplained(state, known: Set(files.map(\.label))))
        var out: [StartupItem] = entries.filter { !$0.label.lowercased().hasPrefix("com.apple.") }.map { startupItem($0, state: state, systemOff: systemOff) }
        // Turned off earlier, and the file is gone or lives elsewhere.
        let known = Set(entries.map(\.label))
        for (l, off) in state.overrides where off && !known.contains(l) && LaunchReader.isSafeLabel(l) && !LaunchReader.isOrbit(l) {
            out.append(StartupItem(id: "startup:" + l, label: l, title: l, kind: "Its app was not found", isOn: false))
        }
        return out
    }

    private func startupItem(_ e: LaunchEntry, state: LaunchState, systemOff: [String: Bool]) -> StartupItem {
        let fm = FileManager.default
        func name(_ u: URL) -> String { let n = fm.displayName(atPath: u.path); return n.hasSuffix(".app") ? String(n.dropLast(4)) : n }
        var paths: [PathEntry] = []
        if let p = e.plist { paths.append(PathEntry(url: p, isSelected: false, isRemovable: false)) }
        if let p = e.program, p.hasPrefix("/"), p != e.plist?.path {
            paths.append(PathEntry(url: URL(fileURLWithPath: p), isSelected: false, isRemovable: false, note: access(p, F_OK) == 0 || errno != ENOENT ? nil : "This file is missing, so the item does nothing."))
        }
        let helper = e.kind == .loginHelper ? e.program.map { URL(fileURLWithPath: $0) } : nil
        let icon = [helper, e.app].compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
        let owner = e.app.map(name), title = icon.map(name) ?? e.label
        var kind = switch e.kind { case .loginHelper: "Login item"; case .daemon: "System background item"; default: "Background item" }
        if let owner, owner != title { kind += " of " + owner }

        let owned = e.kind == .loginHelper || e.kind == .embeddedAgent
        let isOn: Bool, control: StartupItem.Control
        if e.kind == .daemon {
            isOn = !(systemOff[e.label] ?? e.disabledByFile)
            control = .settings("Runs for every user of this Mac, so it is changed in System Settings.")
        } else {
            isOn = owned ? state.loaded.contains(e.label) && !state.isOff(e) : !state.isOff(e)
            control = LaunchReader.isOrbit(e.label) ? .locked("This belongs to Orbit. Change it in Orbit Settings.")
                : !LaunchReader.isSafeLabel(e.label) ? .locked("Its name is unusual, so Orbit leaves it alone.")
                // launchctl can allow such an item, but only its app can register it.
                : owned && !isOn && state.overrides[e.label] != true ? .settings("Never turned on. \(owner ?? "Its app") can turn it on in its own settings.")
                : .toggle
        }
        return StartupItem(id: (e.kind == .daemon ? "daemon:" : "startup:") + e.label, label: e.label, title: title, kind: kind, iconURL: icon, paths: paths, isOn: isOn, control: control)
    }

    public func setStartup(_ item: StartupItem, on: Bool) async -> String? {
        guard item.control == .toggle else { return "Orbit does not change this item." }
        return dryRun ? nil : await launch.set(item.label, on: on)
    }
}
