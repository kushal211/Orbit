import Foundation

/// What a run reports, in order: nothing until the password prompt is answered, then
/// `.started`, any number of `.output` chunks, and `.finished`. A cancelled prompt yields
/// `.cancelledAtPrompt` alone; anything that prevents the run yields `.failed` alone.
public enum RunEvent: Sendable, Equatable {
    case started(outputURL: URL)
    case output(String)
    /// The script's exit status (0 = clean, non-zero = not clean or killed); `nil` if it
    /// could not be read back.
    case finished(exitCode: Int32?)
    case cancelledAtPrompt
    case failed(String)
}

public enum ElevationError: Error, Equatable, LocalizedError {
    /// The user dismissed the password prompt.
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "Cancelled — nothing was run."
        case .failed(let message): return message
        }
    }
}

/// Runs one `/bin/sh` command line, possibly with more rights than the app has, and
/// returns its exit status. Throws `ElevationError.cancelled` if the user declines.
public protocol Elevating: Sendable {
    func runElevated(shellCommand: String) async throws -> Int32
    /// The elevator waits at a password prompt before the command starts, and cancelling
    /// the task that awaits `runElevated` dismisses that prompt. Default `false`.
    var presentsPrompt: Bool { get }
    /// `false` for an elevator without administrator rights: `ScriptRunner` refuses Clean with it.
    var allowsClean: Bool { get }
}

public extension Elevating {
    var presentsPrompt: Bool { false }
    var allowsClean: Bool { true }
}

// MARK: - Runner

/// Runs the scanner script through an `Elevating`, one run at a time.
///
/// Mechanism: the app creates an empty, user-owned output file in `workDirectory` and
/// picks a per-run stop-file path. The elevated shell command starts the script in the
/// background with stdout+stderr appended to the output file and polls while it is
/// alive; if the stop file appears it kills the script and its children. The app tails
/// the output file and yields `.output` chunks. `stop()` only creates the stop file, so
/// it never blocks and needs no second password prompt.
///
/// The password prompt: the elevated command's first act is to create a start-marker
/// folder, and only then does it look at the stop file. `cancelPrompt()` creates the stop
/// file first and looks for the marker second. So when the marker is absent the command
/// has not begun and will exit at once if it ever does, and the prompt's process can be
/// terminated without leaving anything running as root.
public final class ScriptRunner: @unchecked Sendable {
    public static let busyMessage = "A run is already in progress"

    private final class ActiveRun {
        let mode: RunMode
        let stopFile: URL
        let startMarker: URL
        var elevation: Task<Void, Never>?
        var promptCancelled = false

        init(mode: RunMode, stopFile: URL, startMarker: URL) {
            self.mode = mode
            self.stopFile = stopFile
            self.startMarker = startMarker
        }
    }

    private let elevator: Elevating
    private let workDirectory: URL
    private let lock = NSLock()
    private var active: ActiveRun?
    /// How often the output file is read.
    var pollInterval: Duration = .milliseconds(100)

    public init(elevator: Elevating, workDirectory: URL) {
        self.elevator = elevator
        self.workDirectory = workDirectory
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active != nil
    }

    /// Starts a run. `mode` must not be `.scanAndClean` (that is two runs, sequenced by
    /// the app). If a run is already active the stream yields
    /// `.failed("A run is already in progress")` and the active run is not disturbed.
    public func run(script: URL, mode: RunMode, scope: String?) -> AsyncStream<RunEvent> {
        let (stream, continuation) = AsyncStream<RunEvent>.makeStream(bufferingPolicy: .unbounded)

        func refuse(_ message: String) -> AsyncStream<RunEvent> {
            continuation.yield(.failed(message))
            continuation.finish()
            return stream
        }

        guard mode.scriptFlag != nil else {
            return refuse("Scan & Clean is two runs: start a scan, then a clean")
        }
        if mode == .clean, !elevator.allowsClean {
            // The no-password path must never be able to clean.
            return refuse("Clean needs administrator rights")
        }
        if let scope, !scope.isEmpty, !scope.hasPrefix("/") {
            // The script reads bare words ("clean", "--clean", "-n") as a mode, and the
            // last one wins. A full path can never be one of them.
            return refuse(Self.relativeScopeMessage)
        }

        let id = UUID().uuidString
        let output = workDirectory.appendingPathComponent("run-\(id).out")
        let stopFile = workDirectory.appendingPathComponent("run-\(id).stop")
        let startMarker = workDirectory.appendingPathComponent("run-\(id).started")

        lock.lock()
        if active != nil {
            lock.unlock()
            return refuse(Self.busyMessage)
        }
        let run = ActiveRun(mode: mode, stopFile: stopFile, startMarker: startMarker)
        active = run
        lock.unlock()

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: workDirectory, withIntermediateDirectories: true)
            pruneOldFiles()
            try? fm.removeItem(at: stopFile)
            try? fm.removeItem(at: startMarker)
            guard fm.createFile(atPath: output.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            clearActive()
            return refuse("Could not prepare the output file: \(error.localizedDescription)")
        }

        let command = Self.shellCommand(
            script: script, mode: mode, scope: scope, output: output, stopFile: stopFile, startMarker: startMarker, owner: getpid())
        let elevator = self.elevator
        let interval = pollInterval

        let elevation = Task.detached { [self] in
            let tail = OutputTail(url: output, continuation: continuation)
            let tailer = Task.detached {
                while !Task.isCancelled {
                    tail.poll(final: false)
                    try? await Task.sleep(for: interval)
                }
            }

            let outcome: Result<Int32, Error>
            do {
                outcome = .success(try await elevator.runElevated(shellCommand: command))
            } catch {
                outcome = .failure(error)
            }
            tailer.cancel()
            await tailer.value
            tail.poll(final: true)
            try? fm.removeItem(at: stopFile)
            try? fm.removeItem(at: startMarker)

            // Cleared before the last event, so a consumer reacting to it can start again.
            let promptCancelled = self.lock.withLock { run.promptCancelled }
            self.clearActive()
            switch outcome {
            case .success(let status):
                tail.markStarted()
                continuation.yield(.finished(exitCode: status))
            case .failure(let error):
                if tail.started {
                    // The script did run; we only lost its exit status.
                    continuation.yield(.finished(exitCode: nil))
                } else if case ElevationError.cancelled = error {
                    try? fm.removeItem(at: output)
                    continuation.yield(.cancelledAtPrompt)
                } else if promptCancelled {
                    // `cancelPrompt()` took the prompt away: the same as the user cancelling it.
                    try? fm.removeItem(at: output)
                    continuation.yield(.cancelledAtPrompt)
                } else {
                    try? fm.removeItem(at: output)
                    continuation.yield(.failed((error as? LocalizedError)?.errorDescription ?? "\(error)"))
                }
            }
            continuation.finish()
        }
        lock.lock()
        run.elevation = elevation
        let cancelNow = run.promptCancelled
        lock.unlock()
        if cancelNow { elevation.cancel() }
        return stream
    }

    /// Asks the active Scan or Dry-run to stop. Returns at once; the run ends with
    /// `.finished` shortly after, or with `.cancelledAtPrompt` when the password prompt was
    /// still up (the prompt is dismissed). No-op for `.clean` (it can't be interrupted)
    /// and when idle.
    public func stop() {
        lock.lock()
        let run = active
        lock.unlock()
        guard let run, run.mode != .clean else { return }
        FileManager.default.createFile(atPath: run.stopFile.path, contents: nil)
        cancelPrompt()
    }

    /// Takes the password prompt away if the run (any mode, Clean included) is still
    /// waiting at it. Returns `true` when it did; the run then ends with
    /// `.cancelledAtPrompt` and nothing was run. Returns `false`, and changes nothing about
    /// a run in progress, once the elevated command has begun.
    @discardableResult
    public func cancelPrompt() -> Bool {
        lock.lock()
        let run = active
        lock.unlock()
        guard let run, elevator.presentsPrompt else { return false }
        let fm = FileManager.default
        // Order matters (see the type's comment): stop file first, marker check second.
        // A command that has already begun only reads the stop file before it launches
        // the script; a Clean that is past that point ignores it.
        fm.createFile(atPath: run.stopFile.path, contents: nil)
        guard !fm.fileExists(atPath: run.startMarker.path) else { return false }
        lock.lock()
        run.promptCancelled = true
        let elevation = run.elevation
        lock.unlock()
        elevation?.cancel()
        return true
    }

    public static let relativeScopeMessage = "The scan folder must be a full path"

    /// Why a scope cannot be used, or `nil` when it can. A scope must be the full path of
    /// an existing folder: the script takes bare words such as `clean` for a mode.
    public static func scopeProblem(_ scope: String?) -> String? {
        guard let scope, !scope.isEmpty else { return nil }
        guard scope.hasPrefix("/") else { return relativeScopeMessage }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: scope, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "The scan folder is not there: \(scope)"
        }
        return nil
    }

    private func clearActive() {
        lock.lock()
        active = nil
        lock.unlock()
    }

    /// Removes output files of runs more than a day old.
    private func pruneOldFiles() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let entries = (try? fm.contentsOfDirectory(at: workDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in entries {
            let name = url.lastPathComponent
            guard name.hasPrefix("run-"),
                  name.hasSuffix(".out") || name.hasSuffix(".stop") || name.hasSuffix(".started") else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? fm.removeItem(at: url) }
        }
    }

    // MARK: Command

    /// Quotes a string as one `/bin/sh` word: single quotes, with `'` written as `'\''`.
    public static func shellQuote(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Exit status used when a stop was requested before the script was started.
    public static let stoppedBeforeStartStatus: Int32 = 130

    /// The `/bin/sh` program that runs the script and supervises it.
    ///
    /// Every path and the scope are single-quoted, so nothing in them is expanded or
    /// executed. Scan and Dry-run watch the stop file: on stop the script's whole process
    /// tree gets TERM, then KILL two seconds later if anything is left. Clean never looks
    /// at the stop file once the script is running. The command exits with the script's
    /// own status.
    ///
    /// With a `startMarker` the command first creates that folder (`mkdir`, which cannot be
    /// redirected through a symlink) and then, in every mode, exits without running
    /// anything if the stop file is already there. See `cancelPrompt()`.
    public static func shellCommand(
        script: URL, mode: RunMode, scope: String?, output: URL, stopFile: URL, startMarker: URL? = nil, owner: Int32? = nil
    ) -> String {
        var words = ["/bin/bash", shellQuote(script.path)]
        if let flag = mode.scriptFlag { words.append(shellQuote(flag)) }
        if let scope, !scope.isEmpty { words.append(shellQuote(scope)) }
        let launch = words.joined(separator: " ") + " >> \"$out\" 2>&1 < /dev/null &"

        var lines = ["out=\(shellQuote(output.path))", "st=\(shellQuote(stopFile.path))"]
        if let startMarker {
            lines.append("/bin/mkdir \(shellQuote(startMarker.path)) 2>/dev/null")
        }
        lines.append("if [ -e \"$st\" ]; then exit \(stoppedBeforeStartStatus); fi")
        // The script writes through `tee`, which can outlive it for a moment: end only when the
        // output has not grown for half a second (at most 10 s, in case something keeps writing).
        lines.append("settle() { l=-1; q=0; k=0; while [ \"$q\" -lt 5 ] && [ \"$k\" -lt 100 ]; do z=$(/usr/bin/stat -f %z \"$out\" 2>/dev/null); if [ \"$z\" = \"$l\" ]; then q=$((q+1)); else q=0; l=$z; fi; k=$((k+1)); sleep 0.1; done; }")
        guard mode != .clean else {
            lines += [launch, "p=$!", "wait \"$p\"", "r=$?", "settle", "exit \"$r\""]
            return lines.joined(separator: "\n")
        }
        lines += [
            // Freeze a process, signal its children first, then signal and release it.
            "kt() { kill -STOP \"$1\" 2>/dev/null; for c in $(/usr/bin/pgrep -P \"$1\" 2>/dev/null); do kt \"$c\" \"$2\"; done; kill \"-$2\" \"$1\" 2>/dev/null; kill -CONT \"$1\" 2>/dev/null; }",
            launch,
            "p=$!",
            "n=0; w=0; gone=0",
            "while kill -0 \"$p\" 2>/dev/null; do",
            // Also stops when the app that started it has gone, so no scan runs on unseen.
            owner.map { "  w=$((w+1)); if [ \"$w\" -ge 20 ]; then w=0; /bin/ps -p \($0) >/dev/null 2>&1 || gone=1; fi" } ?? "  :",
            "  if [ -e \"$st\" ] || [ \"$gone\" = 1 ]; then",
            "    if [ \"$n\" -eq 0 ]; then kt \"$p\" TERM; fi",
            "    n=$((n+1))",
            "    if [ \"$n\" -ge 20 ]; then kt \"$p\" KILL; fi",
            "  fi",
            "  sleep 0.1",
            "done",
            "wait \"$p\"",
            "r=$?",
            "settle",
            "exit \"$r\"",
        ]
        return lines.joined(separator: "\n")
    }
}

// MARK: - Tailing

/// Reads what has been appended to the output file and yields it as text, never
/// splitting a UTF-8 character across two chunks. Used from one task at a time.
final class OutputTail: @unchecked Sendable {
    private let url: URL
    private let continuation: AsyncStream<RunEvent>.Continuation
    private var handle: FileHandle?
    private var pending = Data()
    private(set) var started = false

    init(url: URL, continuation: AsyncStream<RunEvent>.Continuation) {
        self.url = url
        self.continuation = continuation
    }

    func markStarted() {
        guard !started else { return }
        started = true
        continuation.yield(.started(outputURL: url))
    }

    func poll(final: Bool) {
        if handle == nil { handle = try? FileHandle(forReadingFrom: url) }
        if let data = try? handle?.readToEnd(), !data.isEmpty {
            pending.append(data)
        }
        if !pending.isEmpty {
            let cut = final ? pending.count : Self.completePrefixLength(of: pending)
            if cut > 0 {
                let text = String(decoding: pending.prefix(cut), as: UTF8.self)
                pending.removeFirst(cut)
                markStarted()
                continuation.yield(.output(text))
            }
        }
        if final {
            try? handle?.close()
            handle = nil
        }
    }

    /// Length of the longest prefix that does not end inside a multi-byte character.
    static func completePrefixLength(of data: Data) -> Int {
        let count = data.count
        let base = data.startIndex
        var back = 1
        while back <= min(4, count) {
            let byte = data[base + count - back]
            if byte & 0xC0 == 0x80 {          // continuation byte: keep looking for the lead
                back += 1
                continue
            }
            let needed: Int
            if byte & 0x80 == 0 { needed = 1 }
            else if byte & 0xE0 == 0xC0 { needed = 2 }
            else if byte & 0xF0 == 0xE0 { needed = 3 }
            else if byte & 0xF8 == 0xF0 { needed = 4 }
            else { needed = 1 }               // invalid lead: let lossy decoding handle it
            return back < needed ? count - back : count
        }
        return count
    }
}

// MARK: - Elevators

/// Result of a finished child process.
struct ProcessResult: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
}

/// Runs a tool to completion without blocking a cooperative thread. Cancelling the task
/// terminates the tool.
func runProcess(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    let box = ProcessBox(process)

    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try box.process.run()
                } catch {
                    continuation.resume(throwing: ElevationError.failed("Could not start \(executable): \(error.localizedDescription)"))
                    return
                }
                // Read stderr on a second thread so neither pipe can fill up and stall the tool.
                let group = DispatchGroup()
                var errData = Data()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                box.process.waitUntilExit()
                continuation.resume(returning: ProcessResult(
                    status: box.process.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errData, as: UTF8.self)
                ))
            }
        }
    } onCancel: {
        if box.process.isRunning { box.process.terminate() }
    }
}

private final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
}

/// Runs the command as root through the macOS administrator password prompt:
/// `do shell script "…" with administrator privileges`.
public struct OsascriptElevator: Elevating {
    /// `false` only in tests, to exercise the AppleScript quoting without a prompt.
    let administrator: Bool
    static let exitMarker = "sweep-exit:"
    public static let prompt = "Orbit needs your password to run your malware script as administrator."

    public init() { self.administrator = true }
    init(administrator: Bool) { self.administrator = administrator }

    /// Cancelling the task terminates `osascript`, which takes its password prompt with it.
    public var presentsPrompt: Bool { administrator }

    /// Escapes a string for an AppleScript string literal (without the surrounding quotes).
    public static func appleScriptEscape(_ string: String) -> String {
        var out = ""
        out.reserveCapacity(string.count + 16)
        for character in string {
            switch character {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\r\n": out += "\\r\\n"
            case "\t": out += "\\t"
            default: out.append(character)
            }
        }
        return out
    }

    /// The AppleScript source. `do shell script` turns a non-zero exit into an error and
    /// loses the status, so the command runs in a subshell and its status is printed.
    public static func appleScript(shellCommand: String, administrator: Bool = true) -> String {
        let wrapped = "(\n\(shellCommand)\n)\necho \"\(exitMarker)$?\""
        var source = "do shell script \"\(appleScriptEscape(wrapped))\""
        if administrator {
            source += " with prompt \"\(appleScriptEscape(prompt))\" with administrator privileges"
        }
        return source
    }

    public func runElevated(shellCommand: String) async throws -> Int32 {
        let source = Self.appleScript(shellCommand: shellCommand, administrator: administrator)
        let result = try await runProcess("/usr/bin/osascript", ["-e", source])
        try Task.checkCancellation()

        if result.status != 0 {
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("(-128)") || message.localizedCaseInsensitiveContains("user canceled") {
                throw ElevationError.cancelled
            }
            throw ElevationError.failed(message.isEmpty ? "osascript exited with status \(result.status)" : message)
        }
        // `do shell script` returns the command's output with line endings as CR.
        let lines = result.stdout.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
        guard let last = lines.last(where: { $0.hasPrefix(Self.exitMarker) }),
              let status = Int32(last.dropFirst(Self.exitMarker.count).trimmingCharacters(in: .whitespaces))
        else {
            throw ElevationError.failed("The script's exit status could not be read")
        }
        return status
    }
}

/// Runs `/bin/sh -c <command>` as the current user, with no prompt. For Scan and
/// Dry-run without a password; `ScriptRunner` refuses `.clean` with it.
public struct DirectElevator: Elevating {
    public init() {}
    public var allowsClean: Bool { false }

    public func runElevated(shellCommand: String) async throws -> Int32 {
        let result = try await runProcess("/bin/sh", ["-c", shellCommand])
        try Task.checkCancellation()
        return result.status
    }
}
