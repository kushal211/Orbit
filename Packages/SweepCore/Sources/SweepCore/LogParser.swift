import Foundation

/// Turns the scanner's log text into a `ScanReport`.
///
/// The parser is incremental: feed it text in chunks of any size with `consume(_:)` while
/// a run is in progress, and read `report` at any time. Only complete lines are parsed; a
/// trailing partial line is buffered until its newline arrives or `finish()` is called.
///
/// Rules that protect the verdict:
/// - `.clean` and `.threats` come only from the script's own `===== ✅ CLEAN` /
///   `===== ❌ NOT CLEAN` line. No verdict line means `.unknown` (or `.preview` for a
///   dry-run), never `.clean`.
/// - A log file can hold several runs (old interactive sessions; a clean followed by its
///   re-verify scan). A new run discards the previous run's sections and verdict, so the
///   report always describes the last run. The re-verify scan inside a clean run is part
///   of that clean run: its steps are kept and its verdict is the run's verdict.
public struct LogParser {
    private var pending = ""
    private var out = ScanReport()
    private var nextID = 0
    private var currentIndex: Int?
    private var lastLineIndent: Int?
    private var inScopeBlock = false
    private var sawDryRun = false
    private var sawStep = false
    private var seenVerdict: Verdict?
    private var inPreambleWarning = false

    /// The most recent non-empty complete line, trimmed. For the live ticker.
    public private(set) var lastDetailLine: String?

    public init() {}

    // MARK: Feeding

    /// Feed more log text. Chunk boundaries may fall anywhere, including mid-line.
    public mutating func consume(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        // Fast path: no newline in this chunk, so no line can have completed.
        guard chunk.utf8.contains(0x0A) else {
            pending += chunk
            return
        }
        let text = pending.isEmpty ? chunk : pending + chunk
        var start = text.startIndex
        while let newline = text.utf8[start...].firstIndex(of: 0x0A) {
            process(String(text[start..<newline]))
            start = text.utf8.index(after: newline)
        }
        pending = String(text[start...])
    }

    /// Flush a buffered partial last line. Call when the run has ended or the whole file
    /// has been read. Safe to call more than once.
    public mutating func finish() {
        guard !pending.isEmpty else { return }
        let line = pending
        pending = ""
        process(line)
    }

    // MARK: Output

    public var report: ScanReport { out }

    /// The section currently being filled, or `nil` before the first one and after a verdict.
    public var currentSection: ReportSection? {
        currentIndex.map { out.sections[$0] }
    }

    public static func parse(_ text: String) -> ScanReport {
        var parser = LogParser()
        parser.consume(text)
        parser.finish()
        return parser.report
    }

    /// Reads and parses a log file. Invalid UTF-8 (a file caught mid-write) is tolerated.
    public static func parse(contentsOf url: URL) throws -> ScanReport {
        let data = try Data(contentsOf: url)
        return parse(String(decoding: data, as: UTF8.self))
    }

    // MARK: Line handling

    private mutating func process(_ rawLine: String) {
        var raw = rawLine
        if raw.hasSuffix("\r") { raw.removeLast() }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { lastDetailLine = trimmed }

        if raw.hasPrefix("===== ") {
            inScopeBlock = false
            inPreambleWarning = false
            handleHeader(Self.headerBody(raw))
            return
        }
        if raw.hasPrefix("====") {
            // Menu chrome from old interactive sessions ("============ scan-and-clean…").
            closeSection()
            inScopeBlock = false
            return
        }
        if raw.hasPrefix("*** DRY RUN") {
            beginRun()
            sawDryRun = true
            refreshDerived()
            return
        }
        if raw.hasPrefix("----- SCOPE") {
            if hasContent && !currentIsStep { beginRun() }
            inScopeBlock = true
            out.scopeBlock = [raw]
            return
        }
        if inScopeBlock {
            out.scopeBlock.append(raw)
            if raw.hasPrefix("-----") {
                inScopeBlock = false
            } else {
                readScopeBlockLine(trimmed)
            }
            return
        }
        if trimmed.isEmpty { return }
        if raw.contains("INCOMPLETE") { out.isIncomplete = true }

        // Old format: "System user : sam    file-scan scope : /Users/sam".
        if let scope = Self.oldFormatScope(in: raw) {
            out.scope = scope
            return
        }

        guard let index = currentIndex else {
            // Text outside any section. Before the first check or step the script prints
            // its own warnings here (no login user, log not writable): keep those.
            if out.sections.isEmpty, seenVerdict == nil {
                let indented = raw.first == " " || raw.first == "\t"
                if !indented, let (status, _) = Self.marked(trimmed), status == .warning || status == .hit {
                    out.preamble.append(trimmed)
                    inPreambleWarning = true
                } else if indented, inPreambleWarning {
                    out.preamble.append(trimmed)
                } else {
                    inPreambleWarning = false
                }
            }
            return
        }

        let indent = raw.prefix { $0 == " " || $0 == "\t" }.count
        if let (status, text) = Self.marked(trimmed) {
            appendLine(status: status, text: text, indent: indent, to: index)
            out.tally.count(status)
            if status == .skipped { out.isIncomplete = true }
        } else if trimmed.hasPrefix("---") {
            let text = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "- "))
            appendLine(status: .info, text: text.isEmpty ? trimmed : text, indent: indent, to: index)
        } else if let lastIndent = lastLineIndent, indent > lastIndent, !out.sections[index].lines.isEmpty {
            out.sections[index].lines[out.sections[index].lines.count - 1].details.append(trimmed)
        } else {
            appendLine(status: .info, text: trimmed, indent: indent, to: index)
        }
    }

    private mutating func handleHeader(_ body: String) {
        if body.hasPrefix("log started ") {
            readLogStarted(String(body.dropFirst("log started ".count)))
            return
        }
        if body.hasPrefix("malware scan @") {
            // Inside a clean run's last step this is the re-verify scan: keep the steps.
            // Anywhere else it starts a new run.
            if hasContent && !currentIsStep { beginRun() }
            return
        }
        if body.hasPrefix("✅ CLEAN") {
            setVerdict(.clean, text: body)
            return
        }
        if body.hasPrefix("❌ NOT CLEAN") {
            setVerdict(.threats, text: body)
            return
        }
        if let (number, title) = Self.checkHeader(body) {
            // The script prints its verdict after the last check. A "verdict" followed by
            // another check was not the verdict (a file name echoed into the output can
            // forge such a line), so it does not count.
            if seenVerdict != nil {
                seenVerdict = nil
                out.verdictText = nil
                refreshDerived()
            }
            openSection(kind: .check(number: number), title: title)
            return
        }
        if let (stepIndex, total, title) = Self.stepHeader(body) {
            if stepIndex == 1 && hasContent { beginRun() }
            sawStep = true
            // A verdict printed before these steps belongs to an earlier scan.
            seenVerdict = nil
            out.verdictText = nil
            openSection(kind: .step(index: stepIndex, total: total), title: title)
            refreshDerived()
            return
        }
        // "NEXT STEPS" and anything else: ends the current section.
        closeSection()
    }

    // MARK: State changes

    private var hasContent: Bool { !out.sections.isEmpty || seenVerdict != nil }

    private var currentIsStep: Bool {
        guard let index = currentIndex else { return false }
        return out.sections[index].isStep
    }

    /// Forget the previous run in this log; the report describes the last run only.
    private mutating func beginRun() {
        if hasContent { out.preamble = [] }
        inPreambleWarning = false
        out.sections = []
        out.scopeBlock = []
        out.scope = nil
        out.runningAsRoot = nil
        out.verdictText = nil
        out.isIncomplete = false
        out.tally = Tally()
        currentIndex = nil
        lastLineIndent = nil
        inScopeBlock = false
        sawDryRun = false
        sawStep = false
        seenVerdict = nil
        refreshDerived()
    }

    private mutating func refreshDerived() {
        out.kind = sawDryRun ? .dryRun : (sawStep ? .clean : .scan)
        out.verdict = seenVerdict ?? (sawDryRun ? .preview : .unknown)
    }

    private mutating func setVerdict(_ verdict: Verdict, text: String) {
        seenVerdict = verdict
        out.verdictText = text
        closeSection()
        refreshDerived()
    }

    private mutating func openSection(kind: SectionKind, title: String) {
        out.sections.append(ReportSection(id: takeID(), kind: kind, title: title))
        currentIndex = out.sections.count - 1
        lastLineIndent = nil
    }

    private mutating func closeSection() {
        currentIndex = nil
        lastLineIndent = nil
    }

    private mutating func appendLine(status: LineStatus, text: String, indent: Int, to index: Int) {
        out.sections[index].lines.append(ResultLine(id: takeID(), status: status, text: text))
        out.sections[index].status = LineStatus.worst(of: out.sections[index].lines)
        lastLineIndent = indent
    }

    private mutating func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    // MARK: Field readers

    /// `Sat Nov 21 11:35:36 IST 2026 → /path/to/log.txt`
    private mutating func readLogStarted(_ body: String) {
        let parts = body.components(separatedBy: "→")
        let dateText = parts[0].trimmingCharacters(in: .whitespaces)
        if parts.count > 1 {
            let path = parts[1...].joined(separator: "→").trimmingCharacters(in: .whitespaces)
            if !path.isEmpty { out.logPath = path }
        }
        out.startedAt = Self.parseUnixDate(dateText)
            ?? out.logPath.flatMap { Self.dateFromLogFileName($0) }
    }

    private mutating func readScopeBlockLine(_ trimmed: String) {
        guard let colon = trimmed.firstIndex(of: ":") else { return }
        let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
        let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if key == "running as" {
            let user = value.split(separator: " ").first.map(String.init) ?? ""
            out.runningAsRoot = (user == "root") || value.contains("(uid 0)")
        } else if key == "$SCOPE", !value.isEmpty {
            out.scope = value
        }
    }

    // MARK: Pure helpers

    /// Text between the leading `===== ` and an optional trailing ` =====`.
    static func headerBody(_ raw: String) -> String {
        var body = Substring(raw).dropFirst(6)
        while body.last == " " { body.removeLast() }
        if body.hasSuffix("=====") {
            body.removeLast(5)
        }
        return body.trimmingCharacters(in: .whitespaces)
    }

    /// `[17] EVERY installed app — bundle validation` → (17, title)
    static func checkHeader(_ body: String) -> (Int, String)? {
        guard body.hasPrefix("["), let close = body.firstIndex(of: "]") else { return nil }
        let digits = body[body.index(after: body.startIndex)..<close]
        guard !digits.isEmpty, digits.allSatisfy(\.isASCIIDigit), let number = Int(digits) else { return nil }
        let title = body[body.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return (number, title)
    }

    /// `STEP 3/14 — delete the sigrpk payload store` → (3, 14, title)
    static func stepHeader(_ body: String) -> (Int, Int, String)? {
        guard body.hasPrefix("STEP ") else { return nil }
        let rest = body.dropFirst(5)
        let counter = rest.prefix { !$0.isWhitespace }
        let numbers = counter.split(separator: "/", omittingEmptySubsequences: false)
        guard numbers.count == 2,
              numbers.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }),
              let index = Int(numbers[0]), let total = Int(numbers[1]) else { return nil }
        var title = rest.dropFirst(counter.count).trimmingCharacters(in: .whitespaces)
        for dash in ["—", "–", "-"] where title.hasPrefix(dash) {
            title = String(title.dropFirst(dash.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        return (index, total, title)
    }

    /// A line that starts with a result marker → its status and the text after the marker.
    static func marked(_ trimmed: String) -> (LineStatus, String)? {
        guard let first = trimmed.unicodeScalars.first else { return nil }
        let status: LineStatus
        switch first.value {
        case 0x2705: status = .pass      // ✅
        case 0x274C: status = .hit       // ❌
        case 0x26A0: status = .warning   // ⚠️
        case 0x23ED: status = .skipped   // ⏭
        default: return nil
        }
        var scalars = trimmed.unicodeScalars.dropFirst()
        while let next = scalars.first, next.value == 0xFE0F || next.properties.isWhitespace {
            scalars.removeFirst()
        }
        return (status, String(String.UnicodeScalarView(scalars)))
    }

    static func oldFormatScope(in raw: String) -> String? {
        for needle in ["file-scan scope :", "file-scan scope:", "file scope:"] {
            if let range = raw.range(of: needle) {
                let value = raw[range.upperBound...].trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// `date(1)` default output: `Sat Nov 21 11:35:36 IST 2026`.
    static func parseUnixDate(_ text: String) -> Date? {
        let tokens = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard tokens.count >= 5 else { return nil }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        guard let monthIndex = months.firstIndex(of: tokens[1]),
              let day = Int(tokens[2]),
              let year = Int(tokens[tokens.count - 1]) else { return nil }
        let clock = tokens[3].split(separator: ":").compactMap { Int($0) }
        guard clock.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        if tokens.count >= 6, let zone = TimeZone(abbreviation: tokens[4]) ?? TimeZone(identifier: tokens[4]) {
            calendar.timeZone = zone
        } else {
            calendar.timeZone = .current
        }
        return calendar.date(from: DateComponents(
            year: year, month: monthIndex + 1, day: day,
            hour: clock[0], minute: clock[1], second: clock[2]))
    }

    /// `…/2026-11-21-11-35-36.txt` → that local time.
    static func dateFromLogFileName(_ path: String) -> Date? {
        let name = (path as NSString).lastPathComponent
        guard name.hasSuffix(".txt") else { return nil }
        let parts = name.dropLast(4).split(separator: "-", omittingEmptySubsequences: false)
        // The script adds "-2", "-3", … when a log for that second already exists.
        guard parts.count == 6 || parts.count == 7,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }) else { return nil }
        let n = parts.compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(
            year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4], second: n[5]))
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
