import XCTest
@testable import SweepCore

final class HistoryStoreTests: XCTestCase {
    private var dir: URL!

    private let files: [(name: String, fixture: String)] = [
        ("2026-11-21-11-35-36.txt", "scan-clean-user"),
        ("2026-11-20-10-00-00.txt", "scan-threats"),
        ("2026-11-19-09-00-00.txt", "dryrun"),
        ("2026-11-18-08-00-00.txt", "scan-truncated"),
        ("2026-11-17-07-00-00.txt", "clean-run"),
    ]

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in files {
            try FileManager.default.copyItem(at: Fixture.url(file.fixture), to: dir.appendingPathComponent(file.name))
        }
        // Not runs: must be ignored.
        try "launchd noise\n".write(to: dir.appendingPathComponent("launchd.out.log"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appendingPathComponent("launchd.err.log"), atomically: true, encoding: .utf8)
        try "notes".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("2026-11-21.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("2026-11-21-11-35-36.txt.bak"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("2026-13-41-11-35-36.txt"), atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func testLogNames() {
        XCTAssertNotNil(HistoryStore.date(fromLogName: "2026-11-21-11-35-36.txt"))
        XCTAssertNil(HistoryStore.date(fromLogName: "launchd.out.log"))
        XCTAssertNil(HistoryStore.date(fromLogName: "2026-11-21-11-35-36.log"))
        XCTAssertNil(HistoryStore.date(fromLogName: "2026-11-21-11-35.txt"))
        XCTAssertNil(HistoryStore.date(fromLogName: "2026-11-21-11-35-3x.txt"))
        XCTAssertNil(HistoryStore.date(fromLogName: "x2026-11-21-11-35-36.txt"))

        let date = HistoryStore.date(fromLogName: "2026-11-21-11-35-36.txt")!
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second], [2026, 11, 21, 11, 35, 36])
    }

    /// The script names a second log started in the same second `…-2.txt`, then `-3`.
    func testSameSecondLogs() async throws {
        XCTAssertEqual(HistoryStore.date(fromLogName: "2026-11-21-11-35-36-2.txt"),
                       HistoryStore.date(fromLogName: "2026-11-21-11-35-36.txt"))
        XCTAssertNotNil(HistoryStore.date(fromLogName: "2026-11-21-11-35-36-10.txt"))
        XCTAssertNil(HistoryStore.date(fromLogName: "2026-11-21-11-35-36-.txt"))
        XCTAssertNil(HistoryStore.date(fromLogName: "2026-11-21-11-35-36-x.txt"))
        XCTAssertNil(HistoryStore.date(fromLogName: "2026-11-21-11-35-36-1.txt"), "the script starts at -2")
        XCTAssertNil(HistoryStore.date(fromLogName: "2026-11-21-11-35-36-2-3.txt"))
        XCTAssertEqual(HistoryStore.sequence(fromLogName: "2026-11-21-11-35-36.txt"), 1)
        XCTAssertEqual(HistoryStore.sequence(fromLogName: "2026-11-21-11-35-36-10.txt"), 10)

        for (name, fixture) in [("2026-11-21-11-35-36-2.txt", "scan-threats"), ("2026-11-21-11-35-36-10.txt", "scan-truncated")] {
            try FileManager.default.copyItem(at: Fixture.url(fixture), to: dir.appendingPathComponent(name))
        }
        let summaries = await HistoryStore(logDirectory: dir).summaries()
        XCTAssertEqual(summaries.prefix(4).map(\.url.lastPathComponent), [
            "2026-11-21-11-35-36-10.txt", "2026-11-21-11-35-36-2.txt", "2026-11-21-11-35-36.txt", "2026-11-20-10-00-00.txt",
        ])
        XCTAssertEqual(summaries.prefix(3).map(\.verdict), [.unknown, .threats, .clean])
    }

    func testSummaries() async throws {
        let store = HistoryStore(logDirectory: dir)
        let summaries = await store.summaries()

        XCTAssertEqual(summaries.map(\.url.lastPathComponent), files.map(\.name), "only timestamp files, newest first")
        XCTAssertEqual(summaries.map(\.verdict)[0...3], [.clean, .threats, .preview, .unknown])
        XCTAssertEqual(summaries.map(\.kind), [.scan, .scan, .dryRun, .scan, .clean])
        XCTAssertEqual(summaries.map(\.isProblem)[0...3], [false, true, false, true])
        XCTAssertNotEqual(summaries[4].verdict, .preview)

        XCTAssertTrue(summaries[0].isIncomplete)
        XCTAssertGreaterThan(summaries[0].tally.skipped, 0)
        XCTAssertGreaterThan(summaries[1].tally.hits, 0)
        XCTAssertEqual(summaries[0].id, summaries[0].url.path)
        XCTAssertEqual(summaries[0].date, HistoryStore.date(fromLogName: "2026-11-21-11-35-36.txt"))

        // Each summary agrees with the full report of the same file.
        for summary in summaries {
            let report = try await store.report(for: summary.url)
            XCTAssertEqual(report.verdict, summary.verdict)
            XCTAssertEqual(report.tally, summary.tally)
            XCTAssertEqual(report.kind, summary.kind)
        }
    }

    func testCacheByPathAndModificationDate() async throws {
        let store = HistoryStore(logDirectory: dir)
        let first = await store.summaries()
        let parsedAfterFirst = await store.parseCount
        XCTAssertEqual(parsedAfterFirst, files.count)

        let second = await store.summaries()
        let parsedAfterSecond = await store.parseCount
        XCTAssertEqual(second, first)
        XCTAssertEqual(parsedAfterSecond, files.count, "unchanged files are not read again")

        // The truncated run finishes: the file grows, and only that file is parsed again.
        let truncated = dir.appendingPathComponent("2026-11-18-08-00-00.txt")
        try Fixture.text("scan-clean-user").write(to: truncated, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: truncated.path)

        let third = await store.summaries()
        let parsedAfterThird = await store.parseCount
        XCTAssertEqual(parsedAfterThird, files.count + 1)
        XCTAssertEqual(third[3].verdict, .clean)
        XCTAssertFalse(third[3].isProblem)

        // A deleted log disappears.
        try FileManager.default.removeItem(at: truncated)
        let fourth = await store.summaries()
        XCTAssertEqual(fourth.count, files.count - 1)
    }

    func testMissingFolderIsEmpty() async {
        let store = HistoryStore(logDirectory: dir.appendingPathComponent("nope"))
        let summaries = await store.summaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    func testReportForMissingFileThrows() async {
        let store = HistoryStore(logDirectory: dir)
        do {
            _ = try await store.report(for: dir.appendingPathComponent("2020-01-01-00-00-00.txt"))
            XCTFail("expected an error")
        } catch {}
    }

    private func firstChange(of store: HistoryStore, within seconds: Double, after action: @escaping @Sendable () throws -> Void) async throws -> Bool {
        let stream = store.changes()
        return try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in stream { return true }
                return false
            }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                return false
            }
            try await Task.sleep(for: .milliseconds(300))   // let the watcher attach
            try action()
            let result = try await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    func testChangesFiresWhenALogAppears() async throws {
        let store = HistoryStore(logDirectory: dir)
        let target = dir.appendingPathComponent("2026-11-22-01-02-03.txt")
        let fired = try await firstChange(of: store, within: 5) {
            try "===== log started =====\n".write(to: target, atomically: false, encoding: .utf8)
        }
        XCTAssertTrue(fired)
    }

    func testChangesFiresWhenTheNewestLogGrows() async throws {
        let store = HistoryStore(logDirectory: dir)
        let newest = dir.appendingPathComponent("2026-11-21-11-35-36.txt")
        let fired = try await firstChange(of: store, within: 6) {
            let handle = try FileHandle(forWritingTo: newest)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("more output\n".utf8))
            try handle.close()
        }
        XCTAssertTrue(fired)
    }
}
