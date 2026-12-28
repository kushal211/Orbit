import Foundation
@testable import MonitorKit

/// Records commands and answers from a script. No real tool runs.
final class FakeRunner: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String]] = []
    private let answer: @Sendable ([String]) -> CommandResult
    init(_ answer: @escaping @Sendable ([String]) -> CommandResult = { _ in CommandResult(status: 0, output: "", errorText: "") }) { self.answer = answer }
    var calls: [[String]] { lock.withLock { log } }
    func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult {
        let c = [tool] + arguments
        lock.withLock { log.append(c) }
        return answer(c)
    }
}

/// Imitates the parts of launchctl that Orbit uses.
final class FakeLaunchd: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    var loaded: Set<String>, off: [String: Bool], log: [[String]] = []
    init(loaded: Set<String>, off: [String: Bool]) { self.loaded = loaded; self.off = off }
    var changes: [[String]] { lock.withLock { log.filter { !["list", "print-disabled", "print"].contains($0.dropFirst().first ?? "") } } }
    func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult {
        lock.withLock {
            log.append([tool] + arguments)
            func ok(_ s: String = "") -> CommandResult { CommandResult(status: 0, output: s, errorText: "") }
            guard tool == "/bin/launchctl" else { return CommandResult(status: 1, output: "", errorText: "no") }
            let label = String(arguments.last!.split(separator: "/").last!)
            switch arguments[0] {
            case "list": return ok("PID\tStatus\tLabel\n" + loaded.map { "-\t0\t\($0)\n" }.joined())
            case "print-disabled": return ok("disabled services = {\n" + off.map { "\t\t\"\($0.key)\" => \($0.value ? "disabled" : "enabled")\n" }.joined() + "}")
            case "disable": off[label] = true; return ok()
            case "enable": off[label] = false; return ok()
            case "bootout": loaded.remove(label); return ok()
            case "bootstrap": loaded.insert(String(label.dropLast(6))); return ok()
            default: return CommandResult(status: 113, output: "", errorText: "Could not find service")
            }
        }
    }
}

struct TempFolder: ~Copyable {
    let url: URL
    init() throws {
        url = URL(fileURLWithPath: realpathString(NSTemporaryDirectory())).appendingPathComponent("OrbitMonitorTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func folder(_ p: String) throws -> URL {
        let u = url.appendingPathComponent(p)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}
func realpathString(_ p: String) -> String {
    guard let r = realpath(p, nil) else { return p }
    defer { free(r) }
    return String(cString: r)
}
