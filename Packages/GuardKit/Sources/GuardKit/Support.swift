import Foundation

/// Runs a system tool with an argument list (never a shell string), drains its output and stops it after a timeout.
enum Tool {
    struct Result: Sendable { let status: Int32, output: String, timedOut: Bool }

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 15) async -> Result? {
        await offload { runBlocking(path, arguments, timeout: timeout) }
    }

    static func runBlocking(_ path: String, _ arguments: [String], timeout: TimeInterval) -> Result? {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = arguments
        p.standardInput = FileHandle.nullDevice; p.standardOutput = pipe; p.standardError = pipe
        let exited = DispatchSemaphore(value: 0), drained = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        let data = Locked(Data())
        do { try p.run() } catch { return nil }
        let reader = pipe.fileHandleForReading
        Thread.detachNewThread {
            while case let chunk = reader.availableData, !chunk.isEmpty { data.update { $0.append(chunk) } }
            drained.signal()
        }
        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL); exited.wait() }
        }
        _ = drained.wait(timeout: .now() + 1)
        return Result(status: p.terminationStatus, output: String(decoding: data.value, as: UTF8.self), timedOut: timedOut)
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ v: T) { stored = v }
    var value: T { lock.withLock { stored } }
    func update(_ f: (inout T) -> Void) { lock.withLock { f(&stored) } }
}

/// Moves blocking work off the cooperative thread pool.
func offload<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) } }
}

/// Runs `work` for each input, a few at a time, and keeps the order. Stops early when the task is cancelled.
func inParallel<In: Sendable, Out: Sendable>(_ inputs: [In], limit: Int = 4, _ work: @escaping @Sendable (In) async -> Out) async throws -> [Out] {
    try await withThrowingTaskGroup(of: (Int, Out).self) { group in
        var next = 0, out = [Out?](repeating: nil, count: inputs.count)
        func add() { let i = next, v = inputs[i]; next += 1; group.addTask { try Task.checkCancellation(); return (i, await work(v)) } }
        while next < min(limit, inputs.count) { add() }
        while let (i, v) = try await group.next() {
            out[i] = v
            try Task.checkCancellation()
            if next < inputs.count { add() }
        }
        return out.compactMap { $0 }
    }
}

enum Disk {
    enum Presence { case exists, missing, unknown }
    /// `missing` only when the system says so. A folder that may not be read gives `unknown`.
    static func presence(_ path: String) -> Presence {
        var s = stat()
        if stat(path, &s) == 0 { return .exists }
        if lstat(path, &s) == 0 { return .missing }   // a broken link
        guard errno == ENOENT || errno == ENOTDIR else { return .unknown }
        // A disk that is not connected is not the same as a missing file.
        let parts = path.split(separator: "/")
        if parts.first == "Volumes", parts.count > 1, lstat("/Volumes/\(parts[1])", &s) != 0 { return .unknown }
        return .missing
    }
    static func isDataless(_ path: String) -> Bool {
        var s = stat()
        return lstat(path, &s) == 0 && s.st_flags & DirectoryReader.datalessFlag != 0
    }
    /// Names in a folder, or nil when it exists but may not be read. A missing folder gives an empty list.
    static func names(_ path: String) -> [String]? {
        do { return try FileManager.default.contentsOfDirectory(atPath: path).sorted() }
        catch { return presence(path) == .missing ? [] : nil }
    }
    static func plist(_ path: String) -> [String: Any]? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any]
    }
    static func json(_ path: String) -> [String: Any]? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
    static func head(_ path: String, _ count: Int) -> Data? {
        guard let f = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? f.close() }
        return try? f.read(upToCount: count) ?? Data()
    }
    static func attribute(_ name: String, _ path: String) -> Data? {
        let n = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard n > 0 else { return nil }
        var d = Data(count: n)
        let got = d.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, n, 0, XATTR_NOFOLLOW) }
        return got > 0 ? d.prefix(got) : nil
    }
    static func isTemporary(_ path: String) -> Bool {
        ["/tmp/", "/private/tmp/", "/var/tmp/", "/private/var/tmp/", "/var/folders/", "/private/var/folders/"].contains { path.hasPrefix($0) }
    }
    static func isInHiddenFolder(_ path: String) -> Bool { path.split(separator: "/").contains { $0.hasPrefix(".") && $0 != "." && $0 != ".." } }
    static func enclosingApp(_ path: String) -> String? {
        var p = path
        while p.count > 1 { if p.hasSuffix(".app") { return p }; p = (p as NSString).deletingLastPathComponent }
        return nil
    }
}

/// Where a download came from, as recorded by the browser or app that saved it.
struct DownloadOrigin: Sendable, Equatable {
    var agent: String?, host: String?, date: Date?

    static func read(_ path: String) -> DownloadOrigin? {
        var o = DownloadOrigin(), found = false
        if let d = Disk.attribute("com.apple.quarantine", path) { o = parseQuarantine(String(decoding: d, as: UTF8.self)); found = true }
        if let d = Disk.attribute("com.apple.metadata:kMDItemWhereFroms", path),
           let list = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String] {
            // The page address, when there is one, says more than a download server's address.
            o.host = list.reversed().lazy.compactMap { URL(string: $0)?.host() }.first; found = found || o.host != nil
        }
        return found ? o : nil
    }
    /// Format: flags;hex time;agent;UUID
    static func parseQuarantine(_ s: String) -> DownloadOrigin {
        let f = s.split(separator: ";", omittingEmptySubsequences: false)
        var o = DownloadOrigin()
        if f.count > 1, let t = UInt64(f[1], radix: 16), t > 0 { o.date = Date(timeIntervalSince1970: TimeInterval(t)) }
        if f.count > 2, !f[2].isEmpty { o.agent = f[2].replacingOccurrences(of: "\\x20", with: " ") }
        return o
    }
    var text: String? {
        var parts: [String] = []
        if let host { parts.append("from \(host)") }
        if let agent { parts.append("with \(agent)") }
        if let date { parts.append("on \(date.formatted(date: .abbreviated, time: .omitted))") }
        return parts.isEmpty ? nil : "Downloaded " + parts.joined(separator: " ")
    }
}
