import Foundation

/// Lets one deep scan run at a time, across Orbit and its menu bar app.
///
/// The file lock ends with the app. The script can outlive it (a clean goes on after a quit), so the file also holds
/// the run's token, and the lock counts as taken while any process still has that token in its command line.
final class RunLock: @unchecked Sendable {
    let token = "orbit-run-\(UUID().uuidString)"
    private let fd: Int32
    /// Nil when another run is active.
    init?(_ file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let f = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard f >= 0 else { return nil }
        guard flock(f, LOCK_EX | LOCK_NB) == 0, !Self.isAlive(Self.read(f)) else { close(f); return nil }
        fd = f
        ftruncate(f, 0); _ = token.withCString { pwrite(f, $0, strlen($0), 0) }
    }
    /// Call only when the script has ended.
    func unlock() { ftruncate(fd, 0); flock(fd, LOCK_UN) }
    deinit { close(fd) }

    /// Looks without taking the lock for longer than a moment.
    static func isTaken(_ file: URL) -> Bool {
        let f = open(file.path, O_RDWR | O_CLOEXEC)
        guard f >= 0 else { return false }
        defer { close(f) }
        guard flock(f, LOCK_SH | LOCK_NB) == 0 else { return true }
        let t = read(f); flock(f, LOCK_UN)
        return isAlive(t)
    }
    private static func read(_ f: Int32) -> String {
        var b = [UInt8](repeating: 0, count: 128)
        let n = pread(f, &b, b.count, 0)
        return n > 0 ? String(decoding: b[0..<n], as: UTF8.self) : ""
    }
    /// `ps` may read the command lines of root processes, which this app may not.
    private static func isAlive(_ token: String) -> Bool {
        guard token.hasPrefix("orbit-run-") else { return false }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axww", "-o", "command="]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        // When the list cannot be read, a run that may still be active counts as active.
        guard (try? p.run()) != nil else { return true }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: d, as: UTF8.self).contains(token)
    }
}
