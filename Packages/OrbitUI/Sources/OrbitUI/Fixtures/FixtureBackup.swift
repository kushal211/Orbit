import Foundation
import OrbitCore

/// Sample backups for tests and pictures. It reads and writes nothing.
public final class FixtureBackup: BackupProviding, @unchecked Sendable {
    public var plan: BackupPlan?, report: BackupReport?, info: ArchiveInfo, restorePlan: RestorePlan?, restoreReport: RestoreReport, failure: String?, delay: Duration, unfinished: [URL] = []
    public private(set) var prepared: [BackupChoices] = [], passwords: [String?] = [], replaced: [Bool] = [], stops = 0
    static func h(_ p: String) -> String { Fixtures.home(p).path }
    public static let drive = URL(fileURLWithPath: "/Volumes/Backup SSD/Orbit"), stamp = "2026-12-28_12-05-31"
    public init(plan: BackupPlan? = nil, report: BackupReport? = nil, info: ArchiveInfo? = nil, restorePlan: RestorePlan? = nil, restoreReport: RestoreReport? = nil, failure: String? = nil, delay: Duration = .zero) {
        self.plan = plan; self.report = report; self.info = info ?? Self.agents; self.restorePlan = restorePlan; self.failure = failure; self.delay = delay
        var r = RestoreReport(); r.restored = 15; r.same = 280; r.setAside = 12; r.destination = Fixtures.home(""); r.replacedFolder = Fixtures.home("Orbit replaced files/\(Self.stamp)")
        self.restoreReport = restoreReport ?? r
    }
    static func agent(_ id: String, _ title: String, _ paths: [String], symbol: String = "sparkles", note: String? = nil) -> BackupItem { var i = BackupItem(id: id, title: title, symbol: symbol, kind: .group, paths: paths.map(h), archiveName: id, holdsSecrets: true); i.isAgent = true; i.note = note; return i }
    /// Not in the first list, because the sample plan uses its order.
    static let moreAgents = [agent("gemini", "Gemini and Antigravity", [".gemini", ".antigravity"]), agent("grok", "Grok", [".grok"]), agent("cursor", "Cursor", [".cursor", "Library/Application Support/Cursor"], symbol: "cursorarrow"),
                             agent("ollama", "Ollama", [".ollama"], symbol: "cube"), agent("found:.newtool", "Newtool", [".newtool"], symbol: "questionmark.folder", note: "Not a tool Orbit knows, but its files look like an AI tool.")]
    static let items: [BackupItem] = [
        agent("claude", "Claude", [".claude", ".claude.json", "Library/Application Support/Claude", "claude-memory"], symbol: "sparkles"),
        agent("agents", "Agents", [".agents"], symbol: "person.2"),
        agent("codex", "ChatGPT and Codex", [".codex", "Library/Application Support/Codex"], symbol: "chevron.left.forwardslash.chevron.right"),
        BackupItem(id: "downloads", title: "Downloads", symbol: "arrow.down.circle", kind: .folder, paths: [h("Downloads")], archiveName: "Downloads"),
        BackupItem(id: "documents", title: "Documents", symbol: "doc", kind: .folder, paths: [h("Documents")], archiveName: "Documents"),
        BackupItem(id: "desktop", title: "Desktop", symbol: "menubar.dock.rectangle", kind: .folder, paths: [h("Desktop")], archiveName: "Desktop"),
        BackupItem(id: "profiles", title: "Provisioning profiles", symbol: "checkmark.seal", kind: .group, paths: [h("Library/Developer/Xcode/UserData/Provisioning Profiles")], archiveName: "provisioning-profiles"),
        BackupItem(id: "certificates", title: "Keychain certificates", symbol: "key", kind: .certificates, paths: [h("Library/Keychains/login.keychain-db")], archiveName: "Keychain", holdsSecrets: true),
    ]
    /// Ticked as in the pictures.
    public static var choices: BackupChoices {
        var c = BackupChoices(); c.groups = ["claude", "certificates"]; c.folder = drive.path; c.showsHidden = false
        c.toggle(h("Downloads")); c.toggle(h("Projects")); c.toggle(h("Projects/Harbor")); return c
    }
    public static var fullPlan: BackupPlan {
        func item(_ n: Int, _ bytes: Int64, _ files: Int) -> BackupPlanItem { BackupPlanItem(item: items[n], outputName: items[n].kind == .certificates ? "Keychain-\(stamp)" : "\(items[n].archiveName)-backup-\(stamp).tar.gz", bytes: bytes, files: files) }
        var p = item(3, 2_600_000_000, 1_204); p.cloudFiles = 14; p.cloudBytes = 320_000_000
        let work = BackupPlanItem(item: BackupItem(id: h("Projects"), title: "Projects", symbol: "folder", kind: .folder, paths: [h("Projects")], archiveName: "Projects"), excluded: [h("Projects/Harbor")], outputName: "Projects-backup-\(stamp).tar.gz", bytes: 18_400_000_000, files: 210_455)
        var out = BackupPlan(items: [item(0, 2_610_000_000, 41_020), p, work, item(7, 0, 18)], folder: drive)
        out.volumeName = "Backup SSD"; out.freeBytes = 318_000_000_000; out.macFreeBytes = 225_000_000_000; out.isOpenToAll = true; out.openApps = ["Claude"]
        out.earlier = [EarlierBackup(path: h("Downloads/old/Projects-backup-2026-12-26_15-25-06.tar.gz"), bytes: 1_600_000_000), EarlierBackup(path: h("Downloads/old/claude-backup-2026-12-26_15-24-54.tar.gz"), bytes: 770_000_000)]
        return out
    }
    public static let goodReport = BackupReport(results: [("Claude", "claude", 1_900_000_000), ("Downloads", "Downloads", 1_200_000_000), ("Projects", "Projects", 7_700_000_000)].map { t, n, b in BackupResult(id: n, title: t, output: drive.appendingPathComponent("\(n)-backup-\(stamp).tar.gz"), bytes: Int64(b)) }, folder: drive)
    public static var mixedReport: BackupReport {
        var r = goodReport
        r.results[0].changed = [h(".claude/history.jsonl"), h(".claude/sessions/today.jsonl")]
        r.results[1].missed = [h("Downloads/locked.dmg")]
        r.results[2] = BackupResult(id: "Projects", title: "Projects", failure: "The drive is full. Emptying the Trash frees the space of the unfinished file.")
        return r
    }
    static let agents = ArchiveInfo(url: drive.appendingPathComponent("agents-backup-2026-12-26_15-23-51.tar.gz"), identity: nil, modified: Date(timeIntervalSince1970: 1_798_278_831), entries: {
        let root = String(h(".agents").dropFirst())
        return [ArchiveEntry(path: root, kind: .folder), ArchiveEntry(path: root + "/skills", kind: .folder)] + (0..<295).map { ArchiveEntry(path: root + "/skills/note-\($0).md", kind: .file, bytes: 11_800, sha256: "0") }
    }())
    public static var fullRestorePlan: RestorePlan {
        let names = ["design/rules.md", "design/palette.md", "review/checklist.md", "release/steps.md"]
        let changes = names.map { RestoreChange(path: h(".agents/skills/" + $0), state: .different, bytes: 11_800) }
            + [RestoreChange(path: h(".agents/skills/animation"), state: .new, bytes: 35_400, files: 3), RestoreChange(path: h(".agents/index"), state: .blocked("A folder is there now."), bytes: 800)]
            + (0..<280).map { RestoreChange(path: h(".agents/skills/note-\($0).md"), state: .same, bytes: 11_800) }
        return RestorePlan(info: agents, place: .original, destination: Fixtures.home(""), changes: changes, freeBytes: 225_000_000_000, neededBytes: 3_500_000, replacedFolder: Fixtures.home("Orbit replaced files/\(stamp)"))
    }

    public func suggestions() async -> [BackupItem] { Self.items + Self.moreAgents }
    public func contents(of folder: String, showsHidden: Bool) async -> [BrowserEntry]? {
        if folder.hasSuffix("/Private") { return nil }
        let names = folder == NSHomeDirectory() ? (showsHidden ? [".agents", ".claude", ".codex", ".ssh"] : []) + ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Private", "Projects"] : ["Harbor", "Notes", "Website"]
        let base = folder == "/" ? "/" : folder + "/"
        return names.map { BrowserEntry(path: base + $0, name: $0, isFolder: true) } + [BrowserEntry(path: base + "todo.txt", name: "todo.txt", isFolder: false)]
    }
    public func isFolder(_ path: String) async -> Bool { !path.hasSuffix(".json") && !path.hasSuffix(".txt") }
    public func measure(_ paths: [String], excluding: [String]) async -> Int64 {
        let known: [String: Int64] = ["Downloads": 2_600_000_000, "Documents": 228_000_000, "Desktop": 1_900_000_000, "Projects": 45_000_000_000, "Movies": 12_400_000_000, "Pictures": 8_100_000_000, "todo.txt": 4_096]
        return paths.reduce(0) { $0 + (known[($1 as NSString).lastPathComponent] ?? 640_000_000) } - excluding.reduce(0) { $0 + ($1.contains("Projects") ? 26_600_000_000 : 240_000_000) }
    }
    public func leftovers(in folder: URL) async -> [URL] { unfinished }
    public var saved: [SavedBackup]? = [("Projects", "2026-12-28_12-05-31", 7_700_000_000), ("Claude", "2026-12-28_12-05-31", 1_900_000_000), ("Keychain certificates", "2026-12-28_12-05-31", nil), ("agents", "2026-12-26_15-23-51", 1_200_000), ("Projects", "2026-12-26_15-23-51", 7_600_000_000)].map { (n: String, d: String, b: Int64?) in
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return SavedBackup(url: drive.appendingPathComponent(b == nil ? "Keychain-\(d)" : "\(n)-backup-\(d).tar.gz"), name: n, date: f.date(from: d)!, bytes: b, isCertificates: b == nil)
    }
    public func savedBackups(in folder: URL) async -> [SavedBackup]? { saved }
    public func prepare(_ c: BackupChoices) async throws -> BackupPlan {
        prepared.append(c)
        if delay > .zero { try await Task.sleep(for: delay) }
        if let failure { throw BackupProblem(failure) }
        if let plan { return plan }
        // Like the real one: only what is still ticked.
        var p = Self.fullPlan
        if !c.isEmpty {
            p.items = p.items.compactMap { i in
                var i = i
                if i.item.kind == .folder { return c.roots.contains(i.item.paths[0]) ? i : nil }
                i.excluded = c.partsLeftOut(i.item.paths); i.item.paths.removeAll { c.partState($0) == .none }
                return c.groups.contains(i.id) ? i : nil
            }
            p.earlier.removeAll { e in !p.items.contains { $0.item.paths.contains { e.path.hasPrefix($0 + "/") } } }
        }
        return p
    }
    public func run(_ plan: BackupPlan, password: String?) -> AsyncStream<BackupEvent> {
        passwords.append(password); let r = report ?? Self.goodReport, d = delay
        return AsyncStream { out in Task {
            if d > .zero { for i in 0..<40 { out.yield(.progress(BackupProgress(title: "Projects", index: 4, count: 4, step: .writing, fraction: 0.5 + Double(i) / 100, path: Self.h("Projects/Website/src/index.html")))); try? await Task.sleep(for: d) } }
            out.yield(.finished(r)); out.finish()
        } }
    }
    public func commands(_ plan: BackupPlan) async -> [BackupCommand] {
        func typed(_ p: String) -> String { p.replacingOccurrences(of: NSHomeDirectory(), with: "~").replacingOccurrences(of: " ", with: "\\ ") }
        return plan.items.filter { $0.item.kind != .certificates }.map { i in
            BackupCommand(id: i.id, title: i.item.title, text: (["tar -czvf \(typed(plan.folder.path))/\(i.item.archiveName)-backup-$(date +%Y-%m-%d_%H-%M-%S).tar.gz"] + i.excluded.map { "--exclude " + typed($0) } + i.item.paths.map(typed)).joined(separator: " \\\n  "))
        }
    }
    public func inspect(_ archive: URL, progress: @escaping @Sendable (RestoreProgress) -> Void) async throws -> ArchiveInfo {
        if delay > .zero { progress(RestoreProgress(step: .reading, fraction: 0.4)); try await Task.sleep(for: delay) }
        if let failure { throw BackupProblem(failure) }
        return info
    }
    public func prepareRestore(_ info: ArchiveInfo, to place: RestorePlace, progress: @escaping @Sendable (RestoreProgress) -> Void) async throws -> RestorePlan { restorePlan ?? Self.fullRestorePlan }
    public func restore(_ plan: RestorePlan, replacesDifferent: Bool) -> AsyncStream<RestoreEvent> {
        replaced.append(replacesDifferent); let r = restoreReport, d = delay
        return AsyncStream { out in Task {
            if d > .zero { for i in 0..<40 { out.yield(.progress(RestoreProgress(step: .moving, fraction: 0.6 + Double(i) / 100, path: Self.h(".agents/skills/note-12.md")))); try? await Task.sleep(for: d) } }
            out.yield(.finished(r)); out.finish()
        } }
    }
    public func stop() { stops += 1 }
}
