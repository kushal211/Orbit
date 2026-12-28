import OrbitCore
import Foundation

/// Small read-only helpers. Nothing here changes a file.
enum FS {
    static func info(_ path: String) -> stat? {
        var s = stat()
        return lstat(path, &s) == 0 ? s : nil
    }
    static func exists(_ url: URL) -> Bool { info(url.path) != nil }
    static func isFolder(_ url: URL) -> Bool { info(url.path).map(isFolder) ?? false }
    static func isFolder(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFDIR }
    static func isFile(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFREG }
    static func isLink(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFLNK }
    /// The content lives only in iCloud or another file provider. Reading it would download it.
    static func isDataless(_ s: stat) -> Bool { s.st_flags & UInt32(SF_DATALESS) != 0 }
    static func modified(_ s: stat) -> Date { Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec)) }
    static func accessed(_ s: stat) -> Date { Date(timeIntervalSince1970: Double(s.st_atimespec.tv_sec)) }
    static func created(_ s: stat) -> Date { Date(timeIntervalSince1970: Double(s.st_birthtimespec.tv_sec)) }

    /// Children in name order, without following a link at `url`. Nil when the folder exists but cannot be read.
    static func contents(_ url: URL) -> [URL]? {
        guard let s = info(url.path) else { return [] }
        guard isFolder(s), !isDataless(s) else { return [] }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return nil }
        return names.sorted().map { url.appendingPathComponent($0) }
    }
    static func children(_ url: URL) -> [URL] { contents(url) ?? [] }
    static func folders(_ url: URL) -> [URL] { children(url).filter(isFolder) }

    static func plist(_ url: URL) -> [String: Any]? {
        guard let s = info(url.path), !isDataless(s), let d = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any]
    }
    static func json(_ url: URL) -> [String: Any]? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
    static func real(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
}

extension URL {
    /// Appends a relative path such as "Library/Caches".
    func sub(_ path: String) -> URL { path.split(separator: "/").reduce(self) { $0.appendingPathComponent(String($1)) } }
}

enum Ages {
    static func text(since date: Date, now: Date = Date()) -> String {
        let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
        func n(_ v: Int, _ unit: String) -> String { v == 1 ? "1 \(unit)" : "\(v) \(unit)s" }
        switch days {
        case 0: return "today"
        case 1..<30: return n(days, "day") + " ago"
        case 30..<365: return n(days / 30, "month") + " ago"
        default: return n(days / 365, "year") + " ago"
        }
    }
}

/// Collects progress from parallel work and reports it at a calm rate.
final class ProgressMeter: @unchecked Sendable {
    private let lock = NSLock(), handler: ProgressHandler
    private var groups: [String: Int64] = [:], total: Int64 = 0, last = Date.distantPast
    init(_ handler: @escaping ProgressHandler) { self.handler = handler }
    func report(_ step: String, fraction: Double?, path: URL? = nil, group: String? = nil, adding bytes: Int64 = 0, force: Bool = false) {
        lock.lock()
        if let group, bytes > 0 { groups[group, default: 0] += bytes; total += bytes }
        let now = Date(), due = force || now.timeIntervalSince(last) > 0.05
        if due { last = now }
        let p = ScanProgress(fraction: fraction, step: step, currentPath: path.map(Self.short), bytesFound: total, groupBytes: groups)
        lock.unlock()
        if due { handler(p) }
    }
    static func short(_ u: URL) -> String {
        let h = NSHomeDirectory()
        return u.path.hasPrefix(h + "/") ? "~" + u.path.dropFirst(h.count) : u.path
    }
}

/// Runs `work` over `inputs` with a few tasks at a time and keeps the input order. Stops early when cancelled.
func parallelMap<In: Sendable, Out: Sendable>(_ inputs: [In], width: Int = 4, _ work: @escaping @Sendable (Int, In) -> Out) async throws -> [Out] {
    try await withThrowingTaskGroup(of: (Int, Out).self) { group in
        var out = [Out?](repeating: nil, count: inputs.count), next = 0
        func add() {
            guard next < inputs.count else { return }
            let i = next, v = inputs[i]; next += 1
            group.addTask { try Task.checkCancellation(); return (i, work(i, v)) }
        }
        for _ in 0..<max(1, width) { add() }
        while let (i, v) = try await group.next() { out[i] = v; add() }
        try Task.checkCancellation()
        return out.compactMap { $0 }
    }
}
