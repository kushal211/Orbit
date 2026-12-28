import Foundation

struct ToolResult: Sendable { let status: Int32, output: Data, error: String, timedOut: Bool }

/// Runs a system tool with an argument array. Output is drained while it runs, and it is stopped on timeout or cancellation.
enum Tool {
    static func run(_ tool: String, _ arguments: [String], environment: [String: String] = [:], timeout: TimeInterval) async throws -> ToolResult {
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                DispatchQueue.global(qos: .userInitiated).async {
                    c.resume(with: Result { try box.run(tool, arguments, environment, timeout) })
                }
            }
        } onCancel: { box.stop() }
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock(), process = Process()
        private var stopped = false, expired = false

        func stop() {
            lock.lock(); defer { lock.unlock() }
            stopped = true
            if process.isRunning { process.terminate() }
        }
        private func expire() {
            lock.lock(); expired = true; lock.unlock()
            stop()
        }
        func run(_ tool: String, _ arguments: [String], _ environment: [String: String], _ timeout: TimeInterval) throws -> ToolResult {
            let out = Pipe(), err = Pipe()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            process.standardOutput = out; process.standardError = err; process.standardInput = FileHandle.nullDevice
            lock.lock()
            if stopped { lock.unlock(); throw CancellationError() }
            do { try process.run() } catch { lock.unlock(); throw error }
            lock.unlock()
            let timer = DispatchWorkItem { [weak self] in self?.expire() }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            defer { timer.cancel() }
            let group = DispatchGroup(), errors = Bytes()
            DispatchQueue.global().async(group: group) { errors.data = err.fileHandleForReading.readDataToEndOfFile() }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            group.wait()
            process.waitUntilExit()
            return ToolResult(status: process.terminationStatus, output: data, error: String(decoding: errors.data, as: UTF8.self), timedOut: expired)
        }
    }
    private final class Bytes: @unchecked Sendable { var data = Data() }
}
