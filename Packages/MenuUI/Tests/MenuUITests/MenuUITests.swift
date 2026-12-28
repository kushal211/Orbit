import AppKit
import OrbitCore
import Foundation
import MenuFixtures
import Testing
@testable import MenuUI

struct TestDefaults { let defaults = InMemoryDefaults() }
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct IgnoreTests {
    @Test func dayAndWeekEndButAlwaysDoesNot() {
        for (period, hidden, shown) in [(IgnorePeriod.day, 23.0, 26.0), (.week, 24 * 6.9, 24 * 7.1)] {
            var i = AlertIgnores()
            i.ignore(Fixture.lowDisk, period, now: t0)
            #expect(i.isIgnored(Fixture.lowDisk, now: t0.addingTimeInterval(hidden * 3600)))
            #expect(!i.isIgnored(Fixture.lowDisk, now: t0.addingTimeInterval(shown * 3600)))
        }
        var i = AlertIgnores()
        i.ignore(Fixture.lowDisk, .always, now: t0)
        #expect(i.isIgnored(Fixture.lowDisk, now: .distantFuture))
        i.stopIgnoring(Fixture.lowDisk.ignoreKey)
        #expect(!i.isIgnored(Fixture.lowDisk, now: t0))
    }
    @Test func keySurvivesNewProcessNumberButNotAnotherApp() {
        func alert(_ pid: Int32, _ path: String) -> SystemAlert {
            SystemAlert(id: "\(pid)", kind: .appNotResponding(ProcessUsage(pid: pid, name: "A", cpuPercent: 0, memoryBytes: 0, bundleURL: URL(fileURLWithPath: path))), title: "", message: "")
        }
        var i = AlertIgnores()
        i.ignore(alert(10, "/Applications/A.app"), .always, now: t0)
        #expect(i.isIgnored(alert(99, "/Applications/A.app"), now: t0))
        #expect(!i.isIgnored(alert(10, "/Applications/B.app"), now: t0))
        #expect(!i.isIgnored(Fixture.memory, now: t0))
    }
    @Test func visibleDropsDisabledIgnoredAndRepeated() {
        var i = AlertIgnores()
        i.ignore(Fixture.memory, .day, now: t0)
        let all = [Fixture.notResponding, Fixture.notResponding, Fixture.memory, Fixture.lowDisk, Fixture.lowBattery]
        #expect(i.visible(all, disabled: [.lowDisk], now: t0) == [Fixture.notResponding, Fixture.lowBattery])
    }
    @Test func savedAndReplaced() {
        let d = TestDefaults()
        var i = AlertIgnores()
        i.ignore(Fixture.lowDisk, .always, now: t0)
        i.ignore(Fixture.lowDisk, .day, now: t0)
        i.save(to: d.defaults)
        let back = AlertIgnores(defaults: d.defaults)
        #expect(back == i && back.entries.count == 1 && back.entries[0].until != nil)
    }
    @Test func notifiesOncePerAppearanceWithCooldown() {
        var g = NotificationGate()
        #expect(g.fresh([Fixture.memory], now: t0).count == 1)
        #expect(g.fresh([Fixture.memory], now: t0.addingTimeInterval(5)).isEmpty)
        #expect(g.fresh([], now: t0.addingTimeInterval(10)).isEmpty)
        #expect(g.fresh([Fixture.memory], now: t0.addingTimeInterval(15)).isEmpty)
        _ = g.fresh([], now: t0.addingTimeInterval(20))
        #expect(g.fresh([Fixture.memory], now: t0.addingTimeInterval(4000)).count == 1)
    }
}

@Suite struct FormatTests {
    @Test func rates() {
        #expect(MenuFormat.rate(0) == "0 Kbps")
        #expect(MenuFormat.rate(80_000) == "640 Kbps")
        #expect(MenuFormat.rate(124_999) == "1.0 Mbps")
        #expect(MenuFormat.rate(3_800_000) == "30 Mbps")
        #expect(MenuFormat.rate(250_000_000) == "2.0 Gbps")
        #expect(MenuFormat.rate(-.infinity) == "0 Kbps")
    }
    @Test func numbers() {
        #expect(MenuFormat.percent(101) == "100%")
        #expect(MenuFormat.percent(.nan) == "–")
        #expect(MenuFormat.processPercent(3.24) == "3.2%")
        #expect(MenuFormat.processPercent(9.96) == "10%")
        #expect(MenuFormat.processPercent(312.4) == "312%")
        #expect(MenuFormat.memoryPair(used: Int64(12.6 * 1_073_741_824), total: 18 * 1_073_741_824) == "12.6 of 18 GB")
        #expect(MenuFormat.duration(minutes: 250) == "4 h 10 min")
        #expect(MenuFormat.duration(minutes: 60) == "1 h")
        #expect(MenuFormat.duration(minutes: 7) == "7 min")
    }
    @Test func days() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let noon = c.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 12))!
        #expect(MenuFormat.day(noon.addingTimeInterval(-3600), now: noon, calendar: c) == "Today")
        #expect(MenuFormat.day(noon.addingTimeInterval(-13 * 3600), now: noon, calendar: c) == "Yesterday")
        #expect(MenuFormat.day(noon.addingTimeInterval(-5 * 86_400), now: noon, calendar: c) == "5 days ago")
    }
    @Test func historyKeepsFiveMinutesAndSurvivesClockChanges() {
        func s(_ x: Double) -> HistorySample { HistorySample(date: t0.addingTimeInterval(x), cpu: 1, memory: 1, download: 0, upload: 0) }
        var h = History()
        for x in stride(from: 0.0, through: 600, by: 10) { h.append(s(x)) }
        #expect(h.samples.count == 31)
        h.append(s(400))
        #expect(h.samples.last == s(400) && h.samples.count == 11)
    }
}

@Suite struct TileTests {
    @Test func batteryOnlyWhenPresentAndHiddenRespected() {
        var p = MenuPreferences()
        #expect(TileLayout.visible(p, hasBattery: true) == TileKind.allCases.filter { $0 != .updates })
        #expect(!TileLayout.visible(p, hasBattery: false).contains(.battery))
        p.hiddenTiles = [.cpu]
        #expect(!TileLayout.visible(p, hasBattery: true).contains(.cpu))
    }
    @Test func rowsOfTwo() {
        #expect(TileLayout.rows([.cpu, .memory, .network]) == [[.cpu, .memory], [.network]])
        #expect(TileLayout.rows([]).isEmpty)
    }
    @Test func orderIsRepaired() {
        var p = MenuPreferences()
        p.setTileOrder([.cpu, .cpu, .network])
        #expect(p.tileOrder.count == TileKind.allCases.count && p.tileOrder.prefix(2) == [.cpu, .network])
        p.moveTile(.network, by: -1)
        #expect(p.tileOrder.first == .network)
        p.moveTile(.network, by: -5)
        #expect(p.tileOrder.first == .network)
    }
    @Test func preferencesRoundTripAndDefaults() {
        let d = TestDefaults()
        #expect(MenuPreferences(defaults: d.defaults) == MenuPreferences())
        var p = MenuPreferences()
        p.barValue = .network; p.hiddenTiles = [.cpu]; p.refreshInterval = 5; p.disabledAlerts = [.lowDisk]; p.notifications = true; p.look = .deep
        p.moveTile(.cpu, by: -4); p.save(to: d.defaults)
        #expect(MenuPreferences(defaults: d.defaults) == p)
    }
    @Test func neverCheckedIsNotShownAsSafe() {
        let c = TileContent.make(.protection, snapshot: nil, status: SharedStatus())
        #expect(c.value == "Not checked" && c.mood == .unknown)
        #expect(TileContent.make(.protection, snapshot: nil, status: SharedStatus(protectionDate: t0, protectionFindings: 0), now: t0).mood == .good)
        #expect(TileContent.make(.protection, snapshot: nil, status: SharedStatus(protectionDate: t0, protectionFindings: 2), now: t0).value == "2 to review")
    }
    @Test func contentFromSnapshot() {
        let s = Fixture.snapshot(), st = SharedStatus()
        #expect(TileContent.make(.battery, snapshot: s, status: st).detail == "4 h 10 min left")
        #expect(TileContent.make(.devices, snapshot: s, status: st) == TileContent(value: "4 connected", detail: "Headphones 18%", gauge: nil, mood: .attention))
        #expect(TileContent.make(.network, snapshot: s, status: st).value == "30 Mbps")
        #expect(TileContent.make(.storage, snapshot: SystemSnapshot(), status: st).value == "–")
        #expect(TileContent.make(.cpu, snapshot: nil, status: st).mood == .unknown)
    }
    @Test func onlyRealAppsCanBeQuit() {
        func p(_ pid: Int32, _ path: String?) -> Bool { ProcessUsage(pid: pid, name: "x", cpuPercent: 0, memoryBytes: 0, bundleURL: path.map { URL(fileURLWithPath: $0) }).canQuit }
        #expect(p(500, "/Applications/Safari.app") && p(500, "/System/Applications/Mail.app"))
        #expect(!p(500, nil) && !p(1, "/Applications/Safari.app") && !p(500, "/System/Library/CoreServices/Finder.app") && !p(500, "/Applications/Orbit.app"))
        #expect(!p(getpid(), "/Applications/Safari.app"))
    }
}

@Suite struct PlacementTests {
    let screen = NSRect(x: 0, y: 0, width: 1512, height: 982), visible = NSRect(x: 0, y: 70, width: 1512, height: 874)
    private func panel(_ w: NSRect) -> NSRect { NSRect(x: w.minX + 44, y: w.minY + 56, width: w.width - 88, height: w.height - 56) }
    @Test func centeredUnderItem() {
        let f = panel(PanelPlacement.windowFrame(anchor: NSRect(x: 800, y: 950, width: 60, height: 30), screen: screen, visible: visible, width: 368))
        #expect(f.midX == 830 && f.maxY == 944 && f.width == 368 && f.minY >= visible.minY)
    }
    @Test func staysOnItsDisplay() {
        let f = panel(PanelPlacement.windowFrame(anchor: NSRect(x: 1480, y: 950, width: 30, height: 30), screen: screen, visible: visible, width: 368))
        #expect(f.maxX == 1504)
        let left = NSRect(x: -1920, y: 200, width: 1920, height: 1080)
        let g = panel(PanelPlacement.windowFrame(anchor: NSRect(x: -1910, y: 1256, width: 30, height: 24), screen: left, visible: left, width: 368))
        #expect(g.minX == -1912 && g.maxY == 1250)
    }
}

@MainActor @Suite struct ModelTests {
    private func make(_ m: FixtureMonitor, _ d: TestDefaults, dryRun: Bool = false, open: @escaping (SectionID?) -> Void = { _ in }) -> MenuModel {
        MenuModel(monitor: m, openMain: open, defaults: d.defaults, isDryRun: dryRun)
    }
    @Test func linksToAGroupFallBackToTheSection() {
        let d = TestDefaults(); var sections: [SectionID?] = [], groups: [String] = []
        let model = make(FixtureMonitor(), d) { sections.append($0) }
        model.open(.applications, group: "leftovers")
        #expect(sections == [.applications])
        model.openGroup = { groups.append("\($0.rawValue)/\($1)") }
        model.open(.applications, group: "leftovers")
        #expect(sections.count == 1 && groups == ["\(SectionID.applications.rawValue)/leftovers"])
    }
    @Test func quitNeedsConfirmation() async {
        let d = TestDefaults(), m = FixtureMonitor(), model = make(m, d)
        await model.confirmQuit(force: true)
        #expect(m.quits.isEmpty)
        model.askToQuit(Fixture.music)
        #expect(m.quits.isEmpty && model.pendingQuit?.stage == .asking)
        model.cancelQuit()
        await model.confirmQuit(force: false)
        #expect(m.quits.isEmpty)
        model.askToQuit(Fixture.music)
        await model.confirmQuit(force: false)
        #expect(m.quits.count == 1 && m.quits[0].force == false && model.pendingQuit == nil)
    }
    @Test func refusedQuitOffersForce() async {
        let d = TestDefaults(), m = FixtureMonitor(quitSucceeds: false), model = make(m, d)
        model.askToQuit(Fixture.music)
        await model.confirmQuit(force: false)
        #expect(model.pendingQuit?.stage == .stillOpen)
        await model.confirmQuit(force: true)
        #expect(m.quits.map(\.force) == [false, true])
    }
    @Test func dryRunChangesNothing() async {
        let d = TestDefaults(), m = FixtureMonitor(), model = make(m, d, dryRun: true)
        model.askToQuit(Fixture.music)
        await model.confirmQuit(force: true)
        await model.eject(URL(fileURLWithPath: "/Volumes/Backup"), name: "Backup")
        #expect(m.quits.isEmpty && m.ejected.isEmpty && model.ejectMessage != nil)
    }
    @Test func slowWhenClosedAndStoppedWhenAsleep() {
        let d = TestDefaults(), m = FixtureMonitor(), model = make(m, d)
        model.start(); model.panelDidOpen(); model.panelDidClose()
        #expect(m.intervals == [5, 2, 5])
        model.setSuspended(true)
        #expect(m.intervals.count == 3)
        model.setSuspended(false)
        #expect(m.intervals.count == 4)
        model.update { $0.barValue = .none }
        #expect(m.intervals.last == 20)
        model.stop()
    }
    @Test func ignoringHidesAlertAndPersists() {
        let d = TestDefaults(), model = make(FixtureMonitor(), d)
        model.receive(Fixture.snapshot(alerts: [Fixture.notResponding, Fixture.lowDisk]))
        #expect(model.alerts.count == 2)
        model.ignore(Fixture.notResponding, .week)
        #expect(model.alerts == [Fixture.lowDisk])
        let again = make(FixtureMonitor(), d)
        again.receive(Fixture.snapshot(alerts: [Fixture.notResponding]))
        #expect(again.alerts.isEmpty)
        again.stopIgnoring(Fixture.notResponding.ignoreKey)
        #expect(again.alerts.count == 1)
    }
    @Test func picksUpChangesFromTheMainApp() {
        let d = TestDefaults(), model = make(FixtureMonitor(), d)
        #expect(model.content(.protection).value == "Not checked")
        SharedStatus.recordProtection(findings: 0, in: d.defaults)
        var p = model.preferences; p.barValue = .memory; p.save(to: d.defaults)
        model.receive(Fixture.snapshot())
        #expect(model.content(.protection).mood == .good && model.barText == "70%")
    }
    @Test func openClosesPanelAndPassesSection() {
        let d = TestDefaults()
        var got: [SectionID?] = [], closed = 0
        let model = make(FixtureMonitor(), d) { got.append($0) }
        model.closePanel = { closed += 1 }
        model.open(.cleanup); model.open(nil)
        #expect(got == [.cleanup, nil] && closed == 2)
    }
    @Test func speedTestResult() async throws {
        let d = TestDefaults(), model = make(FixtureMonitor(), d)
        model.runSpeedTest()
        #expect(model.speedTest == .running)
        for _ in 0..<100 where model.speedTest == .running { try await Task.sleep(for: .milliseconds(10)) }
        guard case .done(let down, let up, _, _) = model.speedTest else { Issue.record("not done"); return }
        #expect(down == 412 && up == 38.4)
    }
}

@MainActor @Suite struct BarWidthTests {
    @Test func aPercentageTakesOnlyTheRoomItNeeds() {
        #expect(BarIcon.textWidth(.cpu, "9%") < BarIcon.textWidth(.cpu, "70%"))
        #expect(BarIcon.textWidth(.cpu, "70%") < BarIcon.textWidth(.cpu, "100%"))
    }
    @Test func networkSpeedKeepsItsWidth() {
        #expect(BarIcon.textWidth(.network, "↓ 1 Kbps") == BarIcon.textWidth(.network, "↓ 888 Mbps"))
    }
    /// The same button as the menu bar item has. Its content must not be cut.
    @Test(arguments: ["–", "9%", "70%", "100%"]) func theTextFits(text: String) {
        let b = NSButton(title: " " + text, image: BarIcon.image(gauge: 0.5, badge: false), target: nil, action: nil)
        b.isBordered = false; b.font = BarIcon.font; b.imagePosition = .imageLeading
        let room = BarIcon.itemLength(.cpu, text)
        #expect(b.intrinsicContentSize.width <= room, "needs \(b.intrinsicContentSize.width), has \(room)")
        // Any more and the highlight is wider at the sides than the one around Sound or Battery.
        #expect(room - b.intrinsicContentSize.width <= 1)
    }
}

@MainActor @Suite struct DeepScanTileTests {
    func wait(_ done: () -> Bool) async { let end = Date().addingTimeInterval(3); while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) } }
    func model(_ f: FixtureScan, _ announce: @escaping (DeepReport) -> Void = { _ in }) -> MenuModel {
        MenuModel(monitor: FixtureMonitor(), openMain: { _ in }, defaults: InMemoryDefaults(), deepScan: MenuDeepScan(f, announce: announce), isDryRun: true)
    }
    @Test func savedSettingsGetTheNewTileOnce() {
        let d = InMemoryDefaults()
        d.set(["storage", "protection", "cpu", "updates"], forKey: MenuKeys.tileOrder); d.set([String](), forKey: MenuKeys.hiddenTiles)
        MenuTileUpgrade.run(d)
        var p = MenuPreferences(defaults: d)
        #expect(p.tileOrder.prefix(3) == [.storage, .protection, .deepScan] && p.hiddenTiles == [.updates])
        // Turned on again by the user: it stays on.
        p.hiddenTiles = [.deepScan]; p.save(to: d); MenuTileUpgrade.run(d)
        #expect(MenuPreferences(defaults: d).hiddenTiles == [.deepScan])
    }
    @Test func aNewMacCanTurnUpdatesOnForGood() {
        let d = InMemoryDefaults()
        func open() -> MenuModel { MenuModel(monitor: FixtureMonitor(), openMain: { _ in }, defaults: d, isDryRun: true) }
        let m = open(); #expect(m.tiles.prefix(2) == [.protection, .deepScan] && !m.tiles.contains(.updates))
        m.update { $0.hiddenTiles = [] }
        #expect(open().tiles.contains(.updates))
    }
    @Test func lastResultIsShownHonestly() {
        func c(_ d: DeepLast?) -> TileContent { .make(.deepScan, snapshot: nil, status: SharedStatus(deep: d), now: t0) }
        #expect(c(nil).value == "Not scanned" && c(nil).mood == .unknown)
        #expect(c(DeepLast(date: t0, verdict: .clean, problems: 0)) == .init(value: "Nothing detected", detail: "Scanned today", mood: .good))
        #expect(c(DeepLast(date: t0, verdict: .clean, problems: 0, warnings: 2)).detail == "2 warnings, today")
        #expect(c(DeepLast(date: t0, verdict: .incomplete, problems: 0)) == .init(value: "Nothing detected", detail: "Some checks skipped, today", mood: .normal))
        #expect(c(DeepLast(date: t0, verdict: .clean, problems: 0, scope: "/a/Projects")).detail == "Only in Projects, today")
        #expect(c(DeepLast(date: t0, verdict: .problems, problems: 3)) == .init(value: "3 problems", detail: "Scanned today", mood: .attention))
        #expect(c(DeepLast(date: t0, verdict: .unknown, problems: 0)).mood == .unknown)
    }
    @Test func scanClosesThePanelShowsProgressAndAnnounces() async {
        let f = FixtureScan(); var said: [DeepVerdict] = [], closed = 0
        let m = model(f) { said.append($0.verdict) }; m.closePanel = { closed += 1 }
        m.scanAsAdministrator(); m.scanAsAdministrator(); await wait { !f.modes.isEmpty }
        #expect(m.content(.deepScan).value == "Waiting" && closed >= 1)
        f.send(.started); f.send(.progress(DeepProgress(done: 5, total: 20, step: "Cron jobs"))); await wait { m.content(.deepScan).gauge == 0.25 }
        #expect(m.content(.deepScan).detail == "5 of 20 checks")
        f.send(.finished(DeepReport(mode: .adminScan, verdict: .clean, date: t0, groups: []))); await wait { m.deepScan?.isActive == false }
        #expect(said == [.clean] && f.modes == [.adminScan])
    }
    @Test func aProblemBringsThePanelBackAndACancelDoesNot() async {
        let f = FixtureScan(), m = model(f); var opened = 0; m.openPanel = { opened += 1 }
        m.scanAsAdministrator(); await wait { f.modes.count == 1 }; f.send(.cancelled); await wait { m.deepScan?.isActive == false }
        try? await Task.sleep(for: .milliseconds(30)); #expect(opened == 0 && m.route == .home)
        m.scanAsAdministrator(); await wait { f.modes.count == 2 }; f.send(.failed("Busy")); await wait { opened == 1 }
        #expect(m.route == .detail(.deepScan) && m.deepScan?.problem == "Busy")
    }
    @Test func stopReachesTheScan() async {
        let f = FixtureScan(), m = model(f); m.scanAsAdministrator(); await wait { f.modes.count == 1 }
        f.send(.started); m.deepScan?.stop(); #expect(f.stops == 1 && m.content(.deepScan).value == "Stopping")
        f.send(.progress(DeepProgress(done: 1, total: 2, step: "x"))); try? await Task.sleep(for: .milliseconds(20)); #expect(m.deepScan?.phase == .stopping)
    }
}
