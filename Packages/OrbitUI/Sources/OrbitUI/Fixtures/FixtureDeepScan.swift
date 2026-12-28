import OrbitCore
import Foundation

/// Sample deep scans for tests and pictures. It runs nothing.
public final class FixtureDeepScan: DeepScanning, @unchecked Sendable {
    public var script: DeepScriptState, result: DeepReport, delay: Duration, runs: [DeepRun], approvalError: Error?
    public private(set) var started: [DeepMode] = [], canClean = false, scope: URL?, schedule = DeepSchedule(frequency: .daily), last: DeepLast?
    private var stopped = false

    public init(script: DeepScriptState = .ready(FixtureDeepScan.url, approved: FixtureDeepScan.day), result: DeepReport = FixtureDeepScan.incomplete, delay: Duration = .zero, runs: [DeepRun] = FixtureDeepScan.history, last: DeepLast? = nil) {
        self.script = script; self.result = result; self.delay = delay; self.runs = runs; self.last = last
    }
    public static let url = URL(fileURLWithPath: "/Users/Shared/scripts/scan-and-clean-malware.sh"), day = Date(timeIntervalSince1970: 1_798_000_000)

    public func state() -> DeepScriptState { script }
    public func approve(_ u: URL) throws { if let approvalError { throw approvalError }; script = .ready(u, approved: Self.day); canClean = false }
    public func forget() { script = .none(suggestion: nil) }
    public func setScope(_ f: URL?) { scope = f; canClean = false }
    public func setSchedule(_ s: DeepSchedule) { schedule = s }
    /// Set to keep a clean at its password prompt.
    public var holdsPrompt = false
    @discardableResult public func stop() -> Bool { stopped = true; return true }
    public func history() async -> [DeepRun] { runs }
    public func report(for run: DeepRun) async -> DeepReport? { result }
    public func run(_ mode: DeepMode) -> AsyncStream<DeepEvent> {
        started.append(mode); stopped = false; canClean = false
        return AsyncStream { out in
            Task {
                while holdsPrompt, mode.needsPassword, !stopped { try? await Task.sleep(for: .milliseconds(10)) }
                if holdsPrompt, mode.needsPassword { out.yield(.cancelled); out.finish(); return }
                out.yield(.started)
                for i in 0..<23 where delay > .zero && !stopped { out.yield(.progress(DeepProgress(done: i, total: 23, step: "Infected Xcode projects", line: "~/Projects/Harbor/Harbor.xcodeproj"))); try? await Task.sleep(for: delay) }
                var r = mode == .preview ? Self.preview : result
                r.mode = mode; if stopped { r.verdict = .stopped }
                canClean = mode == .preview && !stopped
                if mode != .preview, !stopped { last = DeepLast(date: Self.day, verdict: r.verdict, problems: r.count(.hit)) }
                out.yield(.finished(r)); out.finish()
            }
        }
    }

    private static func section(_ id: Int, _ title: String, _ s: DeepStatus, _ text: String, _ details: [String] = []) -> DeepSection { DeepSection(id: id, title: title, status: s, lines: [DeepLine(id: id * 100, status: s, text: text, details: details)]) }
    private static let calm = [
        DeepGroup(id: "projects", title: "Projects & build scripts", subtitle: "Xcode projects, Gradle scripts and git hooks", symbol: "hammer.fill", status: .warning, sections: [
            section(8, "Infected Xcode project.pbxproj", .pass, "0 infected projects"), section(24, "Gradle init scripts", .warning, "Gradle injection guard is not installed")]),
        DeepGroup(id: "persistence", title: "Persistence", subtitle: "Launch agents, cron jobs and login hooks", symbol: "arrow.triangle.2.circlepath", status: .pass, sections: [
            section(1, "Malicious LaunchDaemons and Agents", .pass, "None found"), section(11, "Cron jobs", .pass, "None found")]),
    ]
    public static let clean = DeepReport(mode: .adminScan, verdict: .clean, date: day, groups: calm, logURL: url)
    public static let incomplete = DeepReport(mode: .scan, verdict: .incomplete, date: day, groups: [
        DeepGroup(id: "shell", title: "Shell & system access", subtitle: "Shell startup files and sudo rules", symbol: "terminal.fill", status: .skipped, sections: [section(15, "sudoers NOPASSWD entries", .skipped, "Skipped, needs administrator rights")]),
    ] + calm, logURL: url)
    public static let problems = DeepReport(mode: .scan, verdict: .problems, date: day, groups: [
        DeepGroup(id: "payloads", title: "Payloads & live activity", subtitle: "Payload stores, droppers and running implants", symbol: "bolt.horizontal.fill", status: .hit, sections: [
            section(7, "Droppers in /tmp", .hit, "Dropper found", ["/tmp/sample-dropper", "created today at 09:12"]), section(4, "Live implant processes", .pass, "None running")]),
    ] + calm, logURL: url)
    public static let preview = DeepReport(mode: .preview, verdict: .preview, date: day, groups: [
        DeepGroup(id: "steps", title: "What a clean would do", subtitle: "3 steps", symbol: "list.bullet", status: .info, sections: [
            section(1, "Remove malicious LaunchDaemons and Agents", .pass, "None found"), section(2, "Remove droppers", .info, "$ rm -f '/tmp/sample-dropper'"), section(3, "Check again", .info, "Not part of a preview")]),
    ], logURL: url)
    public static let history: [DeepRun] = [(0, DeepMode.scan, DeepVerdict.incomplete), (1, .preview, .preview), (2, .scan, .problems), (3, .adminScan, .clean), (4, .scan, .unknown), (5, .scan, .clean)].map { i, m, v in
        DeepRun(url: URL(fileURLWithPath: "/Users/Shared/scripts/log/\(i).txt"), date: day.addingTimeInterval(Double(-i) * 86_400), mode: m, verdict: v)
    }
}
