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
        #expect(b.agents.count == 8 && b.state(b.agents) == .none && !b.signing.contains { $0.isAgent || $0.kind == .folder }); b.toggle(try #require(b.item("certificates")))
        b.toggle(b.agents); #expect(b.state(b.agents) == .all && b.chosen.count == 9); b.toggle(try #require(b.item("grok"))); #expect(b.state(b.agents) == .some)
        b.toggle(b.agents); #expect(b.state(b.agents) == .all); b.toggle(b.agents); #expect(b.state(b.agents) == .none && b.chosen.map(\.id) == ["certificates"])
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
    /// Runs the sample choices to the end with this report, and gives back the model and its settings.
    func finished(_ report: BackupReport) async throws -> (BackupModel, OrbitSettings) {
        let s = OrbitSettings(store: MemoryDefaults()); s.backupChoices = FixtureBackup.choices
        let b = try #require(Fixtures.model(settings: s, backup: FixtureBackup(report: report)).backup); await b.load(measuresAll: false)
        b.prepare(); await until { b.plan != nil }; b.password = "a"; b.passwordAgain = "a"; b.start()
        await until { if case .done = b.phase { true } else { false } }
        return (b, s)
    }
    func result(_ i: BackupPlanItem, failure: String? = nil) -> BackupResult {
        BackupResult(id: i.id, title: i.item.title, output: failure == nil ? FixtureBackup.drive.appending(path: i.outputName) : nil, failure: failure)
    }
    @Test func whatWasSavedIsUnticked() async throws {
        let (b, s) = try await finished(BackupReport(results: FixtureBackup.fullPlan.items.map { result($0) }))
        // Also in the settings, in case Orbit is closed on the result. The place to save stays.
        #expect(s.backupChoices.isEmpty && s.backupChoices.excluded.isEmpty && s.backupChoices.folder == FixtureBackup.drive.path)
        b.back(); #expect(b.chosen.isEmpty)
    }
    @Test func whatWasNotSavedStaysTicked() async throws {
        let (b, _) = try await finished(BackupReport(results: FixtureBackup.fullPlan.items.map { result($0, failure: $0.item.title == "Projects" ? "The drive is full." : nil) }))
        #expect(b.chosen.map(\.title) == ["Projects"] && b.chosen[0].leftOut == 1)
    }
    @Test func aTestRunKeepsTheTicks() async throws {
        let (b, _) = try await finished(BackupReport(results: FixtureBackup.fullPlan.items.map { result($0) }, wasDryRun: true))
        #expect(b.choices == FixtureBackup.choices)
    }
    @Test func theCommandsBelongToTheReview() async throws {
        let s = OrbitSettings(store: MemoryDefaults()); s.backupChoices = FixtureBackup.choices
        let b = try #require(Fixtures.model(settings: s).backup); await b.load(measuresAll: false)
        await b.showCommands(); #expect(b.commands == nil && !b.canShowCommands)
        b.prepare(); await until { b.plan != nil }; await b.showCommands()
        #expect(b.commands?.contains { $0.title == "Projects" } == true && b.choices == FixtureBackup.choices); b.hideCommands(); #expect(b.commands == nil && b.plan != nil)
        // Not while the files are looked at again, and gone after the review.
        b.removeFromReview(try #require(b.plan?.items.first { $0.item.title == "Projects" })); #expect(!b.canShowCommands)
        await until { !b.isUpdating }; await b.showCommands(); #expect(b.commands?.contains { $0.title == "Projects" } == false); b.back(); #expect(b.commands == nil)
    }
    // MARK: The picker

    func model(_ change: (inout BackupChoices) -> Void = { _ in }, _ f: FixtureBackup = FixtureBackup()) async throws -> BackupModel {
        let s = OrbitSettings(store: MemoryDefaults()); s.backupChoices.folder = FixtureBackup.drive.path; change(&s.backupChoices)
        let b = try #require(Fixtures.model(settings: s, backup: f).backup); await b.load(measuresAll: true); return b
    }
    func row(_ b: BackupModel, _ title: String) throws -> BackupModel.PickRow { try #require(b.sections.flatMap(\.rows).first { $0.title == title }) }

    @Test func theScreenStartsInHome() async throws {
        let b = try await model(); await b.open("/"); #expect(!b.isAtHome && b.sections.map(\.id) == ["folder"])
        b.toggle(try row(b, "Harbor")); b.view("/Harbor"); await b.load(measuresAll: true)
        #expect(b.isAtHome && b.viewing == nil && b.chosen.map(\.id) == ["/Harbor"] && b.sections.map(\.id) == ["other", "home", "agents"])
    }
    @Test func eachFolderIsListedOnce() async throws {
        let b = try await model({ $0.showsHidden = true }), ids = b.sections.flatMap(\.rows).map(\.id)
        #expect(Set(ids).count == ids.count && b.sections.map(\.id) == ["home", "agents"] && ids.contains(home("Downloads")) && !ids.contains("downloads"))
    }
    @Test func hiddenThingsThatAreTickedStayInSight() async throws {
        let b = try await model({ $0.showsHidden = true }); b.toggle(try row(b, ".ssh")); b.setShowsHidden(false)
        #expect(b.sections.flatMap(\.rows).filter { $0.title.hasPrefix(".") }.map(\.title) == [".ssh"]); b.toggle(try row(b, ".ssh")); #expect(!b.sections.flatMap(\.rows).contains { $0.title.hasPrefix(".") })
    }
    @Test func aTickIsTakenBackWithOneClick() async throws {
        let b = try await model(); b.toggle(try row(b, "Projects")); b.togglePart(BackupModel.PartRow(id: home("Projects/Harbor"), name: "", depth: 1, isFolder: true, isOpen: false, state: .all), of: home("Projects"))
        var r = try row(b, "Projects"); #expect(r.state == .all && r.leftOut == 1 && r.inside == .choose); b.toggle(r); #expect(b.chosen.isEmpty && b.choices.excluded.isEmpty)
        b.toggle(try row(b, "Claude")); r = try row(b, "Claude"); #expect(r.state == .all); b.toggle(r); #expect(b.chosen.isEmpty)
        b.toggle(try row(b, "Projects")); b.togglePart(BackupModel.PartRow(id: home("Projects/Harbor"), name: "", depth: 1, isFolder: true, isOpen: false, state: .all), of: home("Projects"))
        b.includeAll(home("Projects")); #expect(b.choices.exclusions(under: home("Projects")).isEmpty && b.chosen.count == 1)
    }
    @Test func onlyAPartOfAFolderCanBeTicked() async throws {
        let b = try await model(); #expect(try row(b, "Projects").inside == .open); b.look(try row(b, "Projects")); await until { !b.isAtHome }
        b.toggle(try row(b, "Notes")); await b.open(home("")); await b.load(measuresAll: false)
        #expect(try row(b, "Projects").state == .some && b.sections[0].id == "other" && b.sections[0].rows.map(\.note) == ["~/Projects/Notes"])
    }
    @Test func choosingFilesTicksTheItem() async throws {
        let b = try await model(); b.look(try row(b, "Claude")); #expect(b.viewing == "claude" && b.chosen.map(\.id) == ["claude"]); #expect(try row(b, "Keychain certificates").inside == nil)
    }
    @Test func whatAnAgentCoversIsNotTickedTwice() async throws {
        let b = try await model({ $0.showsHidden = true }); b.toggle(try row(b, "Claude")); let r = try row(b, ".claude"); #expect(r.locked == "Included in Claude"); b.toggle(r); #expect(b.chosen.count == 1)
    }
    @Test func aWholeSectionAtOnce() async throws {
        let b = try await model({ $0.showsHidden = true }); func all() throws -> BackupModel.PickSection { try #require(b.sections.first { $0.id == "home" }) }
        b.toggle(try row(b, "Claude")); b.toggle(try all()); #expect(b.state(try all()) == .all && b.choices.roots.count == 12)
        b.toggle(try all()); #expect(b.state(try all()) == .none && b.chosen.map(\.id) == ["claude"]); b.clear(); #expect(b.chosen.isEmpty && b.choices.folder != nil)
    }
    @Test func theLastBackupCanBeTickedAgain() async throws {
        let (b, s) = try await finished(BackupReport(results: FixtureBackup.fullPlan.items.map { result($0) })); b.back(); await b.load(measuresAll: false)
        #expect(b.chosen.isEmpty && !b.isLast && b.lastNames == ["Claude", "Keychain certificates", "Downloads", "Projects"])
        b.toggleLast(); #expect(b.isLast && b.choices.selection == FixtureBackup.choices.selection && s.backupChoices.last == b.choices.selection); b.toggleLast(); #expect(b.chosen.isEmpty)
    }
    @Test func aTestRunIsNotTheLastBackup() async throws {
        let (b, _) = try await finished(BackupReport(results: FixtureBackup.fullPlan.items.map { result($0) }, wasDryRun: true)); #expect(b.lastNames.isEmpty && !b.canRetry)
    }
    @Test func onlyWhatFailedIsTriedAgain() async throws {
        let (b, _) = try await finished(BackupReport(results: FixtureBackup.fullPlan.items.map { result($0, failure: $0.item.title == "Projects" ? "The drive is full." : nil) }))
        #expect(b.canRetry); b.retry(); await until { b.plan != nil }; #expect(b.plan?.items.map(\.item.title) == ["Projects"])
        let (ok, _) = try await finished(BackupReport(results: FixtureBackup.fullPlan.items.map { result($0) })); #expect(!ok.canRetry)
    }
    @Test func aRunShowsEveryItem() async throws {
        let b = try await model({ $0 = FixtureBackup.choices }, FixtureBackup(delay: .milliseconds(20))); b.prepare(); await until { b.plan != nil }; #expect(b.runRows.isEmpty)
        b.password = "a"; b.passwordAgain = "a"; b.start(); await until { b.runRows.last?.state == .now(.writing) }
        #expect(b.runRows.map(\.item.id).first == "certificates" && b.runRows.dropLast().allSatisfy { $0.state == .saved })
    }
    @Test func anotherSaveFolderIsCheckedInTheReview() async throws {
        let f = FixtureBackup(), b = try await model({ $0 = FixtureBackup.choices }, f); b.prepare(); await until { b.plan != nil }
        b.setSaveFolder(URL(fileURLWithPath: "/Volumes/Other")); #expect(b.isUpdating); await until { !b.isUpdating }; #expect(f.prepared.last?.folder == "/Volumes/Other" && b.choices.recentFolders == ["/Volumes/Other"])
    }
    @Test func aDriveThatIsGoneIsNotThisMac() async throws {
        let m = Fixtures.model(); await m.lens.refreshVolumes()
        #expect(m.volume(of: "/Volumes/Backup SSD/Orbit")?.name == "Backup SSD" && m.volume(of: "/Volumes/Gone/Orbit") == nil && m.volume(of: home("Desktop"))?.url.path == "/" && m.volume(of: "/opt")?.url.path == "/")
    }
    @Test func homeIsOneListByName() async throws {
        let b = try await model(); func names() throws -> [String] { try #require(b.sections.first { $0.id == "home" }).rows.map(\.title) }
        #expect(try names() == ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Private", "Projects", "todo.txt"])
        b.setShowsHidden(true); #expect(try names().prefix(5) == [".agents", ".claude", ".codex", ".ssh", "Desktop"] && b.sections.map(\.id) == ["home", "agents"])
        await until { !b.isMeasuring }; #expect(try names().prefix(5) == [".agents", ".claude", ".codex", ".ssh", "Desktop"])
    }
    @Test func aClickOnAFolderNameOpensIt() async throws {
        let b = try await model(); b.click(try row(b, "Projects")); await until { b.folder == home("Projects") }; #expect(b.chosen.isEmpty)
        await b.open(home("")); await b.load(measuresAll: true)
        // A ticked folder shows what is saved of it. Files and tools have nothing to open, so they are ticked.
        b.toggle(try row(b, "Projects")); b.click(try row(b, "Projects")); #expect(b.viewing == home("Projects") && b.chosen.count == 1); b.view(nil)
        b.click(try row(b, "todo.txt")); b.click(try row(b, "Claude")); #expect(b.chosen.count == 3 && b.viewing == nil)
    }
    @Test func restoreListsEarlierBackups() async throws {
        let r = try #require(Fixtures.model().restore); await r.look(in: FixtureBackup.drive.path)
        #expect(r.savedRuns.map(\.items.count) == [3, 2] && r.savedFolder == FixtureBackup.drive.path); await r.look(in: nil); #expect(r.saved.isEmpty)
    }
    @Test func linksOpenRestore() { let m = Fixtures.model(); m.open(.backup, groupID: "restore"); #expect(m.section == .backup && m.backup?.isShowingRestore == true) }
}
