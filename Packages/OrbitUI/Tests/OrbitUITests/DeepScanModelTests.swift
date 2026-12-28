import OrbitCore
import OrbitUI
import Foundation
import Testing

@MainActor @Suite struct DeepScanModelTests {
    private func wait(_ done: () -> Bool) async { let end = Date().addingTimeInterval(4); while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) } }

    @Test func cleanNeedsAPreviewAndAYes() async {
        let f = FixtureDeepScan(), m = DeepScanModel(f)
        m.askToClean(); #expect(!m.isConfirmingClean); m.confirmClean(); #expect(f.started.isEmpty)
        m.previewClean(); await wait { m.report != nil }
        #expect(m.canClean); m.confirmClean(); #expect(f.started == [.preview])
        m.askToClean(); #expect(m.isConfirmingClean); #expect(f.started == [.preview])
        m.confirmClean(); #expect(m.isRunning); await wait { !m.isRunning }; #expect(f.started == [.preview, .clean])
    }
    /// An old log must not become the list that a clean is approved from.
    @Test func cleanBelongsToThePreviewJustMade() async {
        let f = FixtureDeepScan(result: FixtureDeepScan.preview), m = DeepScanModel(f); await m.loadHistory()
        m.previewClean(); await wait { m.report != nil }; #expect(m.offersClean)
        m.open(m.runs[1]); await wait { !m.offersClean }; #expect(m.canClean); #expect(!m.offersClean)
        m.askToClean(); #expect(!m.isConfirmingClean)
    }
    @Test func waitingForThePasswordIsNotCleaning() async {
        let f = FixtureDeepScan(), m = DeepScanModel(f); m.previewClean(); await wait { m.offersClean }
        f.holdsPrompt = true; m.askToClean(); m.confirmClean()
        #expect(m.isRunning); #expect(m.isWaitingForPassword); #expect(!m.isCleaning)
        #expect(m.stop()); await wait { !m.isRunning }; #expect(m.phase == .idle); #expect(!m.isWaitingForPassword)
    }
    @Test func nothingRunsWithoutAnApprovedScript() {
        for s in [DeepScriptState.none(suggestion: nil), .changed(FixtureDeepScan.url), .missing(FixtureDeepScan.url)] {
            let f = FixtureDeepScan(script: s), m = DeepScanModel(f)
            m.scan(); m.scanAsAdministrator(); m.previewClean(); m.askToClean(); m.confirmClean(); #expect(f.started.isEmpty)
        }
    }
    @Test func scanCommandFollowsTheTab() async {
        let f = FixtureDeepScan(), m = Fixtures.model(deep: f)
        m.select(.protection); m.scanCurrent(); #expect(f.started.isEmpty); #expect(m.sections[.protection]?.phase == .scanning)
        m.showDeepScan(); #expect(m.deepScan?.isShowing == true); m.scanCurrent(); #expect(f.started == [.scan])
        await wait { m.deepScan?.isRunning == false }
        m.open(.protection); #expect(m.deepScan?.isShowing == false)
    }
    @Test func smartCareNeverStartsIt() async {
        let f = FixtureDeepScan(), m = Fixtures.model(deep: f)
        m.startScan(.smartCare); await wait { m.smartCare.phase == .results }; #expect(f.started.isEmpty)
    }
    @Test func historyAndProblems() async {
        let m = DeepScanModel(FixtureDeepScan()); await m.loadHistory(); #expect(m.shownRuns.count == 6)
        m.onlyProblems = true; #expect(m.shownRuns.map(\.verdict) == [.problems, .unknown])
    }
    @Test func refusedFileSaysWhy() {
        struct No: LocalizedError { var errorDescription: String? { "Not a script" } }
        let f = FixtureDeepScan(script: .none(suggestion: nil)); f.approvalError = No()
        let m = DeepScanModel(f); m.choose(FixtureDeepScan.url); #expect(m.scriptProblem == "Not a script"); #expect(!m.script.isReady)
    }
}
