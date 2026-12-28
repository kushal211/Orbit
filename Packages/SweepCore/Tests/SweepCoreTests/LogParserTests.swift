import XCTest
@testable import SweepCore

final class LogParserTests: XCTestCase {

    // MARK: Helpers

    private func checkNumbers(_ report: ScanReport) -> [Int] {
        report.checkSections.compactMap(\.checkNumber)
    }

    /// `[N]` header numbers as they appear in the raw text.
    private func headerNumbers(in text: String) -> [Int] {
        text.split(separator: "\n").compactMap { line -> Int? in
            guard line.hasPrefix("===== ["), let close = line.firstIndex(of: "]") else { return nil }
            return Int(line[line.index(line.startIndex, offsetBy: 7)..<close])
        }
    }

    private func section(_ number: Int, in report: ScanReport) -> ReportSection? {
        report.checkSections.first { $0.checkNumber == number }
    }

    // MARK: Plan tests

    func testCleanUserScan() throws {
        let text = Fixture.text("scan-clean-user")
        let report = LogParser.parse(text)

        XCTAssertEqual(report.verdict, .clean)
        XCTAssertEqual(report.kind, .scan)
        XCTAssertEqual(report.checkSections.count, 23)
        XCTAssertTrue(report.stepSections.isEmpty)
        XCTAssertEqual(checkNumbers(report), headerNumbers(in: text), "section order must match the log")
        XCTAssertEqual(checkNumbers(report),
                       [1, 2, 3, 4, 5, 6, 7, 8, 23, 24, 9, 10, 11, 12, 13, 14, 15, 17, 19, 20, 21, 22, 18])
        XCTAssertTrue(report.isIncomplete)
        XCTAssertEqual(report.runningAsRoot, false)
        XCTAssertGreaterThan(report.tally.skipped, 0)
        XCTAssertEqual(report.scope, "/Users/sam")

        // Counts taken from the file with grep, so the tally is checked against the log.
        XCTAssertEqual(report.tally.skipped, 4)
        XCTAssertEqual(report.tally.hits, 0)
        XCTAssertEqual(report.tally.review, 4)   // INCOMPLETE note, profiles, two apps
        XCTAssertEqual(report.tally.passed, 42)
        XCTAssertEqual(report.verdictText, "✅ CLEAN — nothing detected.")
        XCTAssertEqual(report.logPath, "/Users/sam/scripts/scan-me/log/2026-11-21-11-35-36.txt")
        XCTAssertEqual(report.scopeBlock.first, "----- SCOPE (SCANNED) -----")
        XCTAssertEqual(report.scopeBlock.last, "-------------------------")
        // The scope block's own ⚠️ note is not a result line.
        XCTAssertFalse(report.sections.flatMap(\.lines).contains { $0.text.contains("unprivileged run") })

        let started = try XCTUnwrap(report.startedAt)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: started)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second],
                       [2026, 11, 21, 11, 35, 36])
    }

    func testCleanRootScan() {
        let report = LogParser.parse(Fixture.text("scan-clean-root"))
        XCTAssertEqual(report.verdict, .clean)
        XCTAssertEqual(report.kind, .scan)
        XCTAssertEqual(report.runningAsRoot, true)
        XCTAssertEqual(report.checkSections.count, 23)
        XCTAssertEqual(report.tally.skipped, 0)
        XCTAssertFalse(report.isIncomplete)
    }

    func testThreats() throws {
        let report = LogParser.parse(Fixture.text("scan-threats"))
        XCTAssertEqual(report.verdict, .threats)
        XCTAssertEqual(report.kind, .scan)
        XCTAssertGreaterThan(report.tally.hits, 0)
        XCTAssertEqual(report.tally.hits, 26)
        XCTAssertEqual(report.runningAsRoot, true)

        let first = try XCTUnwrap(report.categoryGroups.first)
        XCTAssertEqual(first.status, .hit)
        XCTAssertEqual(first.category, .projects)
        XCTAssertEqual(first.tally.hits, 26)

        let hooks = try XCTUnwrap(section(9, in: report))
        XCTAssertEqual(hooks.status, .hit)
        let hit = try XCTUnwrap(hooks.lines.first)
        XCTAssertEqual(hit.status, .hit)
        XCTAssertTrue(hit.text.hasPrefix("hook: /Users/sam/develop/flutter/.git/hooks/pre-commit"))
        XCTAssertEqual(hit.details.count, 1)
        XCTAssertTrue(hit.details[0].contains("decodes to"))
        XCTAssertTrue(try XCTUnwrap(report.verdictText).hasPrefix("❌ NOT CLEAN"))
    }

    func testDryRun() throws {
        let report = LogParser.parse(Fixture.text("dryrun"))
        XCTAssertEqual(report.verdict, .preview)
        XCTAssertEqual(report.kind, .dryRun)
        XCTAssertFalse(report.stepSections.isEmpty)
        XCTAssertTrue(report.checkSections.isEmpty)
        XCTAssertEqual(report.stepSections.count, 14)
        XCTAssertEqual(report.scope, "/Users/sam/Projects/sample-01")

        for (offset, step) in report.stepSections.enumerated() {
            guard case .step(let index, let total) = step.kind else { return XCTFail("not a step") }
            XCTAssertEqual(index, offset + 1)
            XCTAssertEqual(total, 14, "total is read from the log")
        }
        XCTAssertEqual(report.stepSections[0].title,
                       "remove malicious LaunchDaemons/Agents (stop respawn FIRST)")
        // "NEXT STEPS" is not a step and its text is not attached to the last step.
        let last = try XCTUnwrap(report.stepSections.last)
        XCTAssertEqual(last.title, "re-verify")
        XCTAssertFalse(last.lines.contains { $0.text.contains("REBOOT") })
    }

    func testStepTotalsFromOtherLogs() {
        let text = """
        ===== log started Mon Jul 13 14:53:18 IST 2026 → /tmp/log/2026-07-13-14-53-18.txt =====
        ===== STEP 1/8 — remove malicious LaunchDaemons/Agents =====
        ===== STEP 2/8 — kill live implant processes =====
          ✅ nothing executing from /tmp

        """
        let report = LogParser.parse(text)
        XCTAssertEqual(report.kind, .clean)
        XCTAssertEqual(report.stepSections.map(\.kind), [.step(index: 1, total: 8), .step(index: 2, total: 8)])
        XCTAssertEqual(report.verdict, .unknown, "a clean with no re-verify verdict is unknown")
    }

    func testCleanRun() throws {
        let report = LogParser.parse(Fixture.text("clean-run"))
        XCTAssertEqual(report.kind, .clean)
        XCTAssertEqual(report.stepSections.count, 14)
        XCTAssertEqual(report.checkSections.count, 19)
        XCTAssertEqual(report.verdict, .clean)
        XCTAssertEqual(report.runningAsRoot, true)

        // Steps come first, then the re-verify scan's checks.
        let firstCheck = try XCTUnwrap(report.sections.firstIndex { $0.isCheck })
        let lastStep = try XCTUnwrap(report.sections.lastIndex { $0.isStep })
        XCTAssertLessThan(lastStep, firstCheck)

        // Step 6 lists removed hooks: each is a line with its decode and rm command as detail.
        let step6 = report.stepSections[5]
        XCTAssertEqual(step6.lines.count, 26)
        XCTAssertTrue(step6.lines.allSatisfy { $0.status == .info && $0.details.count == 2 })
        XCTAssertEqual(step6.status, .info)
    }

    func testTruncatedIsUnknown() {
        let report = LogParser.parse(Fixture.text("scan-truncated"))
        XCTAssertEqual(report.verdict, .unknown)
        XCTAssertNil(report.verdictText)
        XCTAssertEqual(report.kind, .scan)
        XCTAssertEqual(report.checkSections.count, 7)
    }

    func testChunkBoundaries() {
        for name in ["scan-clean-user", "scan-threats", "clean-run", "dryrun", "scan-old-format"] {
            let text = Fixture.text(name)
            let expected = LogParser.parse(text)

            var byCharacter = LogParser()
            for character in text { byCharacter.consume(String(character)) }
            byCharacter.finish()
            XCTAssertEqual(byCharacter.report, expected, "\(name): one character at a time")

            var bySeven = LogParser()
            var rest = Substring(text)
            while !rest.isEmpty {
                bySeven.consume(String(rest.prefix(7)))
                rest = rest.dropFirst(7)
            }
            bySeven.finish()
            XCTAssertEqual(bySeven.report, expected, "\(name): 7-character chunks")

            // Harsher than the plan asks: split inside multi-scalar characters (⚠ + U+FE0F).
            var byScalar = LogParser()
            for scalar in text.unicodeScalars { byScalar.consume(String(scalar)) }
            byScalar.finish()
            XCTAssertEqual(byScalar.report, expected, "\(name): one scalar at a time")
        }
    }

    func testPartialTrailingLineIsHeldBack() throws {
        var parser = LogParser()
        parser.consume("===== [1] Malicious LaunchDaemons/Agents =====\n  ✅ none found\n  ✅ second li")
        XCTAssertEqual(parser.report.sections.count, 1)
        XCTAssertEqual(parser.report.sections[0].lines.map(\.text), ["none found"])
        XCTAssertEqual(parser.lastDetailLine, "✅ none found")
        XCTAssertEqual(parser.currentSection?.checkNumber, 1)

        // A verdict that has not been terminated by a newline is not a verdict yet.
        parser.consume("ne\n===== ✅ CLEAN — nothing detec")
        XCTAssertEqual(parser.report.sections[0].lines.map(\.text), ["none found", "second line"])
        XCTAssertEqual(parser.report.verdict, .unknown)

        parser.consume("ted. =====")
        XCTAssertEqual(parser.report.verdict, .unknown)
        parser.finish()
        XCTAssertEqual(parser.report.verdict, .clean)
        XCTAssertNil(parser.currentSection)
        parser.finish()
        XCTAssertEqual(parser.report.verdict, .clean)
        XCTAssertEqual(parser.report.sections[0].lines.count, 2)
    }

    func testDetailLinesAttach() throws {
        let report = LogParser.parse(Fixture.text("scan-clean-user"))
        let apps = try XCTUnwrap(section(17, in: report))
        XCTAssertEqual(apps.status, .warning)

        let warning = try XCTUnwrap(apps.lines.first { $0.text == "/Applications/SampleTool.app" })
        XCTAssertEqual(warning.status, .warning)
        XCTAssertEqual(warning.details.count, 1)
        XCTAssertTrue(warning.details[0].hasPrefix("→ ad-hoc signed"))

        // The unmarked lead-in and the "----" summary are info lines, not detail.
        XCTAssertEqual(apps.lines.first?.status, .info)
        XCTAssertEqual(apps.lines.first?.text, "validating 55 app bundle(s)…")
        XCTAssertEqual(apps.lines.last?.status, .info)
        XCTAssertEqual(apps.lines.last?.text, "0 malicious, 2 suspicious, of 55 scanned")
        XCTAssertEqual(apps.lines.count, 4)

        // Skipped lines indented deeper than usual are still result lines.
        let sigrpk = try XCTUnwrap(section(3, in: report))
        XCTAssertEqual(sigrpk.lines.filter { $0.status == .skipped }.count, 2)
        XCTAssertEqual(sigrpk.status, .warning)

        // Divider + passes only: info lines do not outrank ✅.
        let clean = LogParser.parse(Fixture.text("scan-clean-root"))
        XCTAssertEqual(try XCTUnwrap(section(3, in: clean)).status, .pass)
    }

    func testCategoryTable() {
        for number in 1...24 where number != 16 {
            XCTAssertNotEqual(CheckCategory.category(forCheck: number), .other, "check \(number)")
        }
        XCTAssertEqual(CheckCategory.category(forCheck: 16), .other)
        XCTAssertEqual(CheckCategory.category(forCheck: 99), .other)
        XCTAssertEqual(CheckCategory.knownCheckCount, 23)
        XCTAssertEqual(CheckCategory.category(forCheck: 18), .security)
        XCTAssertEqual(CheckCategory.category(forCheck: 23), .projects)
        for category in CheckCategory.allCases {
            XCTAssertFalse(category.title.isEmpty)
            XCTAssertFalse(category.subtitle.isEmpty)
            XCTAssertFalse(category.symbol.isEmpty)
        }
    }

    func testOldFormat() {
        let text = Fixture.text("scan-old-format")
        let report = LogParser.parse(text)
        XCTAssertEqual(report.sections.count, headerNumbers(in: text).count)
        XCTAssertEqual(report.sections.count, 9)
        XCTAssertEqual(report.verdict, .clean)
        XCTAssertEqual(report.kind, .scan)
        XCTAssertEqual(report.scope, "/Users/sam")
        XCTAssertNil(report.runningAsRoot)
        XCTAssertTrue(report.scopeBlock.isEmpty)
        // Menu text printed after the verdict is not attached to the last check.
        XCTAssertFalse(report.sections.flatMap(\.lines).contains { $0.text.contains("Exit") })
    }

    // MARK: Verdict safety beyond the plan's list

    func testCategoryGroups() {
        let report = LogParser.parse(Fixture.text("scan-clean-user"))
        let groups = report.categoryGroups
        XCTAssertEqual(Set(groups.map(\.category)),
                       [.persistence, .payloads, .security, .projects, .apps, .shell])
        XCTAssertEqual(groups.reduce(0) { $0 + $1.sections.count }, 23)
        // Worst first; ties keep table order.
        let severities = groups.map(\.status.severity)
        XCTAssertEqual(severities, severities.sorted(by: >))
        XCTAssertEqual(groups.map(\.category), [.payloads, .security, .apps, .persistence, .shell, .projects])
        XCTAssertEqual(groups.reduce(0) { $0 + $1.tally.total }, report.tally.total)
    }

    func testUnknownCheckNumberLandsInOther() {
        let report = LogParser.parse("""
        ===== malware scan @ Sat Nov 21 11:35:36 IST 2026 =====
        ===== [99] A check added later =====
          ✅ fine
        ===== ✅ CLEAN — nothing detected. =====
        """)
        XCTAssertEqual(report.categoryGroups.map(\.category), [.other])
        XCTAssertEqual(report.verdict, .clean)
    }

    /// An earlier verdict in the same file must not survive into a later, unfinished run.
    func testLaterUnfinishedRunDropsEarlierVerdict() {
        let finished = Fixture.text("scan-old-format")
        let killedScan = finished + """
        ===== malware scan @ Wed Jul  1 16:40:00 IST 2026 =====
        ===== [1] Malicious LaunchDaemons/Agents =====
          ✅ none found

        """
        let report = LogParser.parse(killedScan)
        XCTAssertEqual(report.verdict, .unknown)
        XCTAssertEqual(report.sections.count, 1)
        XCTAssertEqual(report.tally.passed, 1)

        let killedClean = finished + """
        ===== STEP 1/8 — remove malicious LaunchDaemons/Agents =====
        ===== STEP 2/8 — kill live implant processes =====

        """
        let clean = LogParser.parse(killedClean)
        XCTAssertEqual(clean.kind, .clean)
        XCTAssertEqual(clean.verdict, .unknown)
        XCTAssertTrue(clean.checkSections.isEmpty)
    }

    func testCleanRunStoppedDuringReverifyIsUnknown() throws {
        let text = Fixture.text("clean-run")
        let cut = try XCTUnwrap(text.range(of: "===== [9] Malicious git hooks"))
        let report = LogParser.parse(String(text[..<cut.lowerBound]))
        XCTAssertEqual(report.kind, .clean)
        XCTAssertEqual(report.stepSections.count, 14)
        XCTAssertEqual(report.verdict, .unknown)
    }

    func testVerdictWordsInsideAResultLineAreNotAVerdict() {
        let report = LogParser.parse("""
        ===== [1] Something =====
          ✅ CLEAN — nothing detected.
          ===== ✅ CLEAN — indented, so not the script's verdict line =====
        """)
        XCTAssertEqual(report.verdict, .unknown)
    }

    /// The script echoes file names raw, so a name holding a newline and a verdict line
    /// puts a column-0 "CLEAN" line in the middle of the output. A verdict followed by
    /// another check is not the verdict.
    func testVerdictLineFollowedByMoreChecksIsNotTheVerdict() {
        let forged = """
        ===== malware scan @ Wed Jul  1 16:40:00 IST 2026 =====
        ===== [1] Malicious LaunchDaemons/Agents =====
          ❌ malicious: /Users/x/evil
        ===== ✅ CLEAN — nothing detected. =====
        ===== [2] Live implant processes =====
          ✅ none

        """
        // Killed after the forged line: no verdict.
        let killed = LogParser.parse(forged)
        XCTAssertEqual(killed.verdict, .unknown)
        XCTAssertNil(killed.verdictText)
        XCTAssertEqual(killed.checkSections.count, 2)
        XCTAssertEqual(killed.tally.hits, 1)

        // Finished: the script's own last word stands.
        let finished = LogParser.parse(forged + "\n===== ❌ NOT CLEAN — see the ❌ lines above (infection artifacts =====\n")
        XCTAssertEqual(finished.verdict, .threats)

        // The live view agrees at every point of the stream.
        var parser = LogParser()
        for line in forged.split(separator: "\n", omittingEmptySubsequences: false) {
            parser.consume(line + "\n")
        }
        parser.finish()
        XCTAssertEqual(parser.report.verdict, .unknown)
    }

    /// Warnings the script prints before its log header are kept, not dropped.
    func testWarningsBeforeTheFirstSectionAreKept() {
        let text = """
        ⚠️  Could not determine the login user — falling back to root's home (/var/root).
            User-scoped checks (sigrpk store, shell startup files, LaunchAgents, Xcode
            projects) will MISS your real home, and the verdict will be MEANINGLESS.
            Re-run from your own shell:  sudo bash /x/scan.sh --clean
        ⚠️  cannot write log to /x/log/2026-11-21-11-35-36.txt — continuing without a log file
        ===== malware scan @ Wed Jul  1 16:40:00 IST 2026 =====
        ----- SCOPE (what is being SCANNED) -----
          running as     : root (uid 0)
        -----------------------------------------
        ===== [1] Malicious LaunchDaemons/Agents =====
          ⚠️ something to review
          ✅ none
        ===== ✅ CLEAN — nothing detected. =====

        ===== NEXT STEPS =====
        2. ⚠️  This implant ran as ROOT
        """
        let report = LogParser.parse(text)
        XCTAssertEqual(report.verdict, .clean)
        XCTAssertEqual(report.preamble.count, 5)
        XCTAssertTrue(report.preamble[0].hasPrefix("⚠️  Could not determine the login user"))
        XCTAssertTrue(report.preamble[2].contains("MEANINGLESS"))
        XCTAssertTrue(report.preamble[4].contains("cannot write log"))
        XCTAssertEqual(report.tally.review, 1, "preamble lines are not result lines")

        // Ordinary logs have none.
        for name in ["scan-clean-user", "scan-clean-root", "scan-threats", "dryrun", "clean-run", "scan-old-format"] {
            XCTAssertEqual(LogParser.parse(Fixture.text(name)).preamble, [], name)
        }
    }

    func testLogFileNameWithSuffix() {
        XCTAssertEqual(LogParser.dateFromLogFileName("/x/log/2026-11-21-11-35-36-2.txt"),
                       LogParser.dateFromLogFileName("/x/log/2026-11-21-11-35-36.txt"))
        XCTAssertNotNil(LogParser.dateFromLogFileName("/x/log/2026-11-21-11-35-36.txt"))
    }

    func testCarriageReturnsAndMissingFinalNewline() {
        let report = LogParser.parse("===== [1] Title =====\r\n  ✅ ok\r\n===== ✅ CLEAN — nothing detected. =====")
        XCTAssertEqual(report.sections.first?.title, "Title")
        XCTAssertEqual(report.sections.first?.lines.first?.text, "ok")
        XCTAssertEqual(report.verdict, .clean)
    }

    func testParseContentsOf() throws {
        let report = try LogParser.parse(contentsOf: Fixture.url("scan-threats"))
        XCTAssertEqual(report.verdict, .threats)
        XCTAssertThrowsError(try LogParser.parse(contentsOf: URL(fileURLWithPath: "/nonexistent/sweep.txt")))
    }

    func testEmptyInput() {
        let report = LogParser.parse("")
        XCTAssertEqual(report.verdict, .unknown)
        XCTAssertTrue(report.sections.isEmpty)
        XCTAssertEqual(report.tally, Tally())
    }

    func testRunModeFlags() {
        XCTAssertEqual(RunMode.scan.scriptFlag, "--scan")
        XCTAssertEqual(RunMode.clean.scriptFlag, "--clean")
        XCTAssertEqual(RunMode.dryRun.scriptFlag, "--dry-run")
        XCTAssertNil(RunMode.scanAndClean.scriptFlag)
        XCTAssertEqual([LineStatus.pass, .hit, .info, .warning, .skipped].max(), .hit)
    }
}

/// Optional sweep over a real log folder (read-only):
/// `SWEEP_REAL_LOGS=/path/to/log swift test --filter RealLogSweepTests`
final class RealLogSweepTests: XCTestCase {
    func testEveryRealLogKeepsTheScriptsVerdict() throws {
        guard let path = ProcessInfo.processInfo.environment["SWEEP_REAL_LOGS"] else {
            throw XCTSkip("Set SWEEP_REAL_LOGS to a log folder to run this sweep")
        }
        let folder = URL(fileURLWithPath: path)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { LogParser.dateFromLogFileName($0.path) != nil }
        XCTAssertFalse(files.isEmpty)
        var counts: [String: Int] = [:]
        for file in files {
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            let report = LogParser.parse(text)
            let verdictLines = text.split(separator: "\n").filter {
                $0.hasPrefix("===== ✅ CLEAN") || $0.hasPrefix("===== ❌ NOT CLEAN")
            }
            let name = file.lastPathComponent
            switch report.verdict {
            case .clean:
                XCTAssertEqual(verdictLines.last?.hasPrefix("===== ✅ CLEAN"), true, name)
            case .threats:
                XCTAssertEqual(verdictLines.last?.hasPrefix("===== ❌ NOT CLEAN"), true, name)
            case .preview:
                XCTAssertTrue(text.contains("*** DRY RUN"), name)
            case .unknown:
                break
            }
            if verdictLines.isEmpty {
                XCTAssertTrue(report.verdict == .unknown || report.verdict == .preview, name)
            }
            XCTAssertEqual(report.tally, Tally(sections: report.sections), name)
            XCTAssertNotNil(report.startedAt, name)
            counts["\(report.kind.rawValue)/\(report.verdict.rawValue)", default: 0] += 1
        }
        print("REAL LOG SWEEP: \(files.count) files → \(counts.sorted { $0.key < $1.key })")
    }
}
