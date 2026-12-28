import Foundation
import Testing
import OrbitCore
@testable import OrbitUI

/// Real files, but only in a temporary folder that the test made and removes again.
final class Sandbox: @unchecked Sendable {
    struct Mover: Trasher {
        let bin: URL
        func trash(_ url: URL) throws -> URL {
            let to = bin.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: to); return to
        }
    }
    let root: URL, bin: URL
    init() {
        let r = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("OrbitUITests-\(UUID().uuidString)")
        root = r.appendingPathComponent("files"); bin = r.appendingPathComponent("bin")
        for u in [root, bin] { try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
    }
    deinit { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    var remover: SafeRemover { SafeRemover(trasher: Mover(bin: bin), dryRun: false) }
    func file(_ n: String, on: Bool = true) -> PathEntry {
        let u = root.appendingPathComponent(n)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: u.path, contents: Data("x".utf8))
        return PathEntry(url: u, bytes: 1_000, isSelected: on)
    }
    func exists(_ p: PathEntry) -> Bool { FileManager.default.fileExists(atPath: p.url.path) }
}

/// Records what it was asked to do.
final class SpyEngine: SectionEngine, @unchecked Sendable {
    let section: SectionID, report: ScanReport
    private let lock = NSLock(); private var log: [[String]] = []
    var calls: [[String]] { lock.withLock { log } }
    init(_ r: ScanReport) { section = r.section; report = r }
    func scan(progress: @escaping ProgressHandler) async throws -> ScanReport { report }
    func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome {
        lock.withLock { log.append(items.map(\.id)) }
        return await remover.trash(items, progress: progress)
    }
}

@MainActor func until(_ limit: Double = 5, _ done: () -> Bool) async {
    let end = Date().addingTimeInterval(limit)
    while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(done())
}
func report(_ s: SectionID, _ items: [ScanItem], group: String = "g") -> ScanReport { ScanReport(section: s, groups: [ScanGroup(id: group, title: "G", subtitle: "", symbol: "doc", items: items)]) }

@MainActor @Suite struct SectionFlow {
    @Test func scanReviewActUndo() async {
        let box = Sandbox(), a = box.file("a"), b = box.file("b", on: false)
        let m = Fixtures.model(engines: [.cleanup: FixtureEngine(report(.cleanup, [ScanItem(id: "i", title: "I", paths: [a, b])]))], remover: box.remover), s = m.sections[.cleanup]!
        #expect(s.phase == .idle)
        m.startScan(.cleanup); #expect(s.phase == .scanning)
        await until { s.phase == .results }
        #expect(s.selectedBytes == 1_000 && s.totalBytes == 2_000)
        m.reviewSection(.cleanup)
        #expect(m.review?.pathCount == 1)
        #expect(box.exists(a), "Nothing may change before the review is confirmed")
        m.confirmReview()
        await until { s.phase == .done }
        #expect(!box.exists(a) && box.exists(b) && s.canUndo)
        #expect(s.groups[0].items[0].paths.map(\.id) == [b.id])
        await s.undo()
        #expect(box.exists(a) && s.phase == .results && s.restoreFailures.isEmpty && s.groups[0].items[0].paths.count == 2)
    }

    @Test func cancellingReviewChangesNothing() async {
        let box = Sandbox(), a = box.file("a")
        let m = Fixtures.model(engines: [.cleanup: FixtureEngine(report(.cleanup, [ScanItem(id: "i", title: "I", paths: [a])]))], remover: box.remover)
        m.startScan(.cleanup); await until { m.sections[.cleanup]!.phase == .results }
        m.reviewSection(.cleanup); m.cancelReview()
        #expect(m.review == nil && box.exists(a) && m.sections[.cleanup]!.phase == .results)
    }

    @Test func stoppingAScanGoesBack() async {
        let m = Fixtures.model(delay: .seconds(20)), s = m.sections[.cleanup]!
        m.startScan(.cleanup); await until { s.progress.bytesFound > 0 }
        s.cancelScan(); #expect(s.phase == .idle)
        try? await Task.sleep(for: .milliseconds(120)); #expect(s.phase == .idle && !s.hasReport)
    }

    @Test func failuresAndMissingEngines() async {
        let m = Fixtures.model(engines: [.cleanup: FixtureEngine(report(.cleanup, []), failure: "No access")]), s = m.sections[.cleanup]!
        #expect(m.sections[.protection]!.phase == .unavailable)
        m.startScan(.protection); #expect(m.sections[.protection]!.phase == .unavailable)
        m.startScan(.cleanup); await until { s.phase == .failed("No access") }
        s.reset(); #expect(s.phase == .idle)
    }

    @Test func partialFailureIsReported() async {
        let box = Sandbox(), a = box.file("a"), gone = PathEntry(url: box.root.appendingPathComponent("gone"), bytes: 5, isSelected: true)
        let m = Fixtures.model(engines: [.cleanup: FixtureEngine(report(.cleanup, [ScanItem(id: "i", title: "I", paths: [a, gone])]))], remover: box.remover), s = m.sections[.cleanup]!
        m.startScan(.cleanup); await until { s.phase == .results }
        m.reviewSection(.cleanup); m.confirmReview(); await until { s.phase == .done }
        #expect(s.outcome?.trashed.count == 1 && s.outcome?.failures.count == 1)
    }

    @Test func dryRunKeepsFilesAndResults() async {
        let box = Sandbox(), a = box.file("a")
        let m = Fixtures.model(engines: [.cleanup: FixtureEngine(report(.cleanup, [ScanItem(id: "i", title: "I", paths: [a])]))]), s = m.sections[.cleanup]!
        m.startScan(.cleanup); await until { s.phase == .results }
        m.reviewSection(.cleanup); m.confirmReview(); await until { s.phase == .done }
        #expect(box.exists(a) && s.outcome?.wasDryRun == true && !s.canUndo && s.groups[0].items.count == 1)
    }
}

@MainActor @Suite struct Safety {
    @Test func ignoredPathsAreNeverSent() async {
        let box = Sandbox(), a = box.file("keep/a"), b = box.file("b")
        let m = Fixtures.model(engines: [.cleanup: FixtureEngine(report(.cleanup, [ScanItem(id: "i", title: "I", paths: [a, b])]))], remover: box.remover), s = m.sections[.cleanup]!
        m.startScan(.cleanup); await until { s.phase == .results }
        m.reviewSection(.cleanup)
        // Ignored while the review was already open: the copy in the review still says "selected".
        m.settings.ignore(box.root.appendingPathComponent("KEEP"))
        m.confirmReview(); await until { s.phase == .done }
        #expect(box.exists(a) && !box.exists(b))
        #expect(OrbitSettings.isIgnored("/a", by: ["/a/b"]) && OrbitSettings.isIgnored("/a/b/c", by: ["/a/b"]) && !OrbitSettings.isIgnored("/a/bc", by: ["/a/b"]))
    }

    @Test func oneCopyAlwaysStays() async {
        let box = Sandbox(), p = [box.file("1", on: false), box.file("2"), box.file("3")]
        let spy = SpyEngine(report(.clutter, [ScanItem(id: "set", title: "Set", paths: p)], group: "duplicates"))
        let m = Fixtures.model(engines: [.clutter: spy], remover: box.remover), s = m.sections[.clutter]!
        m.startScan(.clutter); await until { s.phase == .results }
        #expect(s.togglePath(groupID: "duplicates", itemID: "set", pathID: p[0].id) == .keepsLastCopy)
        s.select(.none, groupID: "duplicates"); s.select(.all, groupID: "duplicates")
        #expect(s.groups[0].items[0].paths.map(\.isSelected) == [false, true, true])
        #expect(s.togglePath(groupID: "duplicates", itemID: "set", pathID: p[1].id) == .changed)
        #expect(s.togglePath(groupID: "duplicates", itemID: "set", pathID: p[0].id) == .changed)
        m.reviewSection(.clutter)
        m.review!.togglePath(part: 0, item: 0, path: 1); #expect(m.review!.hint != nil)
        m.confirmReview(); await until { s.phase == .done }
        #expect(!box.exists(p[0]) && box.exists(p[1]) && !box.exists(p[2]))
        #expect(s.groups[0].items.isEmpty, "The last copy must not be offered as a duplicate")
        // Even an engine that ticks everything cannot get every copy removed.
        let all = ScanItem(id: "x", title: "x", paths: [PathEntry(url: URL(fileURLWithPath: "/a"), isSelected: true), PathEntry(url: URL(fileURLWithPath: "/b"), isSelected: true)])
        #expect(SectionModel.keepingOne(all, in: .clutter).paths.filter(\.isSelected).count == 1)
    }

    @Test func emptyTrashAsksAloneAndGoesFirst() async {
        let box = Sandbox(), a = box.file("a")
        let trash = ScanItem(id: "t", title: "Empty Trash", action: .task("empty-trash"))
        let spy = SpyEngine(report(.cleanup, [ScanItem(id: "i", title: "I", paths: [a]), trash]))
        let m = Fixtures.model(engines: [.cleanup: spy], remover: box.remover), s = m.sections[.cleanup]!
        m.startScan(.cleanup); await until { s.phase == .results }
        s.select(.all, groupID: "g"); #expect(s.selectedTaskCount == 0, "Select all must not include emptying the Trash")
        s.toggleItem(groupID: "g", itemID: "t")
        m.reviewSection(.cleanup); m.confirmReview()
        #expect(m.review?.isAskingPermanent == true && spy.calls.isEmpty && box.exists(a))
        m.answerPermanentDeletion(true); await until { s.phase == .done }
        #expect(spy.calls == [["t"], ["i"]] && s.canUndo)
        // Saying no keeps the rest.
        await s.undo(); m.reviewSection(.cleanup); m.confirmReview(); m.answerPermanentDeletion(false)
        await until { spy.calls.count == 3 }
        #expect(spy.calls.last == ["i"])
        #expect(ScanItem(id: "", title: "", action: .task("cleanup.emptyTrash")).isEmptyTrash)
    }

    @Test func emptyingTheTrashEndsOlderUndo() async {
        let box = Sandbox()
        let m = Fixtures.model(engines: [.cleanup: SpyEngine(report(.cleanup, [ScanItem(id: "t", title: "Empty Trash", action: .task("empty-trash"), isTaskSelected: true)])),
                                         .clutter: SpyEngine(report(.clutter, [ScanItem(id: "i", title: "I", paths: [box.file("a")])]))], remover: box.remover)
        for s in [SectionID.clutter, .cleanup] { m.startScan(s); await until { m.sections[s]!.phase == .results } }
        m.reviewSection(.clutter); m.confirmReview(); await until { m.sections[.clutter]!.phase == .done }
        #expect(m.sections[.clutter]!.canUndo)
        m.reviewSection(.cleanup); m.confirmReview(); m.answerPermanentDeletion(true); await until { m.sections[.cleanup]!.phase == .done }
        #expect(!m.sections[.clutter]!.canUndo)
    }

    @Test func deletedBytesAreNotCalledMoved() async {
        let trash = ScanItem(id: "t", title: "Trash", paths: [PathEntry(url: URL(fileURLWithPath: "/x"), bytes: 700, isSelected: false)], action: .task("empty-trash"), isTaskSelected: true)
        let box = Sandbox(), m = Fixtures.model(engines: [.cleanup: SpyEngine(report(.cleanup, [ScanItem(id: "i", title: "I", paths: [box.file("a")]), trash]))], remover: box.remover), s = m.sections[.cleanup]!
        var reported: [SectionID] = []; m.onReport = { reported.append($0) }
        m.startScan(.cleanup); await until { s.phase == .results }; #expect(reported == [.cleanup])
        m.reviewSection(.cleanup); m.confirmReview(); m.answerPermanentDeletion(true); await until { s.phase == .done }
        #expect(s.outcome?.bytes == 1_000 && s.deletedBytes == 700 && s.groups[0].items.isEmpty)
        await s.undo(); #expect(s.groups[0].items.map(\.id) == ["i"])
    }

    @Test func onlyHarmlessLinksOpen() {
        var opened: [URL] = []
        let m = OrbitAppModel(engines: [:], apps: FixtureApps(), space: FixtureSpace(), remover: SafeRemover(dryRun: true), assistant: FixtureAssistant(),
                              settings: OrbitSettings(store: MemoryDefaults()), hasFullDiskAccess: { true }, revealInFinder: { _ in }, openURL: { opened.append($0) })
        m.visit(URL(string: "file:///Applications/X.app")!); m.visit(URL(string: "https://example.com")!)
        #expect(opened.map(\.absoluteString) == ["https://example.com"])
    }
}

@MainActor @Suite struct SmartCare {
    @Test func scansEverythingAndLinks() async {
        let m = Fixtures.model()
        m.startScan(.smartCare); await until { m.smartCare.phase == .results }
        #expect(m.smartCare.rows.map(\.state) == [.ready, .ready, .attention, .ready, .ready])
        m.openFromSmartCare(m.smartCare.rows[1])
        #expect(m.section == .clutter && m.sections[.clutter]!.openGroupID == "duplicates")
        m.openFromSmartCare(m.smartCare.rows[4]); #expect(m.section == .applications && m.apps.tab == .updates)
    }
    @Test func leavesOutTrashAndPersonalFiles() async {
        let m = Fixtures.model(); m.startScan(.smartCare); await until { m.smartCare.phase == .results }
        m.sections[.cleanup]!.toggleItem(groupID: "trash", itemID: "empty-trash")
        m.sections[.clutter]!.toggleItem(groupID: "large", itemID: "Windows.iso")
        m.reviewSmartCare()
        #expect(m.review?.emptyTrashItem == nil && m.review?.items.contains { $0.id == "Windows.iso" } == false)
        #expect(m.review?.remarks.count == 2)
    }
    @Test func stopKeepsWhatIsDone() async {
        let m = Fixtures.model(engines: [.cleanup: FixtureEngine(Fixtures.cleanup), .clutter: FixtureEngine(Fixtures.clutter, stepDelay: .seconds(20))])
        m.startScan(.smartCare); await until { m.smartCare.finished.contains(.cleanup) }
        m.smartCare.cancelScan()
        #expect(m.smartCare.phase == .results && m.sections[.cleanup]!.hasReport && m.sections[.clutter]!.phase == .idle)
    }
}

@MainActor @Suite struct Applications {
    @Test func systemAppsCanBeHidden() async throws {
        let settings = OrbitSettings(store: MemoryDefaults()), a = await loaded(Fixtures.model(settings: settings)), all = a.visible.count
        #expect(a.showsSystemApps && a.systemAppCount == 1); a.showsSystemApps = false
        #expect(a.visible.count == all - 1 && !a.visible.contains(where: \.isSystem) && a.counted.count == all - 1 && !settings.showsSystemApps)
        a.query = "Calculator"; #expect(a.visible.isEmpty); a.showsSystemApps = true; #expect(a.visible.count == 1)
    }
    @Test func onlyAConfirmedNameCountsAsIdentified() {
        func app(_ s: AppSignature, _ src: InstalledApp.Source = .identifiedDeveloper) -> InstalledApp { var a = Fixtures.apps[0]; a.source = src; a.signature = s; return a }
        let good = app(AppSignature(state: .confirmed, developer: "Sample Ltd")); #expect(Signer(good).kind == .identified && Signer.developer(good).name == "Sample Ltd")
        #expect(Signer(app(AppSignature(state: .confirmed), .appStore)).kind == .appStore && Signer(app(AppSignature(state: .confirmed, developer: "Sample Ltd"), .homebrew)).kind == .identified)
        for s in [AppSignature.State.unconfirmed("Sample Ltd"), .changed("Sample Ltd"), .anonymous, .unsigned] { let a = app(AppSignature(state: s), .homebrew); #expect(Signer(a).kind == .unknown && Signer.developer(a).name == "Unknown") }
    }
    func loaded(_ m: OrbitAppModel) async -> AppsModel { m.select(.applications); await until { m.apps.appsState == .loaded }; return m.apps }

    @Test func tabsSearchAndSort() async {
        let a = await loaded(Fixtures.model())
        #expect(a.visible.first?.name == "Harbor Studio")
        a.sort = .name; #expect(a.visible.first?.name == "Bandstand")
        a.query = "hud"; #expect(a.visible.map(\.name) == ["Huddle"]); a.query = ""
        a.tab = .unused; #expect(Set(a.visible.map(\.name)) == ["Bandstand", "Game Forge Hub", "Old Recorder"])
        a.tab = .large; #expect(a.visible.count == 5)
    }
    @Test func protectedAppsCannotBeSelected() async {
        let a = await loaded(Fixtures.model())
        a.selectAllVisible(); #expect(a.selection.count == 9 && !a.selectedApps.contains { $0.protectedReason != nil })
        a.clearSelection(); a.toggle(a.apps[2]); a.toggle(a.apps[4])
        #expect(a.selectionText.hasPrefix("2 apps selected, "))
    }
    func onDisk(_ box: Sandbox, running: Bool, quits: Bool) -> (OrbitAppModel, InstalledApp) {
        let p = box.file("Sample.app")
        let app = InstalledApp(name: "Sample", bundleID: "x", version: nil, url: p.url, appBytes: 1_000, lastOpened: nil, source: .unknown, isRunning: running, protectedReason: nil)
        return (Fixtures.model(engines: [:], apps: FixtureApps(apps: [app], quits: quits), remover: box.remover), app)
    }
    func uninstall(_ m: OrbitAppModel, _ app: InstalledApp) async {
        m.reviewUninstall([app]); await until { m.review != nil }
        // Only the bundle exists in the sandbox; the sample's other paths point nowhere.
        for i in m.review!.parts[0].items[0].paths.indices.dropFirst() where m.review!.parts[0].items[0].paths[i].isSelected { m.review!.togglePath(part: 0, item: 0, path: i) }
        m.confirmReview(); await until { m.apps.phase == .done }
    }
    @Test func uninstallAndUndo() async {
        let box = Sandbox(), (m, app) = onDisk(box, running: true, quits: true)
        _ = await loaded(m); await uninstall(m, app)
        #expect(!FileManager.default.fileExists(atPath: app.url.path) && m.apps.apps.isEmpty && m.apps.outcomeTitle == "1 app uninstalled")
        await m.apps.undo(); #expect(FileManager.default.fileExists(atPath: app.url.path))
    }
    @Test func anAppThatStaysOpenKeepsItsFiles() async {
        let box = Sandbox(), (m, app) = onDisk(box, running: true, quits: false)
        _ = await loaded(m); await uninstall(m, app)
        #expect(FileManager.default.fileExists(atPath: app.url.path) && m.apps.outcome?.failures.first?.name == "Sample")
    }
}

@MainActor @Suite struct Lens {
    @Test func drillAndSelect() async {
        let m = Fixtures.model(), l = m.lens
        m.startScan(.spaceLens); await until { l.phase == .browsing }
        let movies = l.children[0], free = l.children.first { $0.name == "Virtual machines" }!
        l.toggle(movies); #expect(l.selection.isEmpty, "Protected folders stay unselected")
        #expect(l.blockReason(free) == nil)
        #expect(l.blockReason(FolderNode(url: URL(fileURLWithPath: "/System/Library"), name: "", bytes: 1, isDirectory: true)) != nil)
        await l.open(movies); let inside = l.children[1]
        l.toggle(inside); #expect(l.selectedBytes == inside.bytes)
        await l.open(l.children[0]); #expect(l.trail.count == 3)
        await l.goBack(to: 0); #expect(l.trail.count == 1 && l.children[0] == movies)
        m.reviewSpaceLens(); #expect(m.review?.items.map(\.title) == [inside.name])
    }
    @Test func aFolderCoversItsContents() {
        let m = Fixtures.model().lens, dir = URL(fileURLWithPath: NSHomeDirectory() + "/orbit-sample-\(UUID().uuidString)")
        let parent = FolderNode(url: dir, name: "p", bytes: 10, isDirectory: true), child = FolderNode(url: dir.appendingPathComponent("c"), name: "c", bytes: 4, isDirectory: false)
        m.toggle(child); m.toggle(parent)
        #expect(m.selectedBytes == 10 && m.isSelected(child)); m.toggle(child); #expect(m.selectedBytes == 10)
    }
}

@MainActor @Suite struct Details {
    @Test func settingsPersist() {
        let d = MemoryDefaults(), s = OrbitSettings(store: d)
        #expect(!s.notifications && s.appearance == .system && !s.onboardingDone)
        s.appearance = .dark; s.hiddenTiles = [.cpu]; s.disabledAlerts = [.lowDisk]; s.ignoredPaths = ["/x"]; s.menuBarValue = .memory; s.notifications = true
        let t = OrbitSettings(store: d)
        #expect(t.appearance == .dark && t.hiddenTiles == [.cpu] && t.disabledAlerts == [.lowDisk] && t.ignoredPaths == ["/x"] && t.menuBarValue == .memory && t.notifications)
        #expect(d.object(forKey: "look") as? String == "deep" && d.object(forKey: "menu.barValue") as? String == "memory")
    }
    @Test func ringLayout() {
        let a = RingLayout.arcs([98, 1, 0.001])
        #expect(a.allSatisfy { $0.end - $0.start > 0.003 } && a.last!.end <= 1.0001)
        #expect(zip(a, a.dropFirst()).allSatisfy { $0.end <= $1.start })
        #expect(RingLayout.arcs([5]).first! == (0, 1) && RingLayout.arcs([0, 0]).allSatisfy { $0.end == 0 })
        #expect(RingLayout.arcs([1, 1], sweep: 0.5).last!.end <= 0.5)
        #expect(RingLayout.index(at: CGPoint(x: 100, y: 5), size: 200, thickness: 20, arcs: [(0, 0.5), (0.5, 1)]) == 0)
        #expect(RingLayout.index(at: CGPoint(x: 100, y: 100), size: 200, thickness: 20, arcs: [(0, 1)]) == nil)
    }
    @Test func assistantSeesASummaryAndNavigates() async {
        let bot = FixtureAssistant(), m = Fixtures.model(assistant: bot)
        #expect(m.summary(of: .cleanup).isScanned == false)
        m.startScan(.cleanup); await until { m.sections[.cleanup]!.phase == .results }
        #expect(bot.context?.summary(of: .cleanup).groups.first?.topItems.first == "Northwind Browser")
        bot.context?.open(.cleanup, groupID: "logs"); #expect(m.section == .cleanup && m.sections[.cleanup]!.openGroup?.title == "Logs")
    }
    @Test func thousandsOfRowsStayQuick() async {
        let m = Fixtures.model(engines: [.cleanup: FixtureEngine(Fixtures.huge(5_000))]), s = m.sections[.cleanup]!
        m.startScan(.cleanup); await until(20) { s.phase == .results }
        s.openGroupID = "caches"; #expect(s.rows.count == 5_002)
        let t = ContinuousClock().measure { for i in 0..<20 { s.toggleItem(groupID: "caches", itemID: "i\(i)") } }
        print("20 ticks in 5,000 items: \(t)")
        #expect(t < .seconds(1))
        s.query = "cache 499"; #expect(s.rows.filter { $0.path == nil }.count == 11)
    }

    @Test @MainActor func startupProgramsFilterAndSwitch() async throws {
        let m = Fixtures.model(); m.select(.startup)
        for _ in 0..<200 where m.startup.state != .loaded { try await Task.sleep(for: .milliseconds(5)) }
        #expect(m.startup.count(.on) == 3 && m.startup.count(.off) == 1)
        let i = try #require(m.startup.items.first { $0.id == "a" })
        await m.startup.set(i, on: false)
        #expect(m.startup.count(.on) == 2 && m.startup.changing.isEmpty)
        m.startup.tab = .off; #expect(m.startup.visible.map(\.id) == ["c", "a"])
        #expect(await m.startup.set(try #require(m.startup.items.first { $0.id == "d" }), on: false) == nil); #expect(m.startup.count(.on) == 2)
    }
}
