import Foundation

// Deep scan: the user's own malware script, run from Protection. These types carry its results to the interface.

public enum DeepMode: String, Codable, Sendable, CaseIterable {
    /// Read-only, as the current user. Checks that need root are skipped by the script.
    case scan
    /// Read-only, as administrator. All checks.
    case adminScan
    /// Lists what a clean would do and changes nothing.
    case preview
    /// Deletes permanently, as administrator.
    case clean

    public var isReadOnly: Bool { self != .clean }
    public var needsPassword: Bool { self == .adminScan || self == .clean }
}

public enum DeepVerdict: String, Codable, Sendable {
    /// The script said clean, ended normally and skipped nothing.
    case clean
    /// The script said clean but could not run every check.
    case incomplete
    case problems, preview, stopped
    /// No verdict that can be trusted.
    case unknown
}

public enum DeepStatus: Int, Codable, Sendable { case pass, info, skipped, warning, hit }

public struct DeepLine: Identifiable, Hashable, Sendable {
    public let id: Int
    public var status: DeepStatus, text: String, details: [String]
    public init(id: Int, status: DeepStatus, text: String, details: [String] = []) { self.id = id; self.status = status; self.text = text; self.details = details }
}
/// One check of a scan, or one step of a clean or preview.
public struct DeepSection: Identifiable, Hashable, Sendable {
    public let id: Int
    public var title: String, status: DeepStatus, lines: [DeepLine]
    public init(id: Int, title: String, status: DeepStatus, lines: [DeepLine]) { self.id = id; self.title = title; self.status = status; self.lines = lines }
}
public struct DeepGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String, subtitle: String, symbol: String, status: DeepStatus, sections: [DeepSection]
    public init(id: String, title: String, subtitle: String, symbol: String, status: DeepStatus, sections: [DeepSection]) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.symbol = symbol; self.status = status; self.sections = sections
    }
    public func count(_ s: DeepStatus) -> Int { sections.reduce(0) { $0 + $1.lines.filter { $0.status == s }.count } }
}
public struct DeepReport: Hashable, Sendable {
    public var mode: DeepMode, verdict: DeepVerdict, date: Date, groups: [DeepGroup]
    /// Warnings printed before the first check, which can make the whole result unreliable.
    public var warnings: [String]
    /// Orbit could not read private folders, so the script may have passed over them without saying so.
    public var lackedAccess = false
    /// The folder of the file checks. Nil means the home folder.
    public var scope: String?
    public var logURL: URL?
    public init(mode: DeepMode, verdict: DeepVerdict, date: Date, groups: [DeepGroup], warnings: [String] = [], logURL: URL? = nil) {
        self.mode = mode; self.verdict = verdict; self.date = date; self.groups = groups; self.warnings = warnings; self.logURL = logURL
    }
    public func count(_ s: DeepStatus) -> Int { groups.reduce(0) { $0 + $1.count(s) } }
}
/// One log in the history.
public struct DeepRun: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL, date: Date, mode: DeepMode, verdict: DeepVerdict
    /// Results the script marks as worth a look without failing the scan.
    public let warnings: Int
    /// Nil means the home folder.
    public let scope: String?
    public init(url: URL, date: Date, mode: DeepMode, verdict: DeepVerdict, warnings: Int = 0, scope: String? = nil) {
        self.url = url; self.date = date; self.mode = mode; self.verdict = verdict; self.warnings = warnings; self.scope = scope
    }
    public var isProblem: Bool { verdict == .problems || verdict == .unknown }
}
public struct DeepProgress: Hashable, Sendable {
    public var done: Int, total: Int, step: String, line: String?
    public init(done: Int, total: Int, step: String, line: String? = nil) { self.done = done; self.total = total; self.step = step; self.line = line }
    public var fraction: Double { total > 0 ? min(Double(done) / Double(total), 1) : 0 }
}
/// Ends with exactly one of finished, cancelled or failed.
public enum DeepEvent: Sendable, Equatable {
    /// The script is running; any password prompt was answered.
    case started
    case progress(DeepProgress)
    case finished(DeepReport)
    /// The password prompt was dismissed. Nothing ran.
    case cancelled
    /// Nothing ran.
    case failed(String)
}

public enum DeepScriptState: Equatable, Sendable {
    /// No script is chosen. The suggestion exists on disk.
    case none(suggestion: URL?)
    case missing(URL)
    /// The script, or the guard file it installs, is not the version the user approved.
    case changed(URL)
    case ready(URL, approved: Date)
    public var isReady: Bool { if case .ready = self { true } else { false } }
}

public struct DeepSchedule: Codable, Equatable, Sendable {
    public enum Frequency: String, Codable, CaseIterable, Sendable { case off, hourly, daily, weekly, monthly }
    public var frequency: Frequency, hour: Int, minute: Int
    /// 0 is Sunday.
    public var weekday: Int
    /// 1 to 28.
    public var day: Int
    public init(frequency: Frequency = .off, hour: Int = 11, minute: Int = 30, weekday: Int = 1, day: Int = 1) {
        self.frequency = frequency; self.hour = hour; self.minute = minute; self.weekday = weekday; self.day = day
    }
}

/// The newest scan or clean with a result, for Smart Care and the menu bar.
public struct DeepLast: Codable, Equatable, Sendable {
    public var date: Date, verdict: DeepVerdict, problems: Int
    public var warnings: Int?, scope: String?
    public init(date: Date, verdict: DeepVerdict, problems: Int, warnings: Int = 0, scope: String? = nil) {
        self.date = date; self.verdict = verdict; self.problems = problems; self.warnings = warnings; self.scope = scope
    }
    /// Problems stay until a scan that looked at the same places, or more, ends with a result.
    public func isSettled(by new: DeepLast) -> Bool {
        guard verdict == .problems, new.verdict != .problems else { return true }
        guard new.verdict != .unknown else { return false }
        guard let wide = new.scope else { return true }
        guard let mine = scope else { return false }
        return mine == wide || mine.hasPrefix(wide.hasSuffix("/") ? wide : wide + "/")
    }
    /// For example "nothing detected, 2 warnings, only in ~/Projects".
    public var summary: String {
        var s = switch verdict {
        case .clean: "nothing detected"
        case .incomplete: "nothing detected, but some checks were not complete"
        case .problems: problems > 0 ? "\(problems) \(problems == 1 ? "problem" : "problems") found" : "problems found"
        case .preview, .stopped, .unknown: "it ended without a result"
        }
        if let w = warnings, w > 0 { s += ", \(w) \(w == 1 ? "warning" : "warnings")" }
        if let scope { s += ", only in \((scope as NSString).abbreviatingWithTildeInPath)" }
        return s
    }

    public static let key = "deep.last"
    public static func read(_ d: UserDefaults) -> DeepLast? { d.data(forKey: key).flatMap { try? JSONDecoder().decode(DeepLast.self, from: $0) } }
    public func write(_ d: UserDefaults) { d.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}

public protocol DeepScanning: Sendable {
    func state() -> DeepScriptState
    /// Remembers the script and its exact contents. Throws a readable reason when it does not look like the right kind of script.
    func approve(_ script: URL) throws
    func forget()
    /// The folder for the file checks. Nil means the home folder.
    var scope: URL? { get }
    func setScope(_ folder: URL?)
    var schedule: DeepSchedule { get }
    func setSchedule(_ s: DeepSchedule)
    var last: DeepLast? { get }
    /// A clean may start only after a finished preview of the same script and folder.
    var canClean: Bool { get }
    func run(_ mode: DeepMode) -> AsyncStream<DeepEvent>
    /// Stops anything except a clean that has begun. Takes a password prompt away in every mode.
    /// Returns false when a clean goes on.
    @discardableResult func stop() -> Bool
    func history() async -> [DeepRun]
    func report(for run: DeepRun) async -> DeepReport?
}
