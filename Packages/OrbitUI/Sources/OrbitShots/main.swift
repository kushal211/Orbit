// Renders the main screens with sample data to PNG files. It opens no visible window and reads nothing private.
// Usage: OrbitShots <folder> [name filter]   or   OrbitShots <folder> --smoke   or   OrbitShots <folder> --menus
import AppKit
import SwiftUI
import OrbitCore
import OrbitUI

/// "Moves to the Trash" inside a temporary folder, so finished screens can be shown without touching real files.
struct SandboxTrasher: Trasher {
    let bin: URL
    func trash(_ url: URL) throws -> URL {
        let to = bin.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: url, to: to)
        return to
    }
}

@MainActor final class Studio {
    let out: URL, filter: String?
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("OrbitShots-\(UUID().uuidString)")
    init(out: URL, filter: String?) { self.out = out; self.filter = filter }

    func wait(_ limit: Double = 4, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(limit)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func shoot<V: View>(_ name: String, _ size: CGSize = CGSize(width: 1100, height: 720), dark: Bool, _ view: V, after: (() async -> Void)? = nil) async {
        let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view.environment(\.isStill, true).environment(\.colorScheme, dark ? .dark : .light))
        host.sizingOptions = []
        w.contentView = host
        w.setContentSize(size)
        func settle() async { for _ in 0..<4 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(70)) } }
        await settle()
        if let after { await after(); await settle() }
        guard let frame = host.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { print("skipped \(name)"); return }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        w.contentView = nil; w.close()
        print("\(name)-\(dark ? "dark" : "light")")
    }

    func scene(_ name: String, _ size: CGSize = CGSize(width: 1100, height: 720), looks: [Bool] = [true, false], after: ((OrbitAppModel) async -> Void)? = nil, _ make: () async -> OrbitAppModel) async {
        if let filter, !name.contains(filter) { return }
        for dark in looks { let m = await make(); await shoot(name, size, dark: dark, RootView(model: m), after: after.map { f in { await f(m) } }) }
    }

    /// A copy of a sample report whose paths really exist, in the temporary folder.
    func onDisk(_ r: ScanReport, missing: Set<String> = []) -> ScanReport {
        let root = temp.appendingPathComponent(UUID().uuidString)
        var r = r
        for g in r.groups.indices { for i in r.groups[g].items.indices where r.groups[g].items[i].action == .trashPaths {
            r.groups[g].items[i].paths = r.groups[g].items[i].paths.map { p in
                let u = root.appendingPathComponent(p.url.path)
                try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !missing.contains(p.url.lastPathComponent) { FileManager.default.createFile(atPath: u.path, contents: Data("x".utf8)) }
                return PathEntry(url: u.resolvingSymlinksInPath(), bytes: p.bytes, isSelected: p.isSelected, isRemovable: p.isRemovable, note: p.note)
            }
        } }
        return r
    }
    func sandbox() -> SafeRemover {
        let bin = temp.appendingPathComponent("bin")
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        return SafeRemover(trasher: SandboxTrasher(bin: bin), dryRun: false)
    }

    func scanned(_ s: SectionID, _ m: OrbitAppModel) async { m.select(s); m.startScan(s); await wait { m.sections[s]?.phase == .results } }

    func run() async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let small = CGSize(width: 940, height: 620)

        await scene("01-smart-idle") { Fixtures.model() }
        await scene("02-smart-scanning") {
            let m = Fixtures.model(delay: .milliseconds(700)); m.startScan(.smartCare)
            await wait { m.smartCare.fraction > 0.45 }; return m
        }
        func smart(_ m: OrbitAppModel) async -> OrbitAppModel { m.apps.loadIfNeeded(); m.startScan(.smartCare); await wait { m.smartCare.phase == .results }; return m }
        await scene("03-smart-results") { await smart(Fixtures.model()) }
        await scene("04-smart-small", small) { await smart(Fixtures.model(access: false)) }
        await scene("05-smart-review") { let m = await smart(Fixtures.model()); m.reviewSmartCare(); return m }

        await scene("10-cleanup-idle") { let m = Fixtures.model(access: false); m.select(.cleanup); return m }
        await scene("11-cleanup-scanning") {
            let m = Fixtures.model(delay: .milliseconds(600)); m.select(.cleanup); m.startScan(.cleanup)
            await wait { (m.sections[.cleanup]?.progress.fraction ?? 0) > 0.45 }; return m
        }
        await scene("12-cleanup-results") { let m = Fixtures.model(); await scanned(.cleanup, m); return m }
        await scene("13-cleanup-group") { let m = Fixtures.model(); await scanned(.cleanup, m); let s = m.sections[.cleanup]!; s.openGroupID = "caches"; s.toggleExpanded("Tonearm"); s.togglePath(groupID: "caches", itemID: "Tonearm", pathID: s.openGroup!.items[1].paths[1].id); return m }
        await scene("14-cleanup-group-small", small) { let m = Fixtures.model(); await scanned(.cleanup, m); m.sections[.cleanup]!.openGroupID = "caches"; return m }
        await scene("15-cleanup-review") { let m = Fixtures.model(); await scanned(.cleanup, m); m.reviewSection(.cleanup, only: "caches"); return m }
        await scene("16-empty-trash") { let m = Fixtures.model(); await scanned(.cleanup, m); m.sections[.cleanup]!.toggleItem(groupID: "trash", itemID: "empty-trash"); m.reviewSection(.cleanup); m.confirmReview(); return m }
        await scene("17-cleanup-done") {
            let m = Fixtures.model(engines: [.cleanup: FixtureEngine(onDisk(Fixtures.cleanup))], remover: sandbox()); await scanned(.cleanup, m)
            m.reviewSection(.cleanup); m.confirmReview(); await wait { m.sections[.cleanup]?.phase == .done }; return m
        }
        await scene("18-cleanup-partial") {
            let m = Fixtures.model(engines: [.cleanup: FixtureEngine(onDisk(Fixtures.cleanup, missing: ["org.paperplane.mac", "Harbor"]))], remover: sandbox()); await scanned(.cleanup, m)
            m.reviewSection(.cleanup); m.confirmReview(); await wait { m.sections[.cleanup]?.phase == .done }; return m
        }
        await scene("19-cleanup-empty") { let m = Fixtures.model(engines: [.cleanup: FixtureEngine(ScanReport(section: .cleanup, groups: []))]); await scanned(.cleanup, m); return m }
        await scene("20-cleanup-error") {
            let m = Fixtures.model(engines: [.cleanup: FixtureEngine(ScanReport(section: .cleanup, groups: []), failure: "The home folder could not be read.")]); m.select(.cleanup); m.startScan(.cleanup)
            await wait { if case .failed = m.sections[.cleanup]!.phase { true } else { false } }; return m
        }
        await scene("30-protection-results") { let m = Fixtures.model(); await scanned(.protection, m); return m }
        await scene("31-performance-results") { let m = Fixtures.model(); await scanned(.performance, m); return m }
        await scene("32-performance-group") { let m = Fixtures.model(); await scanned(.performance, m); m.sections[.performance]!.openGroupID = "maintenance"; return m }
        await scene("33-clutter-group") { let m = Fixtures.model(); await scanned(.clutter, m); m.sections[.clutter]!.openGroupID = "duplicates"; return m }

        func apps(_ m: OrbitAppModel) async -> OrbitAppModel { m.select(.applications); await wait { m.apps.appsState == .loaded }; return m }
        await scene("40-apps") {
            let m = await apps(Fixtures.model()); m.apps.toggle(m.apps.visible[2]); m.apps.toggle(m.apps.visible[4]); return m
        }
        await scene("41-apps-open") {
            let m = await apps(Fixtures.model()); let a = m.apps.visible[2]; m.apps.toggle(a); m.apps.toggleExpanded(a.id); await wait { m.apps.connected[a.id] != nil }; return m
        }
        await scene("42-apps-uninstall") { let m = await apps(Fixtures.model()); m.reviewUninstall([m.apps.apps[0], m.apps.apps[2]]); await wait { m.review != nil }; return m }
        await scene("43-apps-leftovers") { let m = await apps(Fixtures.model()); m.apps.tab = .leftovers; await wait { m.apps.leftoversState == .loaded }; m.apps.toggleExpanded("com.example.helper"); return m }
        await scene("44-apps-updates") { let m = await apps(Fixtures.model()); m.apps.tab = .updates; await wait { m.apps.updatesState == .loaded }; return m }
        await scene("45-apps-small", small) { let m = await apps(Fixtures.model()); m.apps.tab = .unused; return m }

        await scene("46-startup") { let m = Fixtures.model(); m.select(.startup); await wait { m.startup.state == .loaded }; m.startup.toggleExpanded("b"); return m }

        await scene("50-lens-idle") { let m = Fixtures.model(); m.select(.spaceLens); await m.lens.refreshVolumes(); return m }
        await scene("51-lens-mapping") { let m = Fixtures.model(delay: .seconds(5)); m.select(.spaceLens); m.startScan(.spaceLens); await wait { m.lens.progress.bytesFound > 0 }; return m }
        func lens() async -> OrbitAppModel { let m = Fixtures.model(); m.select(.spaceLens); m.startScan(.spaceLens); await wait { m.lens.phase == .browsing }; return m }
        await scene("52-lens") { let m = await lens(); m.lens.toggle(m.lens.children.first { $0.name == "Virtual machines" }!); return m }
        await scene("53-lens-inside", small) { let m = await lens(); await m.lens.open(m.lens.children[0]); await m.lens.open(m.lens.children[0]); return m }

        await scene("60-assistant") { let m = Fixtures.model(assistant: FixtureAssistant(sampleChat: true)); m.select(.assistant); return m }
        await scene("61-assistant-empty") { let m = Fixtures.model(); m.select(.assistant); return m }
        await scene("62-assistant-off") { let m = Fixtures.model(assistant: FixtureAssistant(availability: .unavailable("Apple Intelligence is turned off. Turn it on in System Settings to use the assistant."))); m.select(.assistant); return m }
        await scene("70-onboarding") { Fixtures.model(access: false, onboarding: true) }
        await scene("71-onboarding-on", small) { Fixtures.model(access: true, onboarding: true) }
        await scene("90-huge") { let m = Fixtures.model(engines: [.cleanup: FixtureEngine(Fixtures.huge(5_000))]); await scanned(.cleanup, m); m.sections[.cleanup]!.openGroupID = "caches"; return m }
        let big = CGSize(width: 1680, height: 1050)
        await scene("a0-big-smart", big) { await smart(Fixtures.model()) }
        await scene("a1-big-group", big) { let m = Fixtures.model(); await scanned(.cleanup, m); m.sections[.cleanup]!.openGroupID = "caches"; return m }
        await scene("a2-big-lens", big) { await lens() }
        await scene("a3-big-idle", big) { let m = Fixtures.model(); m.select(.protection); return m }
        await scene("b0-long-paths", small) { let m = Fixtures.model(engines: [.cleanup: FixtureEngine(Fixtures.long)]); await scanned(.cleanup, m); m.sections[.cleanup]!.openGroupID = "caches"; return m }
        await scene("b1-long-review", small) { let m = Fixtures.model(engines: [.cleanup: FixtureEngine(Fixtures.long)]); await scanned(.cleanup, m); m.reviewSection(.cleanup); return m }
        await scene("b2-many-groups", small) { let m = Fixtures.model(engines: [.cleanup: FixtureEngine(Fixtures.long)], access: false); await scanned(.cleanup, m); return m }
        await scene("b3-no-match") { let m = Fixtures.model(); await scanned(.cleanup, m); m.sections[.cleanup]!.openGroupID = "caches"; m.sections[.cleanup]!.query = "zebra"; return m }
        await scene("b4-protection-clear") { let m = Fixtures.model(); await scanned(.protection, m); m.sections[.protection]!.select(.none, groupID: "downloads"); return m }
        await scene("b5-performance-review") { let m = Fixtures.model(); await scanned(.performance, m); m.reviewSection(.performance); return m }
        await scene("b6-apps-unused-small", small) { let m = await apps(Fixtures.model()); m.apps.tab = .unused; m.apps.selectAllVisible(); m.say("Added to the ignored list. Remove it in Settings."); return m }
        await scene("b7-apps-no-match") { let m = await apps(Fixtures.model()); m.apps.query = "zebra"; return m }
        await scene("b8-apps-reset", small) { let m = await apps(Fixtures.model()); m.reviewReset(m.apps.apps[0]); await wait { m.review != nil }; return m }
        await scene("b9-apps-stays-open") {
            let m = await apps(Fixtures.model(apps: FixtureApps(quits: false), remover: sandbox())); m.reviewUninstall([m.apps.apps[0]]); await wait { m.review != nil }; m.confirmReview(); await wait { m.apps.phase == .done }; return m
        }
        await scene("c0-smart-done-partial", small) {
            let m = Fixtures.model(engines: [.cleanup: FixtureEngine(onDisk(Fixtures.cleanup, missing: ["org.paperplane.mac", "Harbor", "Cache", "17.2"]))], remover: sandbox())
            m.startScan(.smartCare); await wait { m.smartCare.phase == .results }; m.reviewSmartCare(); m.confirmReview(); await wait { m.smartCare.phase == .done }; return m
        }
        await scene("c1-smart-missing-parts") {
            let m = Fixtures.model(engines: [.cleanup: FixtureEngine(Fixtures.cleanup), .clutter: FixtureEngine(Fixtures.clutter, failure: "The Movies folder could not be read.")])
            m.startScan(.smartCare); await wait { m.smartCare.phase == .results }; return m
        }
        func deep(_ f: FixtureDeepScan, access: Bool = true) async -> OrbitAppModel { let m = Fixtures.model(access: access, deep: f); m.showDeepScan(); await m.deepScan!.loadHistory(); return m }
        func deepDone(_ r: DeepReport) async -> OrbitAppModel { let m = await deep(FixtureDeepScan(result: r)); m.deepScan!.scan(); await wait { m.deepScan!.report != nil }; return m }
        await scene("d0-deep-none") { await deep(FixtureDeepScan(script: .none(suggestion: nil), runs: [])) }
        await scene("d1-deep-suggested") { await deep(FixtureDeepScan(script: .none(suggestion: FixtureDeepScan.url), runs: [])) }
        await scene("d2-deep-changed") { await deep(FixtureDeepScan(script: .changed(FixtureDeepScan.url))) }
        await scene("d3-deep-ready") { await deep(FixtureDeepScan()) }
        await scene("d4-deep-running") { let m = await deep(FixtureDeepScan(delay: .milliseconds(200))); m.deepScan!.scan(); await wait { m.deepScan!.progress.done > 8 }; return m }
        await scene("d5-deep-incomplete") { await deepDone(FixtureDeepScan.incomplete) }
        await scene("d6-deep-problems-small", small) { await deepDone(FixtureDeepScan.problems) }
        await scene("d7-deep-preview") { let m = await deep(FixtureDeepScan()); m.deepScan!.previewClean(); await wait { m.deepScan!.report != nil }; return m }
        await scene("d8-deep-smartcare") { Fixtures.model(deep: FixtureDeepScan(last: DeepLast(date: FixtureDeepScan.day, verdict: .incomplete, problems: 0))) }
        await scene("d9-deep-quicktab") { let m = Fixtures.model(deep: FixtureDeepScan()); await scanned(.protection, m); return m }
        func backup(_ f: FixtureBackup = FixtureBackup(), access: Bool = true, ticked: Bool = true, hidden: Bool = false) async -> OrbitAppModel {
            let s = OrbitSettings(store: MemoryDefaults()); if ticked { s.backupChoices = FixtureBackup.choices }; s.backupChoices.showsHidden = hidden
            let m = Fixtures.model(access: access, settings: s, backup: f); m.select(.backup); await m.lens.refreshVolumes(); await m.backup!.load(measuresAll: access); await wait { !m.backup!.isMeasuring }; return m
        }
        func review(_ f: FixtureBackup) async -> OrbitAppModel { let m = await backup(f); m.backup!.prepare(); await wait { m.backup!.plan != nil }; return m }
        func started(_ f: FixtureBackup) async -> OrbitAppModel { let m = await review(f); m.backup!.password = "a"; m.backup!.passwordAgain = "a"; m.backup!.start(); return m }
        await scene("e0-backup-first") { await backup(ticked: false) }
        await scene("e1-backup-ticked") { await backup(hidden: true) }
        await scene("e2-backup-small", small) { await backup(access: false) }
        await scene("e7-backup-agents") { let m = await backup(ticked: false); m.backup!.toggle(m.backup!.agents); m.backup!.toggle(m.backup!.agents[4]); return m }
        await scene("e8-backup-list") { let m = await backup(hidden: true); m.backup!.setShowsList(true); return m }
        await scene("eh-backup-disk", small, after: { await $0.backup!.open("/opt") }) { let m = await backup(); m.backup!.setShowsList(true); return m }
        await scene("ej-backup-disk-icons", after: { await $0.backup!.open("/") }) { await backup() }
        await scene("ei-backup-last") {
            let m = await started(FixtureBackup(report: BackupReport(results: FixtureBackup.fullPlan.items.map { BackupResult(id: $0.id, title: $0.item.title, output: FixtureBackup.drive.appendingPathComponent($0.outputName), bytes: 1) }, folder: FixtureBackup.drive)))
            await wait { !m.backup!.isRunning }; m.backup!.back(); m.backup!.toggleLast(); m.backup!.setSaveFolder(URL(fileURLWithPath: NSHomeDirectory() + "/Desktop/Backups")); await wait { !m.backup!.isMeasuring }; return m
        }
        func looking(_ m: OrbitAppModel) async -> OrbitAppModel {
            let b = m.backup!; b.view("claude"); await wait { !b.parts(of: "claude").isEmpty }; await b.openPart(b.parts(of: "claude")[0].id); b.togglePart(b.parts(of: "claude")[2], of: "claude"); await wait { !b.isMeasuring }; try? await Task.sleep(for: .milliseconds(400)); return m
        }
        await scene("e9-backup-contents", after: { _ = await looking($0) }) { await backup() }
        await scene("ea-backup-contents-small", small, after: { _ = await looking($0) }) { await backup() }
        await scene("eb-backup-review-open", CGSize(width: 1100, height: 1080)) {
            var plan = FixtureBackup.fullPlan; plan.items.removeLast(); plan.items[0].excluded = [plan.items[0].item.paths[1]]; plan.earlier = []
            let m = await review(FixtureBackup(plan: plan)), b = m.backup!; b.toggleOpened("claude"); await wait { !b.parts(of: "claude").isEmpty }; b.togglePart(b.parts(of: "claude")[1], of: "claude"); await wait { !b.isUpdating }
            b.removeFromReview(b.plan!.items.last { $0.item.kind == .folder }!); await wait { !b.isUpdating }; try? await Task.sleep(for: .milliseconds(400)); return m
        }
        await scene("ec-backup-preparing") { let m = await backup(FixtureBackup(delay: .seconds(4))); m.backup!.prepare(); return m }
        await scene("ed-backup-closing", small) { let m = await started(FixtureBackup()); await wait { m.backup!.isFinishing }; return m }
        await scene("e3-backup-review") { let m = await review(FixtureBackup()); m.backup!.toggleLeftOut(FixtureBackup.fullPlan.earlier[0]); return m }
        await scene("ee-backup-command") { let m = await review(FixtureBackup()); await m.backup!.showCommands(); return m }
        await scene("eg-backup-command-one") { var plan = FixtureBackup.fullPlan; plan.items = [plan.items[1]]; let m = await review(FixtureBackup(plan: plan)); await m.backup!.showCommands(); return m }
        await scene("ef-backup-command-small", small) { let m = await review(FixtureBackup()); await m.backup!.showCommands(); return m }
        await scene("e4-backup-running") { let m = await started(FixtureBackup(delay: .milliseconds(250))); await wait { m.backup!.isRunning }; try? await Task.sleep(for: .milliseconds(300)); return m }
        await scene("e5-backup-done") { let m = await started(FixtureBackup()); await wait { !m.backup!.isRunning }; return m }
        await scene("e6-backup-mixed", small) { let m = await started(FixtureBackup(report: FixtureBackup.mixedReport)); await wait { !m.backup!.isRunning }; return m }
        func restore(_ f: FixtureBackup = FixtureBackup()) async -> OrbitAppModel { let m = await backup(f); m.open(.backup, groupID: "restore"); return m }
        func placed(_ f: FixtureBackup = FixtureBackup()) async -> OrbitAppModel { let m = await restore(f); m.restore!.choose(FixtureBackup.drive); await wait { m.restore!.info != nil }; return m }
        func compared(_ f: FixtureBackup = FixtureBackup()) async -> OrbitAppModel { let m = await placed(f); m.restore!.pick(.original); m.restore!.compare(); await wait { m.restore!.plan != nil }; return m }
        await scene("f0-restore-choose") { await restore() }
        await scene("f7-restore-first") { let f = FixtureBackup(); f.saved = []; return await restore(f) }
        await scene("f1-restore-place") { let m = await placed(); m.restore!.pick(.original); return m }
        await scene("f2-restore-review") { await compared() }
        await scene("f3-restore-blocked", small) { var p = FixtureBackup.fullRestorePlan; p.openApps = ["Claude"]; p.otherUser = "sam"; return await compared(FixtureBackup(restorePlan: p)) }
        await scene("f6-restore-running") { let m = await compared(FixtureBackup(delay: .milliseconds(1))); m.restore!.start(); await wait { m.restore!.isRunning }; try? await Task.sleep(for: .milliseconds(20)); return m }
        await scene("f4-restore-done") { let m = await compared(); m.restore!.start(); await wait { !m.restore!.isRunning }; return m }
        await scene("f5-restore-failed") { var r = RestoreReport(); r.restored = 3; r.failures = [ActionFailure(name: "~/.agents/index", reason: "A folder is there now, so this file was not restored.")]; let m = await compared(FixtureBackup(restoreReport: r)); m.restore!.start(); await wait { !m.restore!.isRunning }; return m }
        func update(_ f: FixtureUpdates) async -> OrbitAppModel { let m = Fixtures.model(updates: f); await m.lens.refreshVolumes(); await m.updates!.checkNow(); return m }
        await scene("g0-update") { await update(FixtureUpdates(found: FixtureUpdates.newer)) }
        await scene("g1-update-later") { let m = await update(FixtureUpdates(found: FixtureUpdates.newer)); m.updates!.later(); return m }
        await scene("g2-update-loading", small) { let m = await update(FixtureUpdates(found: FixtureUpdates.newer, delay: .seconds(9))); m.updates!.install(); try? await Task.sleep(for: .milliseconds(100)); return m }
        await scene("g3-update-failed", small) { let m = await update(FixtureUpdates(found: FixtureUpdates.newer)); m.updates!.busyReason = { "A backup is running. Install the update when it has finished." }; m.updates!.install(); return m }
        await scene("g4-update-blocked") { let f = FixtureUpdates(found: FixtureUpdates.newer); f.blocked = "Move Orbit to the Applications folder first. Then it can update itself."; return await update(f) }
        await scene("g5-update-installed") { let m = await update(FixtureUpdates(found: FixtureUpdates.newer)); m.updates!.install(); await wait { m.updates!.phase == .installed }; return m }
        for page in SettingsView.Page.allCases where filter == nil || "80-settings".contains(filter!) {
            for dark in [true, false] { let m = Fixtures.model(deep: FixtureDeepScan()); m.settings.ignoredPaths = ["/Users/Shared/Projects"]; await shoot("80-settings-\(page.rawValue)", CGSize(width: 560, height: 670), dark: dark, SettingsView(model: m, page: page)) }
        }
        try? FileManager.default.removeItem(at: temp)
    }
}

extension Studio {
    /// Drives the moving interface with real mouse and key events in a window placed off screen, and reports what happened.
    func smoke() async -> Bool {
        let m = Fixtures.model(delay: .milliseconds(150)), size = CGSize(width: 1100, height: 720)
        let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: RootView(model: m)); host.sizingOptions = []
        w.contentView = host; w.setContentSize(size); w.orderFrontRegardless(); w.makeKey()
        var ok = true
        func check(_ t: String, _ v: Bool) { print((v ? "ok    " : "FAILED ") + t); ok = ok && v }
        func settle(_ s: Double = 0.7) async { try? await Task.sleep(for: .seconds(s)) }
        func click(_ x: CGFloat, _ y: CGFloat) async {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                w.sendEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: x, y: size.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        func key(_ s: String, _ code: UInt16) async {
            for t in [NSEvent.EventType.keyDown, .keyUp] { w.sendEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)!) }
            await settle(0.25)
        }
        await settle()
        await click(90, 114); check("sidebar click opens Cleanup", m.section == .cleanup); await settle()
        await click(654, 401); check("Scan button starts a scan", m.sections[.cleanup]!.phase == .scanning)
        await wait { m.sections[.cleanup]!.phase == .results }; await settle(1.2)
        check("scan ends in results", m.sections[.cleanup]!.phase == .results)
        await click(800, 300); await settle(1.2)
        check("group row opens its review", m.sections[.cleanup]!.openGroupID != nil)
        let s = m.sections[.cleanup]!
        let all = s.selectedPathCount
        await click(529, 212); await wait { s.selectedPathCount == all - 3 }; check("checkbox click changes the selection", s.selectedPathCount == all - 3)
        s.select(.all, groupID: s.openGroupID ?? ""); let full = s.selectedPathCount
        var ticked = false, tabs = 0
        // Bulk buttons change everything at once; a row changes one to three locations.
        while !ticked, tabs < 30 { await key("\t", 48); tabs += 1; let before = s.selectedPathCount; await key(" ", 49); ticked = (1...3).contains(abs(before - s.selectedPathCount)); if s.openGroupID == nil { break } }
        let b = m.backup!, home = NSHomeDirectory()
        await click(90, 380); await wait { b.hasLoaded && !b.sections.isEmpty }; await settle(1); check("sidebar opens Backup in Home", m.section == .backup && b.isAtHome)
        let first = b.sections[0].rows[0]
        await click(304, 443); await wait { !b.isAtHome }; await settle(0.4); check("a click on a folder name opens it", b.folder == first.id && b.chosen.isEmpty)
        await click(290, 322); await wait { b.isAtHome }; await settle(0.5)
        await click(304, 408); check("a click ticks a folder", b.chosen.map(\.id) == [first.id]); await settle(0.4)
        await click(304, 476); await settle(0.5); check("Choose files shows its files", b.viewing == first.id)
        b.view(nil); await settle(0.5); await click(304, 408); check("a second click unticks it", b.chosen.isEmpty); await settle(0.4)
        await click(1040, 322); check("the list can be shown", b.choices.showsList); await settle(0.4)
        await click(400, 393); await wait { !b.isAtHome }; check("a folder in the list opens too", b.folder == first.id && b.chosen.isEmpty); await settle(0.4)
        await click(410, 322); await wait { b.folder == "/" }; check("the disk can be opened", b.folder == "/"); await settle(0.4)
        await click(290, 322); await wait { b.folder == home }; check("and Home again", b.isAtHome)
        let f = FixtureUpdates(found: FixtureUpdates.newer), v = Fixtures.model(updates: f), u = v.updates!
        v.settings.checksForUpdates = false; host.rootView = RootView(model: v); await settle(1)
        await click(50, 663); await wait { u.isShowing }; await settle(); check("a click on the version looks for updates", f.checks == 1 && u.isShowing)
        await click(50, 114); check("the window behind is out of reach", v.section == .smartCare)
        await click(357, 517); await settle(); check("Skip this version closes it", !u.isShowing && v.settings.skippedUpdate == "1.4.0")
        await click(50, 663); await wait { u.isShowing }; await settle(); await click(728, 517); await wait { u.phase == .installed }; check("Download and install runs", f.installs == 1 && u.phase == .installed)
        check("tab and space toggle a row (\(tabs) tabs)", ticked && s.selectedPathCount < full)
        if let frame = host.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) { frame.cacheDisplay(in: frame.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("smoke.png")) }
        w.contentView = nil; w.close()
        return ok
    }
}

let args = CommandLine.arguments
guard args.count > 1 else { print("Usage: OrbitShots <folder> [name filter]"); exit(2) }
for (name, real) in ["Harbor Studio": "Preview", "Filmroom": "Photo Booth", "Bandstand": "Music", "Northwind Browser": "Maps", "Game Forge Hub": "Chess", "Huddle": "Messages", "Tonearm": "Podcasts", "Paper Plane": "Mail", "Old Recorder": "VoiceMemos", "Calculator": "Calculator"] {
    OrbitIcons.preset(NSWorkspace.shared.icon(forFile: "/System/Applications/\(real).app"), for: "/Applications/\(name).app")
}
// Sample folders that this Mac may not have.
for n in ["Projects", "Private", ".agents", ".claude", ".codex", ".ssh"] { OrbitIcons.preset(NSWorkspace.shared.icon(for: .folder), for: NSHomeDirectory() + "/" + n) }
for n in ["Harbor", "Notes", "Website"] { for base in ["/", "/opt/"] { OrbitIcons.preset(NSWorkspace.shared.icon(for: .folder), for: base + n) } }
OrbitIcons.preset(NSWorkspace.shared.icon(for: .volume), for: "/Volumes/Backup SSD")
let nsApp = NSApplication.shared
nsApp.setActivationPolicy(.prohibited)
Task { @MainActor in
    let studio = Studio(out: URL(fileURLWithPath: args[1]), filter: args.count > 2 ? args[2] : nil)
    if args.contains("--smoke") { exit(await studio.smoke() ? 0 : 1) }
    if args.contains("--menus") { exit(await studio.menus() ? 0 : 1) }
    await studio.run()
    exit(0)
}
nsApp.run()

extension Studio {
    /// Opens the pull-downs of the Settings window with a real click and reads the names macOS shows in them.
    func menus() async -> Bool {
        var ok = true
        for (page, wanted) in [(SettingsView.Page.protection, ["Off", "Every hour", "Every day", "Every week", "Every month"]), (.menuBar, MenuBarValue.allCases.map(\.title))] {
            let size = CGSize(width: 560, height: 670), m = Fixtures.model(deep: FixtureDeepScan())
            let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(model: m, page: page)); w.orderFrontRegardless(); w.makeKey()
            try? await Task.sleep(for: .milliseconds(600))
            var found: [String]?
            let o = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
                guard let menu = n.object as? NSMenu else { return }
                RunLoop.main.add(Timer(timeInterval: 0.1, repeats: false) { _ in found = menu.items.filter { !$0.isSeparatorItem }.map(\.title); menu.cancelTracking() }, forMode: .common)
            }
            // The pull-down is at the right edge, on Protection below two buttons that open a file dialog. Its height on the page depends on the text above it.
            for y in stride(from: page == .protection ? 260.0 : 80, to: 520, by: 12) where found == nil {
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    w.sendEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: 505, y: size.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            NotificationCenter.default.removeObserver(o); w.orderOut(nil)
            let good = found == wanted; ok = ok && good
            print((good ? "ok    " : "FAILED ") + "\(page.rawValue) pull-down shows \(found.map { "\($0)" } ?? "nothing, none opened")")
        }
        return ok
    }
}
