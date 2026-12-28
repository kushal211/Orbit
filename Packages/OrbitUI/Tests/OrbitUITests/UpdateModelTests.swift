import Foundation
import OrbitCore
import Testing
@testable import OrbitUI

@MainActor @Suite struct UpdateModelTests {
    private func model(_ f: FixtureUpdates = FixtureUpdates(found: FixtureUpdates.newer)) throws -> (OrbitAppModel, UpdateModel) { let m = Fixtures.model(updates: f); return (m, try #require(m.updates)) }

    @Test func looksOnceADay() async throws {
        let f = FixtureUpdates(found: nil), (m, u) = try model(f), t = Date()
        await u.checkIfDue(now: t); await u.checkIfDue(now: t + 3600); #expect(f.checks == 1 && !u.isShowing && m.toast == nil)
        await u.checkIfDue(now: t + 90_000); #expect(f.checks == 2)
        m.settings.checksForUpdates = false; await u.checkIfDue(now: t + 900_000); #expect(f.checks == 2)
        // The button works in any case, and always answers.
        await u.checkNow(); #expect(f.checks == 3 && m.toast == "Orbit 1.3.0 is the newest version." && u.status == m.toast)
    }
    @Test func laterKeepsTheHintAndSkipHidesIt() async throws {
        let (m, u) = try model(); await u.checkIfDue(); #expect(u.isShowing)
        u.later(); #expect(!u.isShowing && u.offered?.version == "1.4.0")
        u.show(); u.skip(); #expect(!u.isShowing && u.offered == nil && m.settings.skippedUpdate == "1.4.0")
        await u.checkIfDue(now: Date() + 90_000); #expect(!u.isShowing)
        await u.checkNow(); #expect(u.isShowing)
    }
    @Test func aFailedCheckIsQuietUnlessAsked() async throws {
        let f = FixtureUpdates(found: nil); f.problem = "GitHub did not give a usable answer. Try again later."
        let (m, u) = try model(f); await u.checkIfDue(); #expect(m.toast == nil && m.settings.lastUpdateCheck == nil)
        await u.checkNow(); #expect(m.toast == f.problem && u.phase == .idle)
    }
    @Test func installsAndOpensTheNewVersion() async throws {
        let (_, u) = try model(); var restarts = 0; u.restart = { restarts += 1 }
        await u.checkNow(); u.install(); #expect(u.isWorking); await until { u.phase == .installed }; #expect(restarts == 1)
        u.later(); #expect(u.isShowing)
    }
    @Test func waitsWhileOrbitIsBusy() async throws {
        let f = FixtureUpdates(found: FixtureUpdates.newer), (_, u) = try model(f); var restarts = 0; u.restart = { restarts += 1 }
        await u.checkNow(); u.busyReason = { "A backup is running." }; u.install(); #expect(u.phase == .failed("A backup is running.") && f.installs == 0)
        // Something that starts during the download stops the change as well.
        u.busyReason = { nil }; f.delay = .milliseconds(60); u.install(); u.busyReason = { "A scan is running." }
        await until { !u.isWorking }; #expect(u.phase == .failed("A scan is running.") && restarts == 0)
    }
    @Test func aDownloadCanBeStopped() async throws {
        let f = FixtureUpdates(found: FixtureUpdates.newer, delay: .seconds(5)), (_, u) = try model(f)
        await u.checkNow(); u.install(); u.cancel(); await until { u.phase == .idle }; #expect(u.isShowing)
    }
    @Test func aCopyThatCannotUpdateItselfSaysWhy() async throws {
        let f = FixtureUpdates(found: FixtureUpdates.newer); f.blocked = "Move Orbit to the Applications folder first."
        let (_, u) = try model(f); await u.checkNow(); u.install(); #expect(u.obstacle == f.blocked && u.phase == .idle && f.installs == 0)
    }
    @Test func showsTheUsefulPartOfTheNotes() {
        #expect(UpdateNotes.lines("**Install:** x\n\n## What is new\n\n- **A** b\nText") == [.heading("What is new"), .bullet("**A** b"), .text("Text")])
        #expect(UpdateNotes.lines("Only text") == [.text("Only text")] && UpdateNotes.lines("").isEmpty)
    }
}
