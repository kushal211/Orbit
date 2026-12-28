import OrbitCore
import Foundation

/// Finds caches, logs and leftovers. Scanning only reads. Files are removed through SafeRemover, and the Trash is emptied by Finder.
public struct CleanupEngine: SectionEngine {
    /// The item id and task name for emptying the Trash.
    public static let emptyTrashID = "empty-trash"
    public let section = SectionID.cleanup

    private let policy: RemovalPolicy, home: URL
    private let appIndex: @Sendable () -> AppIndex
    private let runningPrograms: @Sendable () -> RunningPrograms
    private let emptyTrash: @Sendable () async throws -> Void

    public init(policy: RemovalPolicy = RemovalPolicy(), home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(policy: policy, home: home, appIndex: { AppIndex.installed(home: home) }, runningPrograms: { .current() }) {
            // Finder always empties the real Trash, so this must never run for another home folder.
            guard Self.isRealHome(home) else { throw TrashError(message: "This Trash does not belong to the signed-in user.") }
            try await Self.askFinderToEmptyTrash()
        }
    }
    init(policy: RemovalPolicy, home: URL, appIndex: @escaping @Sendable () -> AppIndex, runningPrograms: @escaping @Sendable () -> RunningPrograms,
         emptyTrash: @escaping @Sendable () async throws -> Void) {
        self.policy = policy; self.home = home.standardizedFileURL
        self.appIndex = appIndex; self.runningPrograms = runningPrograms; self.emptyTrash = emptyTrash
    }
    static func isRealHome(_ home: URL) -> Bool { FS.real(home.path).map { $0 == FS.real(NSHomeDirectory()) } ?? false }
    private var isRealHome: Bool { Self.isRealHome(home) }

    static let groups: [Collector.Group] = [
        .init(id: "app-caches", title: "App caches", subtitle: "Apps build these again when needed", symbol: "shippingbox", unit: .bytes, smallest: 65_536),
        .init(id: "browsers", title: "Browser caches", subtitle: "Saved copies of web pages. History and sign-ins stay.", symbol: "globe", unit: .bytes, smallest: 65_536),
        .init(id: "logs", title: "Logs", subtitle: "Records apps write about their own work", symbol: "doc.text", unit: .bytes, smallest: 16_384),
        .init(id: "xcode", title: "Xcode", subtitle: "Build data, device support, archives and simulators", symbol: "hammer", unit: .bytes, smallest: 1),
        .init(id: "developer", title: "Developer tools", subtitle: "Package downloads and build caches", symbol: "terminal", unit: .bytes, smallest: 1),
        .init(id: "ai-tools", title: "AI tools", subtitle: "Caches, logs and old versions. Your chats and settings stay.", symbol: "sparkles", unit: .bytes, smallest: 1),
        .init(id: "ai-models", title: "Local AI models", subtitle: "Large downloads. Choose the ones you no longer use.", symbol: "brain", unit: .bytes, smallest: 1),
        .init(id: "installers", title: "Installers", subtitle: "Disk images and packages in Downloads", symbol: "opticaldiscdrive", unit: .bytes, smallest: 1),
        .init(id: "mail", title: "Mail downloads", subtitle: "Attachments you opened in Mail", symbol: "paperclip", unit: .bytes, smallest: 1),
        .init(id: "backups", title: "Device backups", subtitle: "iPhone and iPad backups on this Mac", symbol: "iphone", unit: .bytes, smallest: 1),
        .init(id: "broken", title: "Broken settings", subtitle: "Damaged preferences and background items without a program", symbol: "wrench.adjustable", unit: .count, smallest: 0),
        .init(id: "trash", title: "Trash", subtitle: "Files you already removed", symbol: "trash", unit: .bytes, smallest: 0),
    ]

    public func scan(progress: @escaping ProgressHandler) async throws -> ScanReport {
        let meter = ProgressMeter(progress), real = isRealHome
        meter.report("Installed apps", fraction: 0, force: true)
        let collector = Collector(policy: policy, running: runningPrograms(), apps: appIndex())
        let access = !real || Permissions.hasFullDiskAccess
        let scan = CleanupScan(home: home, collector: collector, canReadProtected: access, includesSystem: real)
        var notices: [String] = []
        if !access { notices.append("Full Disk Access is off, so sandboxed apps, Mail downloads, device backups and possibly the Trash are not included.") }

        // Specific scanners come first, so a folder they know is not listed again as a plain app cache.
        let steps: [(String, () async -> [String])] = [
            ("Browser caches", { scan.browsers(); return [] }), ("Developer tools", { scan.developerTools(); return [] }), ("Xcode", { await scan.xcode() }),
            ("AI tools", { scan.aiTools(); return [] }), ("Local AI models", { scan.models(); return [] }), ("App caches", { scan.appCaches(); return [] }),
            ("Logs", { scan.logs(); return [] }), ("Installers", { scan.installers(); return [] }), ("Mail downloads", { scan.mailDownloads(); return [] }),
            ("Device backups", { scan.deviceBackups(); return [] }), ("Broken settings", { scan.broken(); return [] }), ("Trash", { scan.trash() }),
        ]
        for (n, s) in steps.enumerated() {
            try Task.checkCancellation()
            meter.report(s.0, fraction: 0.2 * Double(n) / Double(steps.count), force: true)
            notices += await s.1()
        }
        let groups = try await measure(collector.items, meter: meter)
        meter.report("Done", fraction: 1, force: true)
        return ScanReport(section: .cleanup, groups: groups, notices: notices)
    }

    private func measure(_ found: [String: [ScanItem]], meter: ProgressMeter) async throws -> [ScanGroup] {
        struct Job: Sendable { let group: Collector.Group, item: Int, path: Int, entry: PathEntry }
        var jobs: [Job] = []
        for g in Self.groups {
            for (i, item) in (found[g.id] ?? []).enumerated() {
                for (p, e) in item.paths.enumerated() where e.bytes == nil { jobs.append(Job(group: g, item: i, path: p, entry: e)) }
            }
        }
        let count = Double(max(1, jobs.count))
        let sizes = try await parallelMap(jobs) { n, job -> Int64 in
            meter.report(job.group.title, fraction: 0.2 + 0.8 * Double(n) / count, path: job.entry.url)
            let b = FileSizer.allocatedBytes(of: job.entry.url)
            meter.report(job.group.title, fraction: 0.2 + 0.8 * Double(n) / count, path: job.entry.url, group: job.group.id, adding: b)
            return b
        }
        var found = found
        for (job, bytes) in zip(jobs, sizes) { found[job.group.id]![job.item].paths[job.path].bytes = bytes }
        return Self.groups.compactMap { g in
            var items = (found[g.id] ?? []).compactMap { item -> ScanItem? in
                var item = item
                if g.unit == .bytes, item.action == .trashPaths { item.paths.removeAll { $0.bytes == 0 && $0.isRemovable } }
                item.paths.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
                return item.paths.contains(where: { $0.isRemovable || item.action != .trashPaths }) && item.totalBytes >= g.smallest ? item : nil
            }
            guard !items.isEmpty else { return nil }
            items.sort { $0.totalBytes != $1.totalBytes ? $0.totalBytes > $1.totalBytes : $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return ScanGroup(id: g.id, title: g.title, subtitle: g.subtitle, symbol: g.symbol, unit: g.unit, items: items)
        }
    }

    // MARK: Actions

    public func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome {
        var out = ActionOutcome(wasDryRun: await remover.trash([]).wasDryRun || Orbit.isDryRun)
        // The Trash is emptied first. Files moved there by this same cleanup can then still be put back.
        for item in items where item.protectedReason == nil && item.isTaskSelected && item.action == .task(Self.emptyTrashID) {
            progress(ScanProgress(step: "Emptying the Trash"))
            if let reason = await emptyTrash(item, dryRun: out.wasDryRun) { out.failures.append(ActionFailure(name: item.title, reason: reason)) }
            else { out.completedTasks.append(Self.emptyTrashID); out.bytes += item.totalBytes }
        }
        let checked = Self.withoutBusy(items, running: runningPrograms())
        out.failures += checked.failures
        let items = checked.items, done = out.bytes
        out.merge(await remover.trash(items) { p in var p = p; p.bytesFound += done; progress(p) })
        return out
    }

    /// An app can be opened after the scan. Its files are then left alone, unless the row already said so when the user ticked it.
    static func withoutBusy(_ items: [ScanItem], running: RunningPrograms) -> (items: [ScanItem], failures: [ActionFailure]) {
        let tools = ["ai-tools:claude-code": "claude", "ai-tools:codex": "codex", "ai-tools:gemini": "gemini"]
        let isBuilding = CleanupScan.buildTools.contains { running.isRunning(named: $0) }
        var out = items, failures: [ActionFailure] = []
        for i in out.indices where out[i].protectedReason == nil && out[i].action == .trashPaths && out[i].selection != .none {
            let item = out[i]
            let reason: String? = item.iconURL.map { running.isRunning(from: $0) } == true || tools[item.id].map { running.isRunning(named: $0) } == true ? "It was opened after the scan. Quit it and try again."
                : isBuilding && item.id.hasPrefix("xcode:") ? "A build started after the scan. Try again when it is done." : nil
            var stopped = false
            for p in item.paths.indices where item.paths[p].isSelected {
                if let n = item.paths[p].note, ["is open.", "is running", "program is running"].contains(where: n.contains) { continue }
                guard reason != nil || running.isRunning(from: item.paths[p].url) else { continue }
                out[i].paths[p].isSelected = false; stopped = true
            }
            if stopped { failures.append(ActionFailure(name: item.title, reason: reason ?? "A program started from here after the scan. Quit it and try again.")) }
        }
        return (out, failures)
    }

    /// Returns the reason when it did not work.
    private func emptyTrash(_ item: ScanItem, dryRun: Bool) async -> String? {
        if Task.isCancelled { return "Stopped before it was emptied." }
        guard let now = CleanupScan.trashContents(home: home, includesSystem: isRealHome) else { return "The Trash could not be read. Turn on Full Disk Access and scan again." }
        // Only what was reviewed may be deleted for good.
        let reviewed = Dictionary(item.paths.map { ($0.url.path, $0.identity) }, uniquingKeysWith: { a, _ in a })
        for u in now {
            let path = u.standardizedFileURL.path
            guard let id = reviewed[path], let id, id == FileIdentity(path: path) else { return "The Trash changed after the scan. Scan again to review it." }
        }
        if dryRun || now.isEmpty { return nil }
        do { try await emptyTrash(); return nil }
        catch let e as TrashError { return e.message }
        catch { return error.localizedDescription }
    }

    struct TrashError: Error { let message: String }
    private static let askFinderToEmptyTrash: @Sendable () async throws -> Void = {
        guard !Orbit.isDryRun else { return }
        let r = try await Tool.run("/usr/bin/osascript", ["-e", "with timeout of 900 seconds", "-e", "tell application \"Finder\" to empty trash", "-e", "end timeout"], timeout: 920)
        if r.timedOut { throw TrashError(message: "Finder took too long to answer.") }
        guard r.status == 0 else {
            if r.error.contains("-1743") { throw TrashError(message: "Orbit may not control Finder. Allow it in System Settings, Privacy & Security, Automation.") }
            if r.error.contains("-128") { throw TrashError(message: "Emptying the Trash was cancelled in Finder.") }
            throw TrashError(message: "Finder could not empty the Trash.")
        }
    }
}
