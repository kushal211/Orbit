import XCTest
@testable import SweepCore

/// Never runs anything: lets a test decide when and how "elevation" ends.
private final class FakeElevator: Elevating, @unchecked Sendable {
    enum Behaviour { case cancel, fail(String), succeed(Int32), hold }
    let behaviour: Behaviour
    private let lock = NSLock()
    private var _commands: [String] = []
    private var release: CheckedContinuation<Void, Never>?
    private var released = false

    init(_ behaviour: Behaviour) { self.behaviour = behaviour }

    var commands: [String] {
        lock.lock(); defer { lock.unlock() }
        return _commands
    }

    func finishHold() {
        lock.lock()
        released = true
        let waiting = release
        release = nil
        lock.unlock()
        waiting?.resume()
    }

    private func record(_ command: String) {
        lock.lock(); defer { lock.unlock() }
        _commands.append(command)
    }

    func runElevated(shellCommand: String) async throws -> Int32 {
        record(shellCommand)
        switch behaviour {
        case .cancel: throw ElevationError.cancelled
        case .fail(let message): throw ElevationError.failed(message)
        case .succeed(let status): return status
        case .hold:
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if released {
                    lock.unlock()
                    continuation.resume()
                } else {
                    release = continuation
                    lock.unlock()
                }
            }
            return 0
        }
    }
}

final class ScriptRunnerTests: XCTestCase {
    private var dir: URL!
    private var work: URL { dir.appendingPathComponent("work") }

    override func setUpWithError() throws {
        // Resolve /var → /private/var so paths compare equal to what the shell prints.
        dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("sweep-runner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Helpers

    private func writeScript(_ body: String, at url: URL? = nil) throws -> URL {
        let url = url ?? dir.appendingPathComponent("fake-\(UUID().uuidString).sh")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("#!/bin/bash\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Collects every event until the stream ends; fails the test instead of hanging.
    private func collect(_ stream: AsyncStream<RunEvent>, timeout: Double = 20, file: StaticString = #filePath, line: UInt = #line) async -> [RunEvent] {
        let result = await withTaskGroup(of: [RunEvent]?.self) { group -> [RunEvent]? in
            group.addTask {
                var events: [RunEvent] = []
                for await event in stream { events.append(event) }
                return events
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if result == nil { XCTFail("run did not finish within \(timeout) s", file: file, line: line) }
        return result ?? []
    }

    private func outputText(_ events: [RunEvent]) -> String {
        events.reduce(into: "") { text, event in
            if case .output(let chunk) = event { text += chunk }
        }
    }

    private func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno != ESRCH
    }

    private func waitUntil(timeout: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    private func readPid(_ url: URL) -> Int32? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    // MARK: Command text

    func testShellQuote() {
        XCTAssertEqual(ScriptRunner.shellQuote("plain"), "'plain'")
        XCTAssertEqual(ScriptRunner.shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(ScriptRunner.shellQuote("$(x) `y` \"z\""), "'$(x) `y` \"z\"'")
    }

    func testShellCommandFlagsAndScope() throws {
        let script = URL(fileURLWithPath: "/s/scan.sh")
        let out = URL(fileURLWithPath: "/w/o.out")
        let stop = URL(fileURLWithPath: "/w/o.stop")

        let scan = ScriptRunner.shellCommand(script: script, mode: .scan, scope: nil, output: out, stopFile: stop)
        XCTAssertTrue(scan.contains("/bin/bash '/s/scan.sh' '--scan' >> \"$out\" 2>&1"))
        XCTAssertTrue(scan.contains("st='/w/o.stop'"))

        let dry = ScriptRunner.shellCommand(script: script, mode: .dryRun, scope: "/a b", output: out, stopFile: stop)
        XCTAssertTrue(dry.contains("/bin/bash '/s/scan.sh' '--dry-run' '/a b' >> \"$out\" 2>&1"))

        let empty = ScriptRunner.shellCommand(script: script, mode: .scan, scope: "", output: out, stopFile: stop)
        XCTAssertTrue(empty.contains("'--scan' >> "), "an empty scope is not passed as an argument")

        // Clean is never interruptible: it looks at the stop file once, before the script
        // is launched (a prompt cancelled at the last moment), and never again.
        let clean = ScriptRunner.shellCommand(script: script, mode: .clean, scope: nil, output: out, stopFile: stop)
        XCTAssertTrue(clean.contains("/bin/bash '/s/scan.sh' '--clean' >> \"$out\" 2>&1"))
        let launchAt = try XCTUnwrap(clean.range(of: "/bin/bash '/s/scan.sh'"))
        XCTAssertFalse(clean[launchAt.lowerBound...].contains("$st"))
        XCTAssertFalse(clean.contains("kill"))
        XCTAssertEqual(clean.components(separatedBy: "while").count, 2, "the only loop waits for the last output")
        XCTAssertTrue(clean.hasSuffix("wait \"$p\"\nr=$?\nsettle\nexit \"$r\""), "and it runs after the script has ended")

        // The start marker is made before the stop file is looked at, in every mode.
        let marker = URL(fileURLWithPath: "/w/o.started")
        for mode in [RunMode.scan, .dryRun, .clean] {
            let text = ScriptRunner.shellCommand(script: script, mode: mode, scope: nil, output: out, stopFile: stop, startMarker: marker)
            let made = try XCTUnwrap(text.range(of: "/bin/mkdir '/w/o.started'"))
            let checked = try XCTUnwrap(text.range(of: "if [ -e \"$st\" ]"))
            let launched = try XCTUnwrap(text.range(of: "/bin/bash '/s/scan.sh'"))
            XCTAssertLessThan(made.lowerBound, checked.lowerBound)
            XCTAssertLessThan(checked.lowerBound, launched.lowerBound)
        }
    }

    // MARK: Review Focus 3 — quoting and injection

    private let nastyScope = "/tmp/my scope dir/it's \"here\""

    private func nastyScript() throws -> URL {
        try writeScript(
            "printf 'arg<%s>\\n' \"$@\"",
            at: dir.appendingPathComponent("a b").appendingPathComponent("it's \"x\".sh")
        )
    }

    func testArgumentsArriveExactly() async throws {
        let script = try nastyScript()
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        let events = await collect(runner.run(script: script, mode: .scan, scope: nastyScope))
        XCTAssertEqual(outputText(events), "arg<--scan>\narg<\(nastyScope)>\n")
        XCTAssertEqual(events.last, .finished(exitCode: 0))

        let dry = await collect(runner.run(script: script, mode: .dryRun, scope: nil))
        XCTAssertEqual(outputText(dry), "arg<--dry-run>\n")
    }

    func testScopeCannotInjectCommands() async throws {
        let script = try nastyScript()
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        let pwned = dir.appendingPathComponent("pwned-\(UUID().uuidString)")
        let scopes = [
            "/$(touch \(pwned.path))",
            "/`touch \(pwned.path)`",
            "/'; touch \(pwned.path); echo '",
            "/\"; touch \(pwned.path); echo \"",
            "/x\ntouch \(pwned.path)",
            "/a && touch \(pwned.path) #",
        ]
        for scope in scopes {
            let events = await collect(runner.run(script: script, mode: .scan, scope: scope))
            XCTAssertEqual(outputText(events), "arg<--scan>\narg<\(scope)>\n", "scope must arrive as one literal argument")
            XCTAssertFalse(FileManager.default.fileExists(atPath: pwned.path), "scope \(scope) was executed")
        }
    }

    /// The script reads bare words as a mode ("clean", "--clean", "-n", …) and the last
    /// one wins, so a scope that is not a full path must never reach it.
    func testScopeThatIsNotAFullPathIsRefused() async throws {
        let marker = dir.appendingPathComponent("ran")
        let script = try writeScript("touch \(ScriptRunner.shellQuote(marker.path)); echo ran")
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        for scope in ["clean", "--clean", "--fix", "-n", "dry-run", "help", "__clean_now", "~/x", "relative/path", " /x"] {
            let events = await collect(runner.run(script: script, mode: .scan, scope: scope))
            XCTAssertEqual(events, [.failed(ScriptRunner.relativeScopeMessage)], "scope \(scope)")
            XCTAssertFalse(runner.isRunning)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testScopeProblem() throws {
        XCTAssertNil(ScriptRunner.scopeProblem(nil))
        XCTAssertNil(ScriptRunner.scopeProblem(""))
        XCTAssertNil(ScriptRunner.scopeProblem(dir.path))
        XCTAssertEqual(ScriptRunner.scopeProblem("clean"), ScriptRunner.relativeScopeMessage)
        XCTAssertEqual(ScriptRunner.scopeProblem("--clean"), ScriptRunner.relativeScopeMessage)
        XCTAssertNotNil(ScriptRunner.scopeProblem(dir.appendingPathComponent("missing").path))
        let file = dir.appendingPathComponent("a-file")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNotNil(ScriptRunner.scopeProblem(file.path), "a file is not a folder")
    }

    func testWorkDirectoryWithSpacesAndQuotes() async throws {
        let script = try nastyScript()
        let oddWork = dir.appendingPathComponent("wo rk's \"dir\" $(touch \(dir.path)/pwned-work)")
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: oddWork)
        let events = await collect(runner.run(script: script, mode: .scan, scope: nil))
        XCTAssertEqual(outputText(events), "arg<--scan>\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("pwned-work").path))
    }

    // The same through the real AppleScript layer, minus "with administrator privileges".
    func testAppleScriptQuotingDeliversExactArguments() async throws {
        let script = try nastyScript()
        let runner = ScriptRunner(elevator: OsascriptElevator(administrator: false), workDirectory: work)
        let pwned = dir.appendingPathComponent("pwned-\(UUID().uuidString)")
        let scope = "/tmp/a \\ b/\"q\" 'r' $(touch \(pwned.path)) \\\" & return \""
        let events = await collect(runner.run(script: script, mode: .scan, scope: scope))
        if case .failed(let message)? = events.last {
            throw XCTSkip("osascript is not usable here: \(message)")
        }
        XCTAssertEqual(outputText(events), "arg<--scan>\narg<\(scope)>\n")
        XCTAssertEqual(events.last, .finished(exitCode: 0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pwned.path))
    }

    func testAppleScriptLayerReportsExitStatus() async throws {
        let script = try writeScript("echo not clean; exit 7")
        let runner = ScriptRunner(elevator: OsascriptElevator(administrator: false), workDirectory: work)
        let events = await collect(runner.run(script: script, mode: .scan, scope: nil))
        if case .failed(let message)? = events.last {
            throw XCTSkip("osascript is not usable here: \(message)")
        }
        XCTAssertEqual(events.last, .finished(exitCode: 7))
        XCTAssertEqual(outputText(events), "not clean\n")
    }

    func testAppleScriptEscape() {
        XCTAssertEqual(OsascriptElevator.appleScriptEscape("a\"b\\c\nd\te"), "a\\\"b\\\\c\\nd\\te")
        let source = OsascriptElevator.appleScript(shellCommand: "echo \"hi\"")
        XCTAssertTrue(source.hasPrefix("do shell script \""))
        XCTAssertTrue(source.hasSuffix("with administrator privileges"))
        XCTAssertFalse(source.contains("\n"), "the whole script is one AppleScript statement")
    }

    /// Compiles (never runs) the administrator form, to prove it is valid AppleScript.
    func testAdministratorScriptCompiles() throws {
        let script = URL(fileURLWithPath: "/tmp/a b/it's \"x\".sh")
        let command = ScriptRunner.shellCommand(
            script: script, mode: .scan, scope: "/Users/sam/my \"scope\"",
            output: work.appendingPathComponent("o.out"), stopFile: work.appendingPathComponent("o.stop")
        )
        let source = dir.appendingPathComponent("admin.applescript")
        try OsascriptElevator.appleScript(shellCommand: command).write(to: source, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        process.arguments = ["-o", dir.appendingPathComponent("admin.scpt").path, source.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, message)
    }

    // MARK: Review Focus 4 — cancelled prompt

    func testCancelledPromptYieldsOnlyCancelled() async throws {
        let script = try writeScript("echo should never run")
        let elevator = FakeElevator(.cancel)
        let runner = ScriptRunner(elevator: elevator, workDirectory: work)
        let events = await collect(runner.run(script: script, mode: .scan, scope: nil))
        XCTAssertEqual(events, [.cancelledAtPrompt])
        XCTAssertFalse(runner.isRunning)
        XCTAssertEqual(elevator.commands.count, 1)
        // Nothing is left behind for a run that never happened.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: work.path)
        XCTAssertEqual(leftovers, [])

        // And the runner is usable again straight away.
        let again = await collect(runner.run(script: script, mode: .scan, scope: nil))
        XCTAssertEqual(again, [.cancelledAtPrompt])
    }

    func testElevationFailureYieldsOnlyFailed() async throws {
        let script = try writeScript("echo should never run")
        let runner = ScriptRunner(elevator: FakeElevator(.fail("The administrator password was incorrect.")), workDirectory: work)
        let events = await collect(runner.run(script: script, mode: .scan, scope: nil))
        XCTAssertEqual(events, [.failed("The administrator password was incorrect.")])
        XCTAssertFalse(runner.isRunning)
    }

    func testIsRunningIsAlreadyFalseWhenTheLastEventArrives() async throws {
        let script = try writeScript("echo hi")
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        for await event in runner.run(script: script, mode: .scan, scope: nil) {
            if case .finished = event { XCTAssertFalse(runner.isRunning) }
        }
        XCTAssertFalse(runner.isRunning)
    }

    // MARK: Review Focus 5 — stop

    func testStopKillsScriptAndChildren() async throws {
        let pidFile = dir.appendingPathComponent("script.pid")
        let childFile = dir.appendingPathComponent("child.pid")
        let script = try writeScript("""
        echo $$ > \(ScriptRunner.shellQuote(pidFile.path))
        sleep 600 &
        echo $! > \(ScriptRunner.shellQuote(childFile.path))
        ( sleep 600 ) &
        while true; do echo "line $RANDOM"; sleep 0.05; done
        """)
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        let stream = runner.run(script: script, mode: .scan, scope: nil)

        var events: [RunEvent] = []
        var stoppedAt: Date?
        var finishedAfter: TimeInterval?
        for await event in stream {
            events.append(event)
            if stoppedAt == nil, case .output = event, readPid(childFile) != nil {
                XCTAssertTrue(runner.isRunning)
                let before = Date()
                runner.stop()
                XCTAssertLessThan(Date().timeIntervalSince(before), 0.1, "stop() must not block")
                stoppedAt = Date()
            }
            if case .finished = event, let stoppedAt { finishedAfter = Date().timeIntervalSince(stoppedAt) }
        }

        let elapsed = try XCTUnwrap(finishedAfter, "run never finished after stop()")
        XCTAssertLessThan(elapsed, 3)
        XCTAssertFalse(runner.isRunning)
        guard case .finished(let code)? = events.last else { return XCTFail("last event was \(String(describing: events.last))") }
        XCTAssertNotEqual(code, 0, "a stopped run must not report the clean exit status")

        let scriptPid = try XCTUnwrap(readPid(pidFile))
        let childPid = try XCTUnwrap(readPid(childFile))
        let gone = await waitUntil(timeout: 2) { !self.isAlive(scriptPid) && !self.isAlive(childPid) }
        XCTAssertTrue(gone, "script \(scriptPid) alive=\(isAlive(scriptPid)), child \(childPid) alive=\(isAlive(childPid))")

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: work.path)
        XCTAssertFalse(leftovers.contains { $0.hasSuffix(".stop") }, "stop file is removed after the run")
    }

    func testStopKillsAScriptThatIgnoresTerm() async throws {
        let pidFile = dir.appendingPathComponent("stubborn.pid")
        let script = try writeScript("""
        trap '' TERM
        echo $$ > \(ScriptRunner.shellQuote(pidFile.path))
        while true; do echo tick; sleep 0.05; done
        """)
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        var stoppedAt: Date?
        var finishedAfter: TimeInterval?
        for await event in runner.run(script: script, mode: .dryRun, scope: nil) {
            if stoppedAt == nil, case .output = event, readPid(pidFile) != nil {
                runner.stop()
                stoppedAt = Date()
            }
            if case .finished = event, let stoppedAt { finishedAfter = Date().timeIntervalSince(stoppedAt) }
        }
        let elapsed = try XCTUnwrap(finishedAfter)
        XCTAssertLessThan(elapsed, 5)
        let pid = try XCTUnwrap(readPid(pidFile))
        let gone = await waitUntil(timeout: 2) { !self.isAlive(pid) }
        XCTAssertTrue(gone)
    }

    func testStopBeforeThePromptIsAnsweredRunsNothing() async throws {
        let marker = dir.appendingPathComponent("ran")
        let script = try writeScript("touch \(ScriptRunner.shellQuote(marker.path)); echo ran")

        // An elevator that waits (as the password prompt does), then runs the command for real.
        struct SlowElevator: Elevating {
            func runElevated(shellCommand: String) async throws -> Int32 {
                try await Task.sleep(for: .milliseconds(400))
                return try await DirectElevator().runElevated(shellCommand: shellCommand)
            }
        }
        let runner = ScriptRunner(elevator: SlowElevator(), workDirectory: work)
        let stream = runner.run(script: script, mode: .scan, scope: nil)
        runner.stop()
        let events = await collect(stream)
        XCTAssertEqual(events.last, .finished(exitCode: ScriptRunner.stoppedBeforeStartStatus))
        XCTAssertEqual(outputText(events), "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    // MARK: The password prompt can be taken away

    /// Stands in for `osascript` at its prompt: waits (cancellably), then runs the command.
    private struct PromptElevator: Elevating {
        var wait: Duration = .seconds(30)
        var presentsPrompt: Bool { true }
        func runElevated(shellCommand: String) async throws -> Int32 {
            try await Task.sleep(for: wait)
            return try await DirectElevator().runElevated(shellCommand: shellCommand)
        }
    }

    func testStopWhileThePromptIsUpEndsTheRunAtOnce() async throws {
        let marker = dir.appendingPathComponent("ran")
        let script = try writeScript("touch \(ScriptRunner.shellQuote(marker.path)); echo ran")
        let runner = ScriptRunner(elevator: PromptElevator(), workDirectory: work)
        let stream = runner.run(script: script, mode: .scan, scope: nil)
        try await Task.sleep(for: .milliseconds(150))
        let started = Date()
        runner.stop()
        let events = await collect(stream, timeout: 5)
        XCTAssertEqual(events, [.cancelledAtPrompt])
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "the 30 s prompt must not be waited out")
        XCTAssertFalse(runner.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        let left = try FileManager.default.contentsOfDirectory(atPath: work.path)
        XCTAssertEqual(left, [], "no output, stop or marker file is left behind")
    }

    func testCancelPromptWorksForCleanAndRunsNothing() async throws {
        let marker = dir.appendingPathComponent("ran")
        let script = try writeScript("touch \(ScriptRunner.shellQuote(marker.path)); echo ran")
        let runner = ScriptRunner(elevator: PromptElevator(), workDirectory: work)
        let stream = runner.run(script: script, mode: .clean, scope: nil)
        XCTAssertTrue(runner.cancelPrompt())
        let events = await collect(stream, timeout: 5)
        XCTAssertEqual(events, [.cancelledAtPrompt])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertFalse(runner.cancelPrompt(), "idle: nothing to cancel")
    }

    func testCancelPromptLeavesARunThatHasBegunAlone() async throws {
        let script = try writeScript("echo begun; sleep 30")
        let runner = ScriptRunner(elevator: PromptElevator(wait: .zero), workDirectory: work)
        var events: [RunEvent] = []
        var cancelled: Bool?
        for await event in runner.run(script: script, mode: .scan, scope: nil) {
            events.append(event)
            if case .output = event, cancelled == nil {
                cancelled = runner.cancelPrompt()
                // The stop file it leaves stops a Scan the ordinary way.
            }
        }
        XCTAssertEqual(cancelled, false)
        XCTAssertEqual(events.first, .started(outputURL: work.appendingPathComponent(events.first.flatMap { event -> String? in
            if case .started(let url) = event { return url.lastPathComponent }
            return nil
        } ?? "")))
        guard case .finished(let status)? = events.last else { return XCTFail("expected .finished, got \(String(describing: events.last))") }
        XCTAssertNotEqual(status, 0)
    }

    /// What taking the prompt away rests on: cancelling the task that awaits a tool
    /// terminates the tool (for `osascript`, that closes its password prompt).
    func testCancellingTheTaskTerminatesTheTool() async throws {
        let pidFile = dir.appendingPathComponent("tool.pid")
        let task = Task {
            try await runProcess("/bin/sh", ["-c", "echo $$ > \(ScriptRunner.shellQuote(pidFile.path)); exec /bin/sleep 30"])
        }
        let appeared = await waitUntil(timeout: 3) { self.readPid(pidFile) != nil }
        XCTAssertTrue(appeared)
        let pid = try XCTUnwrap(readPid(pidFile))
        let started = Date()
        task.cancel()
        _ = await task.result
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        let gone = await waitUntil(timeout: 2) { !self.isAlive(pid) }
        XCTAssertTrue(gone, "the tool must not outlive the cancelled task")
    }

    func testCancelPromptDoesNothingWithoutAPrompt() async throws {
        let elevator = FakeElevator(.hold)
        let runner = ScriptRunner(elevator: elevator, workDirectory: work)
        let stream = runner.run(script: URL(fileURLWithPath: "/nonexistent/scan.sh"), mode: .clean, scope: nil)
        _ = await waitUntil(timeout: 2) { elevator.commands.count == 1 }
        XCTAssertFalse(runner.cancelPrompt())
        XCTAssertTrue(runner.isRunning)
        elevator.finishHold()
        _ = await collect(stream)
    }

    /// The elevated command itself: with the stop file already there, no mode launches
    /// the script, Clean included, and the start marker is made first.
    func testCommandExitsBeforeLaunchWhenTheStopFileExists() throws {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let ran = dir.appendingPathComponent("ran")
        let script = try writeScript("touch \(ScriptRunner.shellQuote(ran.path)); echo ran")
        for mode in [RunMode.scan, .dryRun, .clean] {
            let out = work.appendingPathComponent("\(mode.rawValue).out")
            let stop = work.appendingPathComponent("\(mode.rawValue).stop")
            let marker = work.appendingPathComponent("\(mode.rawValue).started")
            FileManager.default.createFile(atPath: out.path, contents: nil)
            FileManager.default.createFile(atPath: stop.path, contents: nil)
            let command = ScriptRunner.shellCommand(script: script, mode: mode, scope: nil, output: out, stopFile: stop, startMarker: marker)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, ScriptRunner.stoppedBeforeStartStatus, "\(mode)")
            var isDirectory: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path, isDirectory: &isDirectory) && isDirectory.boolValue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path), "\(mode) launched the script")
        }
    }

    func testStopIsANoOpForCleanAndWhenIdle() async throws {
        let runner = ScriptRunner(elevator: FakeElevator(.hold), workDirectory: work)
        runner.stop()   // idle: nothing happens, nothing is created
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.path))

        // A clean "run" that never executes anything: the fake elevator just holds.
        let elevator = FakeElevator(.hold)
        let cleaner = ScriptRunner(elevator: elevator, workDirectory: work)
        let stream = cleaner.run(script: URL(fileURLWithPath: "/nonexistent/scan.sh"), mode: .clean, scope: nil)
        _ = await waitUntil(timeout: 2) { elevator.commands.count == 1 }
        cleaner.stop()
        let names = try FileManager.default.contentsOfDirectory(atPath: work.path)
        XCTAssertFalse(names.contains { $0.hasSuffix(".stop") }, "stop() must not create a stop file during a clean")
        XCTAssertTrue(cleaner.isRunning)
        XCTAssertTrue(elevator.commands[0].contains("'--clean'"))
        elevator.finishHold()
        let events = await collect(stream)
        XCTAssertEqual(events.last, .finished(exitCode: 0))
    }

    func testDirectElevatorRefusesClean() async throws {
        let marker = dir.appendingPathComponent("cleaned")
        let script = try writeScript("touch \(ScriptRunner.shellQuote(marker.path))")
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        let events = await collect(runner.run(script: script, mode: .clean, scope: nil))
        XCTAssertEqual(events, [.failed("Clean needs administrator rights")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertFalse(runner.isRunning)
    }

    func testScanAndCleanIsRefused() async throws {
        let runner = ScriptRunner(elevator: FakeElevator(.succeed(0)), workDirectory: work)
        let events = await collect(runner.run(script: URL(fileURLWithPath: "/x.sh"), mode: .scanAndClean, scope: nil))
        XCTAssertEqual(events.count, 1)
        guard case .failed = events[0] else { return XCTFail("expected .failed") }
        XCTAssertFalse(runner.isRunning)
    }

    // MARK: Review Focus 6 — one run at a time

    func testSecondRunIsRefusedAndFirstIsUndisturbed() async throws {
        let script = try writeScript("""
        for i in 1 2 3 4 5 6 7 8; do echo "line $i"; sleep 0.1; done
        """)
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        let first = runner.run(script: script, mode: .scan, scope: nil)
        XCTAssertTrue(runner.isRunning)

        let second = await collect(runner.run(script: script, mode: .scan, scope: nil))
        XCTAssertEqual(second, [.failed("A run is already in progress")])
        XCTAssertTrue(runner.isRunning, "refusing the second run must not end the first")

        let third = await collect(runner.run(script: script, mode: .dryRun, scope: nil))
        XCTAssertEqual(third, [.failed(ScriptRunner.busyMessage)])

        let events = await collect(first)
        XCTAssertEqual(outputText(events), (1...8).map { "line \($0)\n" }.joined())
        XCTAssertEqual(events.last, .finished(exitCode: 0))
        XCTAssertFalse(runner.isRunning)
        let outputs = try FileManager.default.contentsOfDirectory(atPath: work.path).filter { $0.hasSuffix(".out") }
        XCTAssertEqual(outputs.count, 1, "refused runs create no files")
    }

    // MARK: End to end

    func testOutputChunksConcatenateToTheFixture() async throws {
        let fixture = Fixture.url("scan-clean-user")
        // 97-byte pieces cut through the multi-byte ✅ ⚠️ ⏭ characters on purpose.
        let script = try writeScript("""
        f=\(ScriptRunner.shellQuote(fixture.path))
        size=$(wc -c < "$f")
        off=0
        while [ "$off" -lt "$size" ]; do
          dd if="$f" bs=1 skip="$off" count=97 2>/dev/null
          off=$((off+97))
          sleep 0.01
        done
        """)
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        runner.pollInterval = .milliseconds(20)
        let events = await collect(runner.run(script: script, mode: .scan, scope: nil), timeout: 60)

        let text = outputText(events)
        XCTAssertEqual(text, Fixture.text("scan-clean-user"))
        XCTAssertFalse(text.unicodeScalars.contains("\u{FFFD}"), "no character was split across chunks")

        guard case .started(let outputURL)? = events.first else { return XCTFail("first event must be .started") }
        XCTAssertEqual(try String(contentsOf: outputURL, encoding: .utf8), Fixture.text("scan-clean-user"))
        XCTAssertEqual(events.last, .finished(exitCode: 0))
        XCTAssertEqual(events.filter { if case .started = $0 { return true } else { return false } }.count, 1)
        XCTAssertGreaterThan(events.count, 5, "output arrived incrementally")

        // The live stream parses to the same report as the file.
        var parser = LogParser()
        for case .output(let chunk) in events { parser.consume(chunk) }
        parser.finish()
        XCTAssertEqual(parser.report, LogParser.parse(Fixture.text("scan-clean-user")))
        XCTAssertEqual(parser.report.verdict, .clean)
    }

    func testExitStatusAndStderrArePassedThrough() async throws {
        let script = try writeScript("echo out; echo err >&2; exit 3")
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        let events = await collect(runner.run(script: script, mode: .scan, scope: nil))
        XCTAssertEqual(outputText(events), "out\nerr\n")
        XCTAssertEqual(events.last, .finished(exitCode: 3))
    }

    func testMissingScriptFinishesWithNonZeroStatus() async throws {
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        let events = await collect(runner.run(script: dir.appendingPathComponent("gone.sh"), mode: .scan, scope: nil))
        guard case .finished(let code)? = events.last else { return XCTFail("expected .finished") }
        XCTAssertNotEqual(code, 0)
        XCTAssertTrue(outputText(events).contains("No such file"))
    }

    func testSilentScriptStillReportsStartedThenFinished() async throws {
        let script = try writeScript("exit 0")
        let runner = ScriptRunner(elevator: DirectElevator(), workDirectory: work)
        let events = await collect(runner.run(script: script, mode: .scan, scope: nil))
        XCTAssertEqual(events.count, 2)
        guard case .started = events[0] else { return XCTFail("expected .started first") }
        XCTAssertEqual(events[1], .finished(exitCode: 0))
    }

    func testCompletePrefixLength() {
        let tick = Array("✅".utf8)   // 3 bytes
        XCTAssertEqual(OutputTail.completePrefixLength(of: Data("ab".utf8)), 2)
        XCTAssertEqual(OutputTail.completePrefixLength(of: Data("ab".utf8) + Data(tick)), 5)
        XCTAssertEqual(OutputTail.completePrefixLength(of: Data("ab".utf8) + Data(tick[0..<1])), 2)
        XCTAssertEqual(OutputTail.completePrefixLength(of: Data("ab".utf8) + Data(tick[0..<2])), 2)
        XCTAssertEqual(OutputTail.completePrefixLength(of: Data(Array("😀".utf8)[0..<3])), 0)
        XCTAssertEqual(OutputTail.completePrefixLength(of: Data()), 0)
        // A slice with a non-zero start index must work too.
        let slice = (Data("xy".utf8) + Data(tick[0..<2])).dropFirst(1)
        XCTAssertEqual(OutputTail.completePrefixLength(of: slice), 1)
    }
}
