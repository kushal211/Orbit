import OrbitCore
import Foundation
import SweepCore
import Testing
@testable import DeepScanKit

/// Stands in for the administrator prompt: runs as the current user, and can do something while "the prompt is up".
struct FakeAdmin: Elevating {
    var atPrompt: @Sendable () throws -> Void = {}
    func runElevated(shellCommand: String) async throws -> Int32 { try atPrompt(); return try await DirectElevator().runElevated(shellCommand: shellCommand) }
}

final class Lab {
    let root: URL, script: URL, defaults: UserDefaults
    var ran: URL { root.appendingPathComponent("ran") }
    /// The folder name has a space and a quote on purpose.
    init(_ scan: String = Lab.clean, dry: String = "echo '===== STEP 1/2 — remove things ====='; echo '  ✅ none'; echo '===== STEP 2/2 — re-verify ====='; exit 0") throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("it's a lab \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        script = root.appendingPathComponent("tool.sh"); defaults = UserDefaults(suiteName: root.appendingPathComponent("settings").path)!
        try """
        #!/bin/bash
        D="$(cd "$(dirname "$0")" && pwd)"; echo "$1 $2" >> "$D/ran"
        mkdir -p "$D/log"; F="$D/log/2026-01-02-03-04-05.txt"; exec > >([ -e "$D/slow" ] && sleep 0.3; tee "$F") 2>&1
        echo "===== log started Fri Jan  2 03:04:05 IST 2026 → $F ====="
        case "$1" in
          --scan) echo "===== malware scan @ Fri Jan  2 03:04:05 IST 2026 ====="; \(scan) ;;
          --dry-run) echo "*** DRY RUN — nothing will change ***"; \(dry) ;;
          --clean) echo "===== STEP 1/1 — re-verify ====="; echo "===== malware scan @ Fri Jan  2 03:04:05 IST 2026 ====="; echo "===== [1] Agents ====="; echo "  ✅ none"; echo "===== ✅ CLEAN — nothing detected. ====="; exit 0 ;;
        esac
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    static let clean = "echo '===== [1] Agents ====='; echo '  ✅ none'; echo '===== ✅ CLEAN — nothing detected. ====='; exit 0"

    func service(admin: any Elevating = FakeAdmin(), dryRun: Bool = false, access: Bool = true) -> DeepScanService {
        DeepScanService(defaults: defaults, workDirectory: root.appendingPathComponent("work"), lockFile: root.appendingPathComponent("lock"), home: root, user: DirectElevator(), administrator: admin, isDryRun: dryRun, hasAccess: { access })
    }
    func approved(admin: any Elevating = FakeAdmin(), dryRun: Bool = false) throws -> DeepScanService { let s = service(admin: admin, dryRun: dryRun); try s.approve(script); return s }
    func edit() throws { let h = try FileHandle(forWritingTo: script); try h.seekToEnd(); try h.write(contentsOf: Data("\n# edited\n".utf8)); try h.close() }
    var runs: [String] { ((try? String(contentsOf: ran, encoding: .utf8)) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) } }
}
func end(_ s: AsyncStream<DeepEvent>) async -> DeepEvent? { var l: DeepEvent?; for await e in s { l = e }; return l }
func verdict(_ e: DeepEvent?) -> DeepVerdict? { if case .finished(let r)? = e { r.verdict } else { nil } }
func isFailure(_ e: DeepEvent?) -> Bool { if case .failed? = e { true } else { false } }

@Suite struct ApprovalTests {
    @Test func approvesAndNoticesEveryChange() throws {
        let l = try Lab(), s = l.service()
        #expect(s.state() == .none(suggestion: nil))
        try s.approve(l.script); #expect(s.state().isReady); #expect(l.runs.isEmpty)
        try l.edit(); #expect(s.state() == .changed(l.script))
        try s.approve(l.script); #expect(s.state().isReady)
        let g = ScriptApproval.guardURL(for: l.script)
        try FileManager.default.createDirectory(at: g.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: g); #expect(s.state() == .changed(l.script))
        try s.approve(l.script); #expect(s.state().isReady)
        try Data("b".utf8).write(to: g); #expect(s.state() == .changed(l.script))
        try FileManager.default.removeItem(at: l.script); #expect(s.state() == .missing(l.script))
        s.forget(); #expect(s.state() == .none(suggestion: nil))
    }
    @Test func refusesOtherFiles() throws {
        let l = try Lab(), s = l.service(), other = l.root.appendingPathComponent("other.sh")
        try "echo --scan".write(to: other, atomically: true, encoding: .utf8)
        #expect(throws: ApprovalError.wrongKind) { try s.approve(other) }
        #expect(throws: ApprovalError.unreadable) { try s.approve(l.root) }
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: l.script.path)
        #expect(throws: ApprovalError.writableByOthers) { try s.approve(l.script) }
    }
    @Test func suggestsTheUsualPlace() throws {
        let l = try Lab(), u = l.root.appendingPathComponent("scripts/scan-me/scan-and-clean-malware.sh")
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: l.script, to: u)
        #expect(l.service().state() == .none(suggestion: u))
    }
}

@Suite struct RunTests {
    @Test func cleanScanIsRecorded() async throws {
        let l = try Lab(), s = try l.approved()
        guard case .finished(let r)? = await end(s.run(.scan)) else { Issue.record("no report"); return }
        #expect(r.verdict == .clean); #expect(r.groups.map(\.id) == ["persistence"]); #expect(r.logURL?.lastPathComponent == "2026-01-02-03-04-05.txt")
        #expect(s.last?.verdict == .clean); #expect(l.runs == ["--scan"])
        #expect(await s.history().map(\.verdict) == [.clean])
    }
    @Test(arguments: [
        ("echo '===== [1] A ====='; echo '  ⏭  needs root'; echo '===== ✅ CLEAN — nothing detected. ====='; exit 0", DeepVerdict.incomplete),
        ("echo '===== [1] A ====='; echo '  ❌ bad'; echo '===== ❌ NOT CLEAN — see above. ====='; exit 1", .problems),
        ("echo '===== [1] A ====='; echo '  ✅ none'; exit 0", .unknown),
        ("echo '===== [1] A ====='; echo '===== ✅ CLEAN — nothing detected. ====='; exit 3", .unknown),
        ("echo '===== [1] A ====='; echo '  ❌ bad'; echo '===== ✅ CLEAN — nothing detected. ====='; exit 0", .unknown),
        ("echo '===== [1] A ====='; kill -9 $$", .unknown),
    ]) func verdicts(_ body: String, _ v: DeepVerdict) async throws {
        let l = try Lab(body), s = try l.approved()
        #expect(verdict(await end(s.run(.scan))) == v)
    }
    @Test func passesTheFolder() async throws {
        let l = try Lab(), s = try l.approved(), f = l.root.appendingPathComponent("my code"); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        s.setScope(f); _ = await end(s.run(.scan)); #expect(l.runs == ["--scan \(f.path)"])
        try FileManager.default.removeItem(at: f); #expect(isFailure(await end(s.run(.scan)))); #expect(l.runs.count == 1)
    }
    @Test func neverStartsAnUnapprovedScript() async throws {
        let l = try Lab(); #expect(isFailure(await end(l.service().run(.scan))))
        let s = try l.approved(); try l.edit()
        for m in DeepMode.allCases { #expect(isFailure(await end(s.run(m)))) }
        #expect(l.runs.isEmpty)
    }
    @Test func anEditDuringThePasswordPromptIsCaught() async throws {
        let l = try Lab(), s = try l.approved(admin: FakeAdmin { try l.edit() })
        #expect(await end(s.run(.adminScan)) == .failed(DeepScanService.changedMessage)); #expect(l.runs.isEmpty)
    }
    @Test func aGuardAddedDuringThePromptIsCaught() async throws {
        let l = try Lab(), g = ScriptApproval.guardURL(for: l.script)
        let s = try l.approved(admin: FakeAdmin { try FileManager.default.createDirectory(at: g.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("x".utf8).write(to: g) })
        #expect(await end(s.run(.adminScan)) == .failed(DeepScanService.changedMessage)); #expect(l.runs.isEmpty)
    }
    @Test func dismissedPrompt() async throws {
        let l = try Lab(), s = try l.approved(admin: FakeAdmin { throw ElevationError.cancelled })
        #expect(await end(s.run(.adminScan)) == .cancelled); #expect(l.runs.isEmpty); #expect(!s.isBusy)
    }
    @Test func stopEndsAScan() async throws {
        let l = try Lab("echo '===== [1] A ====='; sleep 30; echo '===== ✅ CLEAN — nothing detected. ====='"), s = try l.approved(), began = Date()
        var last: DeepEvent?
        for await e in s.run(.scan) { last = e; if case .progress = e { s.stop() } }
        #expect(verdict(last) == .stopped); #expect(Date().timeIntervalSince(began) < 15); #expect(s.last == nil); #expect(!s.isBusy)
    }
    @Test func oneRunAtATime() async throws {
        let l = try Lab("echo '===== [1] A ====='; sleep 30"), a = try l.approved(), b = l.service()
        for await e in a.run(.scan) { if case .progress = e { #expect(await end(b.run(.scan)) == .failed(DeepScanService.busyMessage)); a.stop() } }
        #expect(l.runs.count == 1)
    }
}

/// A prompt that stays up until it is taken away.
struct WaitingAdmin: Elevating {
    var presentsPrompt: Bool { true }
    func runElevated(shellCommand: String) async throws -> Int32 { try await Task.sleep(for: .seconds(20)); return try await DirectElevator().runElevated(shellCommand: shellCommand) }
}

@Suite struct ReviewTests {
    @Test func stopTakesTheCleanPromptAwayAndKeepsThePreview() async throws {
        let l = try Lab(), s = try l.approved(admin: WaitingAdmin())
        _ = await end(s.run(.preview))
        let events = s.run(.clean); try await Task.sleep(for: .milliseconds(200))
        #expect(s.stop()); #expect(await end(events) == .cancelled)
        #expect(l.runs == ["--dry-run"]); #expect(s.canClean); #expect(!s.isBusy)
    }
    @Test func aCleanThatBeganGoesOn() async throws {
        let l = try Lab(), s = try l.approved(); _ = await end(s.run(.preview))
        try Data().write(to: l.root.appendingPathComponent("slow"))
        var last: DeepEvent?
        for await e in s.run(.clean) { last = e; if case .started = e { #expect(!s.stop()) } }
        #expect(verdict(last) == .clean)
    }
    /// The script can outlive the app that started it.
    @Test func lockFollowsTheScript() async throws {
        let l = try Lab(), file = l.root.appendingPathComponent("lock"), p = Process()
        var lock = RunLock(file); let token = try #require(lock?.token)
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", ": '\(token)'; sleep 20; :"]; try p.run()
        lock = nil
        #expect(RunLock.isTaken(file)); #expect(RunLock(file) == nil)
        p.terminate(); p.waitUntilExit()
        #expect(!RunLock.isTaken(file)); #expect(RunLock(file) != nil)
    }
    @Test func aScanEndsWhenItsAppHasGone() throws {
        let l = try Lab("for i in $(seq 100); do echo tick >> \"$D/ticks\"; sleep 0.1; done"), app = Process(), sh = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sleep"); app.arguments = ["30"]; try app.run()
        let out = l.root.appendingPathComponent("o.out"); try Data().write(to: out)
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", ScriptRunner.shellCommand(script: l.script, mode: .scan, scope: nil, output: out, stopFile: l.root.appendingPathComponent("o.stop"), owner: app.processIdentifier)]
        let began = Date(); try sh.run(); app.terminate(); app.waitUntilExit(); sh.waitUntilExit()
        #expect(Date().timeIntervalSince(began) < 8)
    }
    @Test func missingAccessIsNeverClean() async throws {
        let l = try Lab(), s = l.service(access: false); try s.approve(l.script)
        guard case .finished(let r)? = await end(s.run(.scan)) else { Issue.record("no report"); return }
        #expect(r.verdict == .incomplete); #expect(r.lackedAccess); #expect(s.last?.verdict == .incomplete)
        #expect(DeepScheduler.message(r)?.body.contains("Full Disk Access is off") == true)
    }
    @Test func warningsAreAnnounced() async throws {
        let l = try Lab("echo '===== [1] A ====='; echo '  ⚠️  look at this'; echo '===== ✅ CLEAN — nothing detected. ====='; exit 0"), s = try l.approved()
        guard case .finished(let r)? = await end(s.run(.scan)) else { Issue.record("no report"); return }
        #expect(r.verdict == .clean); #expect(DeepScheduler.message(r)?.body == "1 warning to look at. All checks ran."); #expect(s.last?.summary == "nothing detected, 1 warning")
        #expect(await s.history().first?.warnings == 1)
    }
    @Test func problemsStayUntilTheSamePlacesAreChecked() {
        let d = Date(), wide = DeepLast(date: d, verdict: .problems, problems: 4), narrow = DeepLast(date: d, verdict: .problems, problems: 1, scope: "/a/b")
        #expect(!wide.isSettled(by: DeepLast(date: d, verdict: .unknown, problems: 0)))
        #expect(!wide.isSettled(by: DeepLast(date: d, verdict: .clean, problems: 0, scope: "/a")))
        #expect(wide.isSettled(by: DeepLast(date: d, verdict: .clean, problems: 0)))
        #expect(narrow.isSettled(by: DeepLast(date: d, verdict: .clean, problems: 0, scope: "/a"))); #expect(!narrow.isSettled(by: DeepLast(date: d, verdict: .clean, problems: 0, scope: "/a/bc")))
    }
    @Test func removingTheScriptForgetsItsResult() async throws {
        let l = try Lab(), s = try l.approved(); _ = await end(s.run(.scan)); #expect(s.last != nil); s.forget(); #expect(s.last == nil)
    }
    @Test func logsAreOrderedByTheirOwnTimeZone() async throws {
        let l = try Lab(), s = try l.approved(), logs = l.root.appendingPathComponent("log"); try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        func log(_ name: String, _ first: String, _ rest: String) throws { try "===== log started \(first) → x =====\n===== malware scan @ x =====\n===== [1] A =====\n\(rest)\n".write(to: logs.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try log("2026-06-10-11-30-00.txt", "Wed Jun 10 11:30:00 UTC 2026", "  ✅ none\n===== ✅ CLEAN — nothing detected. =====")
        try log("2026-06-10-08-00-00.txt", "Wed Jun 10 08:00:00 PDT 2026", "  ❌ bad\n===== ❌ NOT CLEAN — see =====")
        #expect(await s.history().map(\.verdict) == [.problems, .clean]); #expect(s.last?.verdict == .problems)
    }
}

@Suite struct CleanTests {
    @Test func needsAFinishedPreview() async throws {
        let l = try Lab(), s = try l.approved()
        #expect(!s.canClean); #expect(isFailure(await end(s.run(.clean))))
        #expect(verdict(await end(s.run(.preview))) == .preview); #expect(s.canClean); #expect(s.last == nil)
        #expect(verdict(await end(s.run(.clean))) == .clean); #expect(!s.canClean)
        #expect(l.runs == ["--dry-run", "--clean"])
    }
    /// The script's output passes through tee, which can still be writing when the script has ended.
    @Test(arguments: [DeepMode.scan, .clean]) func waitsForTheLastLines(_ m: DeepMode) async throws {
        let l = try Lab(), s = try l.approved()
        _ = await end(s.run(.preview))
        try Data().write(to: l.root.appendingPathComponent("slow"))
        #expect(verdict(await end(s.run(m))) == .clean)
    }
    @Test func aBrokenPreviewDoesNotCount() async throws {
        let l = try Lab(dry: "echo '===== STEP 1/2 — remove things ====='; exit 1"), s = try l.approved()
        #expect(verdict(await end(s.run(.preview))) == .unknown); #expect(!s.canClean)
    }
    @Test func changesCancelThePreview() async throws {
        let l = try Lab(), s = try l.approved()
        _ = await end(s.run(.preview)); s.setScope(l.root); #expect(!s.canClean)
        _ = await end(s.run(.preview)); #expect(s.canClean); try l.edit(); #expect(!s.canClean)
        try s.approve(l.script); #expect(!s.canClean); #expect(isFailure(await end(s.run(.clean)))); #expect(!l.runs.contains { $0.hasPrefix("--clean") })
    }
    @Test func refusedInATestRunAndWithoutRights() async throws {
        let l = try Lab(), s = try l.approved(dryRun: true)
        _ = await end(s.run(.preview)); #expect(!s.canClean); #expect(isFailure(await end(s.run(.clean))))
        let u = try l.approved(admin: DirectElevator())
        _ = await end(u.run(.preview)); #expect(u.canClean); #expect(isFailure(await end(u.run(.clean))))
        #expect(!l.runs.contains { $0.hasPrefix("--clean") })
    }
}

@MainActor @Suite struct ScheduleTests {
    final class Box { var now = Date(timeIntervalSince1970: 1_800_000_000), notes: [String] = [] }
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    @Test func dueTimes() {
        let c = utc, start = c.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 9))!, daily = DeepSchedule(frequency: .daily, hour: 11, minute: 30)
        #expect(!DeepScheduler.isDue(DeepSchedule(), since: .distantPast, now: start, calendar: c))
        #expect(!DeepScheduler.isDue(daily, since: start, now: start.addingTimeInterval(2.4 * 3600), calendar: c))
        #expect(DeepScheduler.isDue(daily, since: start, now: start.addingTimeInterval(2.5 * 3600), calendar: c))
        #expect(!DeepScheduler.isDue(DeepSchedule(frequency: .weekly, hour: 8, minute: 0, weekday: 1), since: start, now: start.addingTimeInterval(6 * 86400), calendar: c))
        #expect(DeepScheduler.isDue(DeepSchedule(frequency: .weekly, hour: 8, minute: 0, weekday: 1), since: start, now: start.addingTimeInterval(7 * 86400), calendar: c))
    }
    @Test func missedDaysRunOnce() async throws {
        let l = try Lab(), s = try l.approved(), b = Box(), d = DeepScheduler(service: s, now: { b.now }) { t, _ in b.notes.append(t) }
        s.setSchedule(DeepSchedule(frequency: .daily)); l.defaults.set(b.now, forKey: DeepScanService.scheduleSinceKey)
        await d.tick(); #expect(l.runs.isEmpty)
        b.now += 3 * 86400
        await d.tick(); await d.tick(); #expect(l.runs == ["--scan"]); #expect(b.notes == ["Deep scan: nothing detected"])
    }
    @Test func changedScriptIsSkippedOnce() async throws {
        let l = try Lab(), s = try l.approved(), b = Box(), d = DeepScheduler(service: s, now: { b.now }) { t, _ in b.notes.append(t) }
        s.setSchedule(DeepSchedule(frequency: .hourly)); l.defaults.set(b.now, forKey: DeepScanService.scheduleSinceKey)
        try l.edit(); b.now += 7200
        await d.tick(); await d.tick(); #expect(l.runs.isEmpty); #expect(b.notes == ["Scheduled deep scan skipped"])
    }
    @Test func aClockSetBackDoesNotStopTheSchedule() async throws {
        let l = try Lab(), s = try l.approved(), b = Box(), d = DeepScheduler(service: s, now: { b.now }) { _, _ in }
        s.setSchedule(DeepSchedule(frequency: .hourly)); l.defaults.set(b.now + 30 * 86400, forKey: DeepScanService.scheduleSinceKey)
        await d.tick(); #expect(l.runs.isEmpty); b.now += 3601; await d.tick(); #expect(l.runs == ["--scan"])
    }
    @Test func waitsForAnotherRun() async throws {
        let l = try Lab(), s = try l.approved(), b = Box(), d = DeepScheduler(service: s, now: { b.now }) { t, _ in b.notes.append(t) }
        s.setSchedule(DeepSchedule(frequency: .hourly)); l.defaults.set(b.now, forKey: DeepScanService.scheduleSinceKey); b.now += 7200
        let lock = try #require(RunLock(l.root.appendingPathComponent("lock")))
        await d.tick(); #expect(l.runs.isEmpty); #expect(b.notes.isEmpty)
        lock.unlock(); await d.tick(); #expect(l.runs == ["--scan"])
    }
}
