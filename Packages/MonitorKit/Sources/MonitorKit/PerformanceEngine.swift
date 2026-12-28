import AppKit
import OrbitCore
import Foundation

/// Maintenance tasks, login items and background items.
///
/// Task strings: the maintenance names ("flush-dns" and so on), "turn-off:<label>", "turn-on:<label>", "open-login-settings" and,
/// for rows that are only shown, "info:<label>". `ActionOutcome.completedTasks` holds the titles of the items that worked.
public final class PerformanceEngine: SectionEngine {
    public let section = SectionID.performance
    /// Login Items & Extensions in System Settings.
    public static let loginItemsSettings = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
    static let settingsTask = "open-login-settings"

    private let runner: CommandRunning, maintenance: Maintenance
    let launch: LaunchReader, dryRun: Bool
    private let openSettings: @Sendable () async -> Bool

    public convenience init() {
        self.init(runner: ProcessRunner(), folders: LaunchFolders(), dryRun: Orbit.isDryRun) { await MainActor.run { NSWorkspace.shared.open(Self.loginItemsSettings) } }
    }
    init(runner: CommandRunning, folders: LaunchFolders, dryRun: Bool, openSettings: @escaping @Sendable () async -> Bool) {
        self.runner = runner; launch = LaunchReader(folders: folders, runner: runner); maintenance = Maintenance(runner: runner)
        self.dryRun = dryRun; self.openSettings = openSettings
    }

    // MARK: Scan

    public func scan(progress: @escaping ProgressHandler) async throws -> ScanReport {
        progress(ScanProgress(fraction: 0, step: "Maintenance tasks"))
        let tasks = await maintenance.items()
        try Task.checkCancellation()

        progress(ScanProgress(fraction: 0.4, step: "Login items"))
        let (files, unreadable) = launch.entries()
        try Task.checkCancellation()
        progress(ScanProgress(fraction: 0.6, step: "Background items"))
        let state = await launch.state()
        var entries = files
        if let state { entries += await launch.unexplained(state, known: Set(files.map(\.label))) }
        try Task.checkCancellation()

        var login: [ScanItem] = [], background: [ScanItem] = [], off: [ScanItem] = [], daemons: [ScanItem] = []
        for e in entries where !e.label.lowercased().hasPrefix("com.apple.") {
            if e.kind == .daemon { daemons.append(item(e, off: false, canChange: true)); continue }
            let isOff = state?.isOff(e) ?? false
            // An app may contain a helper it never switched on. Only list those that macOS knows about.
            if e.kind == .loginHelper || e.kind == .embeddedAgent, !isOff, state?.loaded.contains(e.label) != true { continue }
            let i = item(e, off: isOff, canChange: state != nil)
            if isOff { off.append(i) } else if e.kind == .loginHelper { login.append(i) } else { background.append(i) }
        }
        // Items turned off earlier whose file is gone or lives elsewhere can still be turned back on.
        let known = Set(entries.map(\.label))
        for (l, isOff) in state?.overrides ?? [:] where isOff && !known.contains(l) && LaunchReader.isSafeLabel(l) && !LaunchReader.isOrbit(l) {
            off.append(ScanItem(id: "launch:" + l, title: l, subtitle: "Off. Its app was not found in Applications. Select it to allow it again.", symbol: "power", action: .task("turn-on:" + l)))
        }
        login.append(ScanItem(id: "login-settings", title: "Apps that open at login", subtitle: "Opens Login Items in System Settings, where you can see and change this list.", symbol: "gearshape", action: .task(Self.settingsTask)))

        func sorted(_ a: [ScanItem]) -> [ScanItem] { a.sorted { ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id) } }
        var groups = [
            ScanGroup(id: "maintenance", title: "Maintenance", subtitle: "One-time tasks. Each says what it does and what it costs.", symbol: "wrench.and.screwdriver", unit: .count, items: tasks),
            ScanGroup(id: "login-items", title: "Login items", subtitle: "App helpers that start when you log in.", symbol: "person.crop.circle.badge.clock", unit: .count, items: login),
            ScanGroup(id: "background-items", title: "Background items", subtitle: "Small programs that run without a window. Turn off the ones you do not need.", symbol: "gearshape.2", unit: .count, items: sorted(background)),
        ]
        if !off.isEmpty { groups.append(ScanGroup(id: "turned-off", title: "Turned off", subtitle: "Items that no longer start. Select one to turn it back on.", symbol: "power", unit: .count, items: sorted(off))) }
        if !daemons.isEmpty { groups.append(ScanGroup(id: "system-daemons", title: "System background items", subtitle: "Run for every user of this Mac. Shown for information.", symbol: "server.rack", unit: .count, items: sorted(daemons))) }

        var notices = ["macOS does not let Orbit read the apps you added under Open at Login. You can see them in System Settings."]
        if state == nil { notices.append("The state of background items could not be read, so they cannot be changed now.") }
        if unreadable > 0 { notices.append("\(unreadable) background item \(unreadable == 1 ? "file" : "files") could not be read.") }
        progress(ScanProgress(fraction: 1, step: "Done"))
        return ScanReport(section: section, groups: groups, notices: notices)
    }

    private func item(_ e: LaunchEntry, off: Bool, canChange: Bool) -> ScanItem {
        var paths: [PathEntry] = []
        if let p = e.plist { paths.append(PathEntry(url: p, isSelected: false, isRemovable: false)) }
        if let p = e.program, p.hasPrefix("/"), p != e.plist?.path {
            paths.append(PathEntry(url: URL(fileURLWithPath: p), isSelected: false, isRemovable: false, note: access(p, F_OK) == 0 || errno != ENOENT ? nil : "This file is missing, so the item does nothing."))
        }
        let icon = e.app.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let name = icon.map { FileManager.default.displayName(atPath: $0.path) }.map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
        let detail = name == nil ? "" : e.label + ". ", action: String, about: String, reason: String?
        if e.kind == .daemon {
            action = "info:" + e.label; about = "Runs in the background for all users."
            reason = "Shown for information. To remove it, uninstall its app."
        } else {
            action = (off ? "turn-on:" : "turn-off:") + e.label
            let owned = e.kind == .loginHelper || e.kind == .embeddedAgent || e.kind == .submitted
            about = off ? (owned ? "Off. Turning it on lets it start at your next login." : "Off. Turning it on starts it now and at every login.")
                : "On. Turning it off stops it now and at login, for your account only. You can turn it back on here."
            reason = LaunchReader.isOrbit(e.label) ? "This belongs to Orbit. Change it in Orbit Settings."
                : !LaunchReader.isSafeLabel(e.label) ? "Its name is unusual, so Orbit leaves it alone."
                : !canChange ? "Its state could not be read." : nil
        }
        return ScanItem(id: (e.kind == .daemon ? "daemon:" : "launch:") + e.label, title: name ?? e.label, subtitle: detail + about, iconURL: icon,
                        symbol: "gearshape.2", paths: paths, action: .task(action), protectedReason: reason)
    }

    // MARK: Act

    public func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome {
        let chosen = items.filter { $0.protectedReason == nil && $0.selection != .none }
        let files = chosen.filter { $0.action == .trashPaths }
        var out = files.isEmpty ? ActionOutcome(wasDryRun: dryRun) : await remover.trash(files, progress: progress)
        let tasks = chosen.compactMap { i -> (ScanItem, String)? in if case .task(let t) = i.action { (i, t) } else { nil } }
        if dryRun {
            out.wasDryRun = true
            out.completedTasks += tasks.map(\.0.title)
            progress(ScanProgress(fraction: 1, step: "Done"))
            return out
        }
        func finish(_ i: ScanItem, _ failure: String?) {
            if let failure { out.failures.append(ActionFailure(name: i.title, reason: failure)) } else { out.completedTasks.append(i.title) }
        }
        var admin: [(ScanItem, MaintenanceTask)] = []
        for (n, (i, task)) in tasks.enumerated() {
            if Task.isCancelled { finish(i, "Stopped before it started."); continue }
            if let m = MaintenanceTask(rawValue: task), m.adminCommand != nil { admin.append((i, m)); continue }
            progress(ScanProgress(fraction: Double(n) / Double(tasks.count), step: i.title, bytesFound: out.bytes))
            if let m = MaintenanceTask(rawValue: task) {
                let r = await maintenance.run(m)
                out.bytes += r.bytes; finish(i, r.failure)
            } else if task == Self.settingsTask { finish(i, await openSettings() ? nil : "System Settings could not be opened.") }
            else if task.hasPrefix("turn-off:") { finish(i, await launch.set(String(task.dropFirst(9)), on: false)) }
            else if task.hasPrefix("turn-on:") { finish(i, await launch.set(String(task.dropFirst(8)), on: true)) }
            else { finish(i, "Orbit does not know this task.") }
        }
        // Last, so the password request does not hold up everything else.
        if !admin.isEmpty {
            if Task.isCancelled { for (i, _) in admin { finish(i, "Stopped before it started.") } }
            else {
                progress(ScanProgress(fraction: Double(tasks.count - admin.count) / Double(tasks.count), step: "Waiting for your password", bytesFound: out.bytes))
                let r = await maintenance.runAdmin(admin.map(\.1))
                for (i, m) in admin { finish(i, r[m] ?? "It did not run.") }
            }
        }
        progress(ScanProgress(fraction: 1, step: "Done", bytesFound: out.bytes))
        return out
    }
}
