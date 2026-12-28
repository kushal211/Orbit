import Foundation

/// What the user asked Sweep to do.
///
/// Script flags: `.scan` → `--scan`, `.clean` → `--clean`, `.dryRun` → `--dry-run`.
/// `.scanAndClean` is two runs (a scan, then a clean if the scan was not clean) and has
/// no flag of its own.
public enum RunMode: String, Codable, CaseIterable, Sendable {
    case scan, scanAndClean, clean, dryRun

    /// The script flag for a single run, or `nil` for `.scanAndClean`.
    public var scriptFlag: String? {
        switch self {
        case .scan: return "--scan"
        case .clean: return "--clean"
        case .dryRun: return "--dry-run"
        case .scanAndClean: return nil
        }
    }
}

/// Status of one result line. "Worst" is the maximum.
///
/// `.info` is an unmarked line or a `---` divider line: it carries no verdict of its own.
public enum LineStatus: Int, Comparable, Codable, Sendable {
    case pass, info, skipped, warning, hit

    public static func < (lhs: LineStatus, rhs: LineStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Worst status of a set of lines.
    ///
    /// Marked lines (✅ ⏭ ⚠️ ❌) decide the result. Unmarked `.info` lines only decide it
    /// when there is no marked line at all, so a section made of a `--- user ---` divider
    /// and two ✅ lines is `.pass`, not `.info`. No lines at all is `.pass`.
    public static func worst<S: Sequence>(of lines: S) -> LineStatus where S.Element == ResultLine {
        var worstMarked: LineStatus?
        var sawInfo = false
        for line in lines {
            if line.status == .info {
                sawInfo = true
            } else if let current = worstMarked {
                worstMarked = max(current, line.status)
            } else {
                worstMarked = line.status
            }
        }
        if let worstMarked { return worstMarked }
        return sawInfo ? .info : .pass
    }

    /// Sort rank for "worst first" ordering, where `.pass` and `.info` tie.
    public var severity: Int {
        switch self {
        case .pass, .info: return 0
        case .skipped: return 1
        case .warning: return 2
        case .hit: return 3
        }
    }
}

/// One result line of a section, with the indented detail lines printed under it.
public struct ResultLine: Identifiable, Hashable, Sendable {
    public let id: Int
    public var status: LineStatus
    public var text: String
    public var details: [String]

    public init(id: Int, status: LineStatus, text: String, details: [String] = []) {
        self.id = id
        self.status = status
        self.text = text
        self.details = details
    }
}

/// A scan check (`===== [N] title =====`) or a clean step (`===== STEP n/N — title =====`).
public enum SectionKind: Hashable, Sendable {
    case check(number: Int)
    case step(index: Int, total: Int)
}

public struct ReportSection: Identifiable, Hashable, Sendable {
    public let id: Int
    public var kind: SectionKind
    public var title: String
    public var lines: [ResultLine]
    /// Worst line (see `LineStatus.worst(of:)`); `.pass` if empty.
    public var status: LineStatus

    public init(id: Int, kind: SectionKind, title: String, lines: [ResultLine] = [], status: LineStatus? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.lines = lines
        self.status = status ?? LineStatus.worst(of: lines)
    }

    /// The check number, for `.check` sections.
    public var checkNumber: Int? {
        if case .check(let number) = kind { return number }
        return nil
    }

    public var isCheck: Bool {
        if case .check = kind { return true }
        return false
    }

    public var isStep: Bool {
        if case .step = kind { return true }
        return false
    }
}

/// What the script concluded.
///
/// `.clean` and `.threats` only ever come from the script's own verdict line. `.preview`
/// is a dry-run (which prints no verdict). `.unknown` is everything else: a stopped,
/// killed or crashed run. A report is never `.clean` without a `✅ CLEAN` line.
public enum Verdict: String, Codable, Sendable {
    case clean, threats, preview, unknown
}

/// Counts of result lines by marker: ✅ passed, ⚠️ review, ⏭ skipped, ❌ hits.
public struct Tally: Hashable, Codable, Sendable {
    public var passed, review, skipped, hits: Int

    public init(passed: Int = 0, review: Int = 0, skipped: Int = 0, hits: Int = 0) {
        self.passed = passed
        self.review = review
        self.skipped = skipped
        self.hits = hits
    }

    public init<S: Sequence>(sections: S) where S.Element == ReportSection {
        self.init()
        for section in sections {
            for line in section.lines { count(line.status) }
        }
    }

    public mutating func count(_ status: LineStatus) {
        switch status {
        case .pass: passed += 1
        case .warning: review += 1
        case .skipped: skipped += 1
        case .hit: hits += 1
        case .info: break
        }
    }

    public var total: Int { passed + review + skipped + hits }
}

/// The parsed form of one run's log. When a log file holds several runs (old interactive
/// sessions), the report describes the last one.
public struct ScanReport: Sendable, Equatable {
    /// `.scan`, `.clean` or `.dryRun`, as detected from the log.
    public var kind: RunMode
    public var startedAt: Date?
    public var logPath: String?
    public var scope: String?
    /// From `running as : root` in the SCOPE block. `nil` when the log has no such line.
    public var runningAsRoot: Bool?
    public var scopeBlock: [String]
    public var sections: [ReportSection]
    public var verdict: Verdict
    public var verdictText: String?
    /// Any line containing "INCOMPLETE", or any skipped (⏭) line.
    public var isIncomplete: Bool
    public var tally: Tally
    /// Warnings the script printed before its first check or step (⚠️ / ❌ lines with
    /// their indented detail), for example "Could not determine the login user … the
    /// verdict will be MEANINGLESS". Empty for almost every run.
    public var preamble: [String] = []

    public init(
        kind: RunMode = .scan,
        startedAt: Date? = nil,
        logPath: String? = nil,
        scope: String? = nil,
        runningAsRoot: Bool? = nil,
        scopeBlock: [String] = [],
        sections: [ReportSection] = [],
        verdict: Verdict = .unknown,
        verdictText: String? = nil,
        isIncomplete: Bool = false,
        tally: Tally = Tally()
    ) {
        self.kind = kind
        self.startedAt = startedAt
        self.logPath = logPath
        self.scope = scope
        self.runningAsRoot = runningAsRoot
        self.scopeBlock = scopeBlock
        self.sections = sections
        self.verdict = verdict
        self.verdictText = verdictText
        self.isIncomplete = isIncomplete
        self.tally = tally
    }

    /// Sections of kind `.check`, in log order.
    public var checkSections: [ReportSection] { sections.filter(\.isCheck) }
    /// Sections of kind `.step`, in log order.
    public var stepSections: [ReportSection] { sections.filter(\.isStep) }
}
