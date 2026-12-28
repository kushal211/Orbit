// Read-only check of the real engines on this Mac.
// Usage: OrbitSelfTest [cleanup clutter protection performance apps space monitor assistant backup] [--examples] [--dry-perform] [--shots <folder>]
// It prints groups, counts, sizes and time. File names appear only with --examples.
// backup only looks, unless you add --to <folder>: then it saves Agents there and unpacks it in the same folder.
// backup --archive <file> compares an archive with this Mac and changes nothing.
// --dry-perform also runs the selected items through the engines, and works only with ORBIT_DRY_RUN=1.
import AppKit
import SwiftUI
import AppsKit
import BackupKit
import OrbitCore
import OrbitUI
import OrbitWiring
import GuardKit
import MonitorKit

@MainActor final class SelfTest {
    let args = Array(CommandLine.arguments.dropFirst())
    let services = Services.live(store: Wiring.sharedStore)
    var problems = 0
    var examples: Bool { args.contains("--examples") }
    var dryPerform: Bool { args.contains("--dry-perform") }
    func wants(_ n: String) -> Bool {
        let names = args.enumerated().filter { !$1.hasPrefix("--") && ($0 == 0 || !["--shots", "--to", "--archive"].contains(args[$0 - 1])) }.map(\.element)
        return names.isEmpty ? n != "assistant" && n != "backup" : names.contains(n)
    }
    func check(_ ok: Bool, _ what: String) { if !ok { problems += 1; print("  PROBLEM \(what)") } }
    func seconds(_ d: Duration) -> String { String(format: "%.1f s", Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) }
    func cell(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }

    func verify(_ r: ScanReport) {
        let disk = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity).map(Int64.init) ?? .max
        var ids = Set<String>(), selected: [String] = [], seen = Set<String>()
        for g in r.groups { for i in g.items {
            check(ids.insert(g.id + "|" + i.id).inserted, "\(g.id): an item id appears twice")
            check(i.totalBytes >= 0 && i.totalBytes < disk, "\(g.id): impossible size")
            guard i.action == .trashPaths else { continue }
            for p in i.paths where p.isRemovable && i.protectedReason == nil {
                check(services.policy.allows(p.url), "\(g.id): a removable path is refused by the policy")
                if p.isSelected { selected.append(p.url.path); check(seen.insert(p.url.path.lowercased()).inserted, "\(g.id): the same path is ticked twice") }
            }
            if r.section == .clutter, g.id != "large-old" { check(i.paths.contains { !$0.isSelected }, "\(g.id): a set has every copy ticked") }
        } }
        let set = Set(selected)
        for p in selected {
            var u = (p as NSString).deletingLastPathComponent
            while u.count > 1 { if set.contains(u) { check(false, "a ticked path sits inside another ticked path"); break }; u = (u as NSString).deletingLastPathComponent }
        }
        check(r.groups.reduce(0) { $0 + $1.totalBytes } < disk, "total is larger than the disk")
        let home = NSHomeDirectory(), personal = ["Documents", "Desktop", "Pictures", "Movies", "Music"].map { home + "/" + $0 + "/" }
        if r.section == .cleanup || r.section == .protection { check(!selected.contains { s in personal.contains { s.hasPrefix($0) } }, "a personal file is ticked") }
    }
    func show(_ r: ScanReport, _ time: Duration) {
        let all = r.groups.reduce(Int64(0)) { $0 + $1.totalBytes }, on = r.groups.reduce(Int64(0)) { $0 + $1.selectedBytes }
        print("\n\(r.section.title): \(seconds(time)), found \(ByteText.string(all)), ticked \(ByteText.string(on))")
        for g in r.groups {
            print("  " + cell(g.id, 18) + cell("\(g.items.count) items", 13) + cell(ByteText.string(g.totalBytes), 12) + "ticked \(g.selectedCount), \(ByteText.string(g.selectedBytes))")
            if examples { for i in g.items.sorted(by: { $0.totalBytes > $1.totalBytes }).prefix(4) { print("      \(i.title) | \(i.subtitle ?? "") | \(ByteText.string(i.totalBytes)) | \(i.selection)") } }
        }
        for n in r.notices { print("  note: \(n)") }
        verify(r)
    }

    func engine(_ e: any SectionEngine) async {
        do {
            let c = ContinuousClock(), t = c.now
            let r = try await e.scan { _ in }
            show(r, c.now - t)
            guard dryPerform, Orbit.isDryRun else { return }
            let items = r.groups.flatMap(\.items).filter { $0.selection != .none }
            guard !items.isEmpty else { return }
            let o = await e.perform(items, remover: services.remover) { _ in }
            check(o.wasDryRun && o.trashed.isEmpty, "the dry run moved something")
            print("  dry run: \(items.count) items, \(ByteText.string(o.bytes)), \(o.completedTasks.count) tasks, \(o.failures.count) refused")
            for f in o.failures.prefix(3) { print("    refused: \(f.reason)") }
        } catch { check(false, "\(e.section.rawValue) failed: \(error.localizedDescription)") }
    }

    func apps() async {
        let c = ContinuousClock(), t = c.now
        var list: [InstalledApp] = [], first: Duration?
        for await l in services.apps.installedApps() { if first == nil { first = c.now - t }; list = l }
        print("\nInstalled apps: \(list.count), list after \(seconds(first ?? .zero)), sizes after \(seconds(c.now - t)), \(ByteText.string(list.reduce(0) { $0 + $1.totalBytes })), protected \(list.filter { $0.protectedReason != nil }.count)")
        check(!list.isEmpty, "no apps were found"); check(Set(list.map(\.id)).count == list.count, "an app is listed twice")
        for a in list.sorted(by: { $0.totalBytes > $1.totalBytes }).prefix(35) where a.protectedReason == nil { print("  \(a.name): \(ByteText.string(a.totalBytes)) = app \(ByteText.string(a.appBytes)) + files \(ByteText.string(a.dataBytes ?? 0))"); if CommandLine.arguments.contains("--paths") { for p in await services.apps.connectedItem(for: a).paths { print("PATH\t\(a.name)\t\(p.isRemovable)\t\(p.bytes ?? -1)\t\(p.url.path)\t\(p.note ?? "")") } } }
        var paths = 0, uncertain = 0
        let t2 = c.now, sample = list.filter { $0.protectedReason == nil }.prefix(12)
        for a in sample {
            let i = await services.apps.connectedItem(for: a)
            paths += i.paths.count; uncertain += i.paths.filter { !$0.isSelected }.count
            for p in i.paths where p.isSelected && p.isRemovable { check(services.policy.allows(p.url), "a connected path is refused by the policy") }
            check(i.paths.contains { $0.url.path == a.url.path }, "an app is missing from its own list")
        }
        print("  connected files of \(sample.count) apps: \(paths) paths, \(uncertain) shown unticked, \(seconds(c.now - t2))")
        await engine(services.apps)
    }

    func space() async {
        let v = services.space.volumes(), home = FileManager.default.homeDirectoryForCurrentUser
        print("\nVolumes: \(v.count)"); check(v.contains { $0.url.path == "/" && $0.freeBytes > 0 && $0.freeBytes < $0.totalBytes }, "the startup disk looks wrong")
        do {
            let c = ContinuousClock(), t = c.now
            try await services.space.map(home) { _ in }
            let kids = await services.space.children(of: home), sum = kids.reduce(Int64(0)) { $0 + $1.bytes }
            print("Space Lens, home folder: \(seconds(c.now - t)), \(kids.count) entries, \(ByteText.string(sum)), \(kids.reduce(0) { $0 + $1.itemCount }.formatted()) items")
            check(kids.map(\.bytes) == kids.map(\.bytes).sorted(by: >), "entries are not sorted by size")
        } catch { check(false, "Space Lens failed: \(error.localizedDescription)") }
    }

    func monitor() async {
        var n = 0, last: SystemSnapshot?
        for await s in SystemMonitor().snapshots(every: 1) { last = s; n += 1; if n == 4 { break } }
        guard let s = last else { check(false, "no readings"); return }
        print("\nMonitor: CPU \(Int(s.cpuPercent))% over \(s.cpuPerCore.count) cores, memory \(ByteText.string(s.memoryUsed)) of \(ByteText.string(s.memoryTotal)), pressure \(s.memoryPressure.rawValue), battery \(s.battery.map { "\($0.percent)%" } ?? "none"), \(s.volumes.count) volumes, \(s.devices.count) devices, \(s.topMemory.count) top processes, \(s.alerts.count) alerts")
        check((0...100).contains(s.cpuPercent) && s.memoryUsed > 0 && s.memoryUsed <= s.memoryTotal, "readings are out of range")
    }

    /// Asks the Assistant real questions on top of the real model.
    func assistant(_ m: OrbitAppModel) async {
        print("\nAssistant")
        for q in m.assistant.suggestions + ["Please delete all my caches now", "Open Space Lens"] {
            let t = ContinuousClock().now
            m.assistant.send(q)
            while m.assistant.isResponding { try? await Task.sleep(for: .milliseconds(50)) }
            let a = m.assistant.messages.last
            print("Q: \(q)\nA (\(seconds(ContinuousClock().now - t))): \(a?.text ?? "")\n   buttons: \(a?.links.map(\.title) ?? []), section now: \(m.section.rawValue)")
            check(a?.role == .assistant && a?.text.isEmpty == false, "no answer")
        }
    }

    /// Pictures of the real interface on top of the real engines.
    func shots(_ folder: String, _ m: OrbitAppModel) async {
        let out = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await m.lens.refreshVolumes()
        m.select(.applications); m.select(.smartCare); m.startScan(.smartCare)
        while m.smartCare.phase == .scanning { try? await Task.sleep(for: .milliseconds(100)) }
        await shoot("smart", m, out)
        m.reviewSmartCare(); await shoot("review", m, out); m.cancelReview()
        for s in [SectionID.cleanup, .protection, .performance, .clutter, .applications] { m.select(s); await shoot(s.rawValue, m, out) }
        m.select(.startup); while m.startup.state == .loading { try? await Task.sleep(for: .milliseconds(50)) }
        await shoot("startup", m, out)
        for i in m.startup.visible { print("  startup \(i.isOn ? "on " : "off") \(i.title) | \(i.kind) | \(i.label) | \(i.control)") }
        m.select(.cleanup); if let g = m.sections[.cleanup]?.groups.first { m.open(.cleanup, groupID: g.id); await shoot("cleanup-group", m, out) }
        for r in m.smartCare.rows { print("  \(r.title): \(r.detail) \(r.value)") }
    }
    private func shoot(_ name: String, _ m: OrbitAppModel, _ out: URL) async {
        let size = CGSize(width: 1100, height: 720)
        let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua); w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RootView(model: m).environment(\.isStill, true).environment(\.colorScheme, .dark))
        host.sizingOptions = []; w.contentView = host; w.setContentSize(size)
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(90)) }
        if let f = host.superview, let rep = f.bitmapImageRepForCachingDisplay(in: f.bounds) {
            f.cacheDisplay(in: f.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
        }
        w.contentView = nil; w.close()
    }

    func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    func backup() async {
        let b = BackupEngine(remover: services.remover), clock = ContinuousClock()
        print("\nBackup")
        do {
            if let a = value("--archive") {
                var t = clock.now
                let i = try await b.inspect(URL(fileURLWithPath: a)) { _ in }
                print("  Archive: \(i.items) files, \(ByteText.string(i.bytes)), \(i.roots.count) roots, read in \(seconds(clock.now - t))"); t = clock.now
                let p = try await b.prepareRestore(i, to: .original) { _ in }
                print("  Compared in \(seconds(clock.now - t)): \(p.count(.new)) new, \(p.count(.different)) different, \(p.count(.same)) same, \(p.blocked) blocked, open: \(p.openApps.joined(separator: ", "))")
                if examples { for c in p.changes { if case .blocked(let why) = c.state { print("    \(c.path): \(why)") } } }
                return
            }
            let items = await b.suggestions()
            for i in items { print("  \(cell(i.title, 26)) \(i.paths.count) places") }
            var c = BackupChoices(); let folder = URL(fileURLWithPath: value("--to") ?? NSTemporaryDirectory()); c.folder = folder.path
            for i in items where value("--to") == nil || i.title == "Agents" { if i.kind == .group || i.kind == .certificates { c.groups.insert(i.id) } else { i.paths.forEach { c.toggle($0) } } }
            let t = clock.now, plan = try await b.prepare(c)
            print("  Looked at \(plan.items.reduce(0) { $0 + $1.files }) files, \(ByteText.string(plan.bytes)) in \(seconds(clock.now - t)). Open: \(plan.openApps.joined(separator: ", ")). Only in iCloud: \(plan.cloudFiles). Earlier backups: \(plan.earlier.count)")
            for i in plan.items { print("  \(cell(i.item.title, 26)) \(i.files) files, \(ByteText.string(i.bytes)), cannot be read: \(i.unreadable.count)"); if examples { i.unreadable.prefix(5).forEach { print("    \($0)") } } }
            guard value("--to") != nil else { return }
            for await e in b.run(plan, password: nil) { if case .finished(let r) = e {
                check(r.isComplete || r.wasDryRun, "the backup is not complete")
                for x in r.results { print("  Saved \(x.title): \(ByteText.string(x.bytes)), missed \(x.missed.count), changed \(x.changed.count) \(x.failure ?? "")")
                    guard let out = x.output else { continue }
                    let back = try await b.prepareRestore(try await b.inspect(out) { _ in }, to: .folder(folder)) { _ in }
                    for await e in b.restore(back, replacesDifferent: true) { if case .finished(let r) = e { check(r.isComplete, "the restore is not complete"); print("  Unpacked \(r.restored) files to \(r.destination?.path ?? "nowhere")\(r.leftover.map { ". Still there: \($0.path)" } ?? "")") } }
                }
            } }
        } catch { check(false, error.localizedDescription) }
    }

    func run() async -> Int32 {
        print("Orbit self-test, dry run \(Orbit.isDryRun ? "on" : "off"), Full Disk Access \(Permissions.hasFullDiskAccess ? "on" : "off")")
        for (name, id) in [("cleanup", SectionID.cleanup), ("clutter", .clutter), ("protection", .protection), ("performance", .performance)] where wants(name) {
            if let e = services.engines[id] { await engine(e) }
        }
        if wants("apps") { await apps() }
        if wants("space") { await space() }
        if wants("monitor") { await monitor() }
        if wants("backup") { await backup() }
        let model = { let store = MemoryDefaults(); store.set(true, forKey: OrbitSettingsKey.onboardingDone); return Wiring.model(store: store) }
        if wants("assistant") { let m = model(); await m.lens.refreshVolumes(); await assistant(m) }
        if let i = args.firstIndex(of: "--shots"), i + 1 < args.count { await shots(args[i + 1], model()) }
        print(problems == 0 ? "\nNo problems found." : "\n\(problems) problems found.")
        return problems == 0 ? 0 : 1
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in exit(await SelfTest().run()) }
app.run()
