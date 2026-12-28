import Foundation
import Testing
import OrbitCore
@testable import OrbitUI

@MainActor @Suite struct BackupModelTests {
    func home(_ p: String) -> String { NSHomeDirectory() + "/" + p }
    func entry(_ p: String) -> BrowserEntry { BrowserEntry(path: home(p), name: p, isFolder: true) }

    @Test func everySectionHasItsOwnKey() {
        #expect(Set(SectionID.allCases.map(\.shortcut)).count == SectionID.allCases.count && SectionID.smartCare.shortcut == "1" && SectionID.allCases.last?.shortcut == "0")
    }
    @Test func aBuildWithoutBackupHidesIt() {
        let m = Fixtures.model(backup: nil); m.select(.backup); #expect(m.section == .smartCare && !m.shownSections.contains(.backup))
    }
    @Test func nothingIsTickedAtFirstAndTicksAreRemembered() async throws {
        let settings = OrbitSettings(store: MemoryDefaults()), b = try #require(Fixtures.model(settings: settings).backup)
        await b.load(measuresAll: true); #expect(b.chosen.isEmpty && b.choices.folder == nil)
        b.toggle(try #require(b.item("claude"))); b.toggle(try #require(b.item("desktop"))); b.setSaveFolder(FixtureBackup.drive)
        #expect(b.choices.state(home("Desktop")) == .all)
        let again = try #require(Fixtures.model(settings: settings).backup); await again.load(measuresAll: true)
        #expect(again.chosen.map(\.title) == ["Claude", "Desktop"] && again.choices.folder == FixtureBackup.drive.path)
        await until { !again.isMeasuring }; #expect(again.chosenBytes == 1_900_000_000 + 4 * 640_000_000)
    }
    @Test func aTickedGroupCoversItsFolder() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: false)
        b.toggle(entry(".claude")); #expect(b.chosen.map(\.title) == [".claude"])
        b.toggle(try #require(b.item("claude"))); #expect(b.chosen.map(\.title) == ["Claude"] && b.coveredBy(home(".claude/x")) == "Claude")
        let before = b.choices; b.toggle(entry(".claude")); #expect(b.choices == before)
    }
    @Test func leavingSomethingOutMeasuresAgain() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: true)
        b.toggle(entry("Projects")); await until { !b.isMeasuring }; let all = b.chosenBytes
        b.toggle(entry("Projects/Harbor")); await until { !b.isMeasuring }
        #expect(b.chosenBytes < all && b.chosen[0].leftOut == 1)
        b.remove(b.chosen[0]); #expect(b.chosen.isEmpty && b.choices.excluded.isEmpty)
    }
    @Test func addsWhatIsDraggedInOnce() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: false)
        let u = URL(fileURLWithPath: home("Movies")); b.add([u, u, URL(string: "https://example.com")!]); #expect(b.chosen.count == 1)
    }
    @Test func thePasswordHasToMatchAndIsForgotten() async throws {
        let f = FixtureBackup(), b = try #require(Fixtures.model(backup: f).backup); await b.load(measuresAll: false)
        b.prepare(); await until { b.plan != nil }
        #expect(b.blockedBecause != nil); b.password = "a"; b.passwordAgain = "b"; b.start(); #expect(!b.isRunning && f.passwords.isEmpty)
        b.passwordAgain = "a"; #expect(b.blockedBecause == nil); b.start()
        await until { if case .done = b.phase { true } else { false } }
        #expect(f.passwords == ["a"] && b.password.isEmpty && b.passwordAgain.isEmpty)
    }
    @Test func aProblemIsShown() async throws {
        let b = try #require(Fixtures.model(backup: FixtureBackup(failure: "Choose where to save first.")).backup)
        b.prepare(); await until { b.problem != nil }; #expect(b.problem == "Choose where to save first."); if case .picking = b.phase {} else { Issue.record("not back at picking") }
    }
    @Test func stopIsPassedOn() async throws {
        let f = FixtureBackup(delay: .milliseconds(20)), b = try #require(Fixtures.model(backup: f).backup); b.stop(); #expect(f.stops == 0)
        b.prepare(); await until { b.plan != nil }; b.password = "a"; b.passwordAgain = "a"; b.start(); #expect(b.isRunning); b.stop(); #expect(f.stops == 1)
        b.back(); #expect(b.isRunning)
    }

    @Test func theUserPicksThePlace() async throws {
        let f = FixtureBackup(), r = try #require(Fixtures.model(backup: f).restore)
        r.choose(FixtureBackup.drive); await until { r.info != nil }
        #expect(r.place == nil); r.compare(); if case .place = r.phase {} else { Issue.record("went on without a place") }
        r.pick(.original); r.compare(); await until { r.plan != nil }
        #expect(r.filter == .different && r.matching.count == 4 && r.count(.same) == 280 && r.willRestore == 7 && r.replacesDifferent)
        r.replacesDifferent = false; #expect(r.willRestore == 3); r.start()
        await until { if case .done = r.phase { true } else { false } }; #expect(f.replaced == [false])
    }
    @Test func waitsForOpenAppsAndRoom() async throws {
        let f = FixtureBackup(); var p = FixtureBackup.fullRestorePlan; p.openApps = ["Claude"]; f.restorePlan = p
        let r = try #require(Fixtures.model(backup: f).restore); r.choose(FixtureBackup.drive); await until { r.info != nil }; r.pick(.original); r.compare(); await until { r.plan != nil }
        #expect(r.blockedBecause?.contains("Claude") == true); r.start(); #expect(!r.isRunning)
        p.openApps = []; p.freeBytes = 1; f.restorePlan = p; r.checkAgain(); await until { r.plan?.openApps.isEmpty == true }; #expect(r.blockedBecause?.contains("free space") == true)
    }
    @Test func aBadArchiveIsExplained() async throws {
        let r = try #require(Fixtures.model(backup: FixtureBackup(failure: "The archive is damaged.")).restore); r.choose(FixtureBackup.drive); await until { r.problem != nil }
        if case .choosing = r.phase {} else { Issue.record("wrong step") }
    }
    @Test func onlyOneOfTheTwoRuns() async throws {
        let m = Fixtures.model(backup: FixtureBackup(delay: .milliseconds(200))), b = try #require(m.backup), r = try #require(m.restore)
        r.choose(FixtureBackup.drive); await until { r.info != nil }; r.pick(.original); r.compare(); await until { r.plan != nil }; #expect(r.blockedBecause == nil)
        await b.load(measuresAll: false); b.toggle(try #require(b.item("claude"))); b.setSaveFolder(FixtureBackup.drive); b.prepare(); await until { b.plan != nil }
        b.password = "a"; b.passwordAgain = "a"; b.start(); #expect(b.isRunning && r.blockedBecause?.contains("backup is running") == true); r.start(); #expect(!r.isRunning)
    }
    @Test func aWholeDiskCannotBeDraggedIn() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: false); b.add([URL(fileURLWithPath: "/Volumes")]); #expect(b.chosen.isEmpty && b.problem != nil)
    }
    @Test func allHomeFoldersAtOnce() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: false)
        let all = b.homeFolders.map(\.path); #expect(all.count > 3 && !b.homeFolders.contains { $0.name.hasPrefix(".") || !$0.isFolder } && b.homeState == .none)
        b.toggleHome(); #expect(b.homeState == .all && Set(b.choices.roots) == Set(all))
        // What was left out inside a folder stays left out.
        let part = all[0] + "/part"; b.toggle(BrowserEntry(path: part, name: "part", isFolder: true)); #expect(b.homeState == .all)
        b.toggle(BrowserEntry(path: all[1], name: "x", isFolder: true)); #expect(b.homeState == .some)
        b.toggleHome(); #expect(b.homeState == .all && b.choices.exclusions(under: all[0]) == [part])
        b.toggleHome(); #expect(b.homeState == .none && b.chosen.isEmpty)
    }
    @Test func allHomeFoldersWhenHomeItselfIsTicked() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: false)
        b.add([URL(fileURLWithPath: NSHomeDirectory())]); #expect(b.homeState == .all); b.toggleHome(); #expect(b.homeState == .none && b.chosen.isEmpty)
    }
    @Test func allAgentsAtOnce() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: false)
        #expect(b.agents.count == 8 && b.agentState == .none && !b.otherSuggestions.contains { $0.isAgent }); b.toggle(try #require(b.item("certificates")))
        b.toggleAgents(); #expect(b.agentState == .all && b.chosen.count == 9); b.toggle(try #require(b.item("grok"))); #expect(b.agentState == .some)
        b.toggleAgents(); #expect(b.agentState == .all); b.toggleAgents(); #expect(b.agentState == .none && b.chosen.map(\.id) == ["certificates"])
    }
    @Test func filesOfAGroupCanBeLeftOut() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: true); let claude = try #require(b.item("claude")); b.toggle(claude)
        b.view("claude"); await b.lookInside("claude"); #expect(b.viewing == "claude" && b.parts(of: "claude").map(\.id) == claude.paths)
        await b.openPart(claude.paths[0]); let rows = b.parts(of: "claude"); #expect(rows[0].isOpen && rows[1].depth == 1 && rows[1].name == "Harbor")
        b.togglePart(rows[1], of: "claude"); #expect(b.parts(of: "claude")[0].state == .some && b.parts(of: "claude")[1].state == .none && b.chosen[0].leftOut == 1 && b.isTicked(claude) == .some)
        // Taking out every part takes out the item, and ticking it again starts with all of it.
        for r in b.parts(of: "claude") where r.depth == 0 { if r.state == .some { b.togglePart(r, of: "claude") } }
        for p in claude.paths { b.togglePart(try #require(b.parts(of: "claude").first { $0.id == p }), of: "claude") }
        #expect(b.chosen.isEmpty && b.viewing == nil && b.choices.leftOut.isEmpty); b.toggle(claude); #expect(b.isTicked(claude) == .all)
    }
    @Test func filesOfAFolderCanBeLeftOut() async throws {
        let b = try #require(Fixtures.model().backup); await b.load(measuresAll: false); b.toggle(entry("Projects")); let id = home("Projects")
        b.view(id); await b.lookInside(id); #expect(b.parts(of: id).count == 5); b.togglePart(b.parts(of: id)[1], of: id)
        #expect(b.choices.exclusions(under: id) == [id + "/Harbor"] && b.parts(of: id)[1].state == .none && !b.parts(of: id)[1].isFolder); b.togglePart(b.parts(of: id)[1], of: id); #expect(b.choices.exclusions(under: id).isEmpty)
    }
    @Test func theReviewCanBeChanged() async throws {
        let s = OrbitSettings(store: MemoryDefaults()); s.backupChoices = FixtureBackup.choices
        let f = FixtureBackup(), b = try #require(Fixtures.model(settings: s, backup: f).backup); await b.load(measuresAll: false); b.prepare(); await until { b.plan != nil }
        let all = try #require(b.plan).items.count; b.toggleLeftOut(FixtureBackup.fullPlan.earlier[0]); b.password = "a"; b.passwordAgain = "a"
        b.removeFromReview(try #require(b.plan?.items.first { $0.item.title == "Projects" }))
        // Nothing starts with a plan that no longer matches.
        #expect(b.isUpdating && b.blockedBecause != nil && b.lastRemoval?.title == "Projects"); b.start(); #expect(!b.isRunning)
        await until { !b.isUpdating }; #expect(b.plan?.items.count == all - 1 && b.plan?.leftOut == [FixtureBackup.fullPlan.earlier[0].path] && b.blockedBecause == nil && f.prepared.last?.roots == [home("Downloads")])
        b.undoRemoval(); await until { !b.isUpdating }; #expect(b.plan?.items.count == all && b.lastRemoval == nil && b.choices == FixtureBackup.choices)
        b.toggleOpened("claude"); await until { !b.parts(of: "claude").isEmpty }; b.togglePart(b.parts(of: "claude")[1], of: "claude"); await until { !b.isUpdating }
        #expect(b.plan?.items.first { $0.id == "claude" }?.excluded.count == 1)
        for i in try #require(b.plan).items { b.removeFromReview(i) }
        if case .picking = b.phase {} else { Issue.record("an empty review stayed open") }
        #expect(b.chosen.isEmpty && b.plan == nil && !b.isUpdating)
    }
    @Test func theRingClosesBeforeTheResult() async throws {
        let b = try #require(Fixtures.model().backup); b.prepare(); await until { b.plan != nil }; b.password = "a"; b.passwordAgain = "a"; b.start()
        await until { b.isFinishing }; #expect(b.busyFraction == 1); await until { !b.isRunning }; if case .done(let r) = b.phase { #expect(r.isComplete) } else { Issue.record("no result") }
    }
    @Test func linksOpenRestore() { let m = Fixtures.model(); m.open(.backup, groupID: "restore"); #expect(m.section == .backup && m.backup?.isShowingRestore == true) }
}
