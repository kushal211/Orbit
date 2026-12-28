import Foundation

/// One row of History: what a log file says, without its sections.
public struct RunSummary: Identifiable, Hashable, Sendable {
    /// The file path.
    public var id: String { url.path }
    public let url: URL
    /// From the file name (`YYYY-MM-DD-HH-MM-SS.txt`, local time).
    public let date: Date
    public let kind: RunMode
    public let verdict: Verdict
    public let tally: Tally
    public let isIncomplete: Bool
    /// The scan folder named in the log.
    public var scope: String?

    public init(url: URL, date: Date, kind: RunMode, verdict: Verdict, tally: Tally, isIncomplete: Bool) {
        self.url = url
        self.date = date
        self.kind = kind
        self.verdict = verdict
        self.tally = tally
        self.isIncomplete = isIncomplete
    }

    /// Threats found, or stopped/unknown. A dry-run preview is not a problem.
    public var isProblem: Bool { verdict == .threats || verdict == .unknown }
}

/// Reads the script's `log/` folder. Summaries are parsed off the main thread (this is an
/// actor) and cached by path and modification date.
public actor HistoryStore {
    public nonisolated let logDirectory: URL

    private struct CacheEntry {
        let modified: Date
        let size: Int
        let summary: RunSummary
    }

    private var cache: [String: CacheEntry] = [:]
    /// How many log files have been parsed so far (cache misses). For tests.
    private(set) var parseCount = 0

    public init(logDirectory: URL) {
        self.logDirectory = logDirectory
    }

    /// Every run in the folder, newest first. Only `YYYY-MM-DD-HH-MM-SS.txt` names count
    /// (with the `-2`, `-3`, … the script adds when two runs start in the same second),
    /// so `launchd.out.log` and friends are ignored.
    public func summaries() async -> [RunSummary] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let entries = (try? fm.contentsOfDirectory(at: logDirectory, includingPropertiesForKeys: keys, options: [])) ?? []

        var result: [RunSummary] = []
        var seen = Set<String>()
        for url in entries {
            guard let date = Self.date(fromLogName: url.lastPathComponent) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile ?? true else { continue }
            let modified = values?.contentModificationDate ?? .distantPast
            let size = values?.fileSize ?? -1
            let path = url.path
            seen.insert(path)

            if let hit = cache[path], hit.modified == modified, hit.size == size {
                result.append(hit.summary)
                continue
            }
            guard let report = try? LogParser.parse(contentsOf: url) else { continue }
            parseCount += 1
            // The log's first line names its time zone, the file name does not. A difference of
            // more than a day is not a time zone, so the name wins then.
            let exact = report.startedAt.flatMap { abs($0.timeIntervalSince(date)) < 26 * 3600 ? $0 : nil } ?? date
            var summary = RunSummary(
                url: url, date: exact, kind: report.kind, verdict: report.verdict,
                tally: report.tally, isIncomplete: report.isIncomplete || !report.preamble.isEmpty
            )
            summary.scope = report.scope
            cache[path] = CacheEntry(modified: modified, size: size, summary: summary)
            result.append(summary)
            if parseCount % 16 == 0 { await Task.yield() }
        }
        for path in cache.keys where !seen.contains(path) { cache[path] = nil }

        return result.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            // Same second: "-2" was started after the plain name, "-3" after "-2".
            return Self.sequence(fromLogName: $0.url.lastPathComponent) > Self.sequence(fromLogName: $1.url.lastPathComponent)
        }
    }

    /// The full parsed report of one log.
    public func report(for url: URL) throws -> ScanReport {
        try LogParser.parse(contentsOf: url)
    }

    /// Fires when the folder changes: a log appears or disappears, or one of the newest
    /// logs grows (a run in progress, or one that has just printed its verdict).
    public nonisolated func changes() -> AsyncStream<Void> {
        let directory = logDirectory
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let watcher = FolderWatcher(directory: directory) { continuation.yield() }
            continuation.onTermination = { _ in watcher.cancel() }
            watcher.start()
        }
    }

    // MARK: File names

    /// Parses `YYYY-MM-DD-HH-MM-SS.txt` (local time), also with the `-N` suffix the script
    /// adds when a log for that second already exists. `nil` for any other name.
    public static func date(fromLogName name: String) -> Date? {
        guard name.hasSuffix(".txt") else { return nil }
        let stem = name.dropLast(4)
        var parts = stem.split(separator: "-", omittingEmptySubsequences: false)
        let widths = [4, 2, 2, 2, 2, 2]
        if parts.count == widths.count + 1 {
            let suffix = parts.removeLast()
            guard !suffix.isEmpty, suffix.utf8.count <= 4, suffix.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let n = Int(suffix), n >= 2 else { return nil }
        }
        guard parts.count == widths.count else { return nil }
        var numbers: [Int] = []
        for (part, width) in zip(parts, widths) {
            guard part.utf8.count == width, part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(part) else {
                return nil
            }
            numbers.append(n)
        }
        var components = DateComponents()
        components.year = numbers[0]
        components.month = numbers[1]
        components.day = numbers[2]
        components.hour = numbers[3]
        components.minute = numbers[4]
        components.second = numbers[5]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    public static func isLogName(_ name: String) -> Bool { date(fromLogName: name) != nil }

    /// Order of logs that share a second: 1 for the plain name, N for a `-N` suffix.
    public static func sequence(fromLogName name: String) -> Int {
        guard name.hasSuffix(".txt") else { return 1 }
        let parts = name.dropLast(4).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 7, let n = Int(parts[6]) else { return 1 }
        return n
    }
}

/// Watches a folder two ways: a vnode source for entries added or removed (immediate),
/// and a slow signature poll that also notices the newest files growing and a folder
/// that did not exist yet.
final class FolderWatcher: @unchecked Sendable {
    private let directory: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.kushal.sweep.history-watch", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var timer: DispatchSourceTimer?
    private var signature = ""
    private var pending: DispatchWorkItem?
    private var cancelled = false

    init(directory: URL, onChange: @escaping @Sendable () -> Void) {
        self.directory = directory
        self.onChange = onChange
    }

    func start() {
        queue.async { [self] in
            guard !cancelled else { return }
            signature = currentSignature()
            attachSource()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
            self.timer = timer
        }
    }

    func cancel() {
        queue.async { [self] in
            cancelled = true
            pending?.cancel()
            pending = nil
            timer?.cancel()
            timer = nil
            source?.cancel()
            source = nil
        }
    }

    private func attachSource() {
        guard source == nil else { return }
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .link], queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            let gone = source.map { !$0.data.intersection([.rename, .delete]).isEmpty } ?? false
            if gone {
                // The folder itself was moved or removed: drop the source; the poll re-attaches.
                self.source?.cancel()
                self.source = nil
            }
            self.scheduleFire()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    private func poll() {
        guard !cancelled else { return }
        attachSource()
        let now = currentSignature()
        if now != signature { scheduleFire() }
    }

    /// Coalesces bursts (the script creating and then writing a file) into one event.
    private func scheduleFire() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.cancelled else { return }
            self.signature = self.currentSignature()
            self.onChange()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + .milliseconds(200), execute: item)
    }

    /// Entry count plus size and date of the five newest logs (names sort by time).
    private func currentSignature() -> String {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return "missing" }
        let logs = names.filter { HistoryStore.isLogName($0) }.sorted()
        var parts = ["\(logs.count)"]
        for name in logs.suffix(5) {
            let attributes = try? fm.attributesOfItem(atPath: directory.appendingPathComponent(name).path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            parts.append("\(name):\(size):\(modified)")
        }
        return parts.joined(separator: "|")
    }
}
