import Foundation

struct CommandResult: Sendable {
    var status: Int32
    var output: String
    var errorText: String
    var timedOut = false
    var ok: Bool { status == 0 && !timedOut }
}

/// Runs a tool with an argument array. Tests replace it so no real command runs.
protocol CommandRunning: Sendable {
    func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult
}

struct ProcessRunner: CommandRunning {
    func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult {
        let job = Job()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                DispatchQueue.global(qos: .utility).async { c.resume(returning: job.run(tool, arguments, timeout: timeout)) }
            }
        } onCancel: { job.stop() }
    }

    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var stopped = false, expired = false

        func stop() {
            lock.lock(); stopped = true; let p = process; lock.unlock()
            if let p, p.isRunning { p.terminate() }
        }

        func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) -> CommandResult {
            let p = Process(), out = Pipe(), err = Pipe()
            p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments
            p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
            lock.lock()
            if stopped { lock.unlock(); return CommandResult(status: -1, output: "", errorText: "Stopped.") }
            do { try p.run() } catch { lock.unlock(); return CommandResult(status: -1, output: "", errorText: error.localizedDescription) }
            process = p
            lock.unlock()

            // Both pipes are drained while the tool runs, so a chatty tool cannot block.
            let a = Drain(out.fileHandleForReading), b = Drain(err.fileHandleForReading)
            let watchdog = DispatchWorkItem { [self] in
                lock.lock(); expired = true; lock.unlock()
                p.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
            p.waitUntilExit()
            watchdog.cancel()
            let o = a.finish(), e = b.finish()
            lock.lock(); let late = expired, cancelled = stopped; lock.unlock()
            return CommandResult(status: cancelled ? -1 : p.terminationStatus, output: o, errorText: e, timedOut: late)
        }
    }

    /// Collects a pipe on its own queue. Does not wait forever if a grandchild keeps the pipe open.
    private final class Drain: @unchecked Sendable {
        private let lock = NSLock(), done = DispatchSemaphore(value: 0), handle: FileHandle
        private var data = Data()
        init(_ h: FileHandle) {
            handle = h
            h.readabilityHandler = { [self] f in
                let d = f.availableData
                if d.isEmpty { f.readabilityHandler = nil; done.signal(); return }
                lock.lock(); data.append(d); lock.unlock()
            }
        }
        func finish() -> String {
            if done.wait(timeout: .now() + 2) == .timedOut { handle.readabilityHandler = nil }
            lock.lock(); defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
