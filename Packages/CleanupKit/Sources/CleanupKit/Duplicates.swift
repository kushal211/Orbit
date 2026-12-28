import OrbitCore
import CryptoKit
import Foundation

struct DuplicateSet: Sendable { let digest: String, size: Int64, files: [FileRecord] }

enum FileHash {
    /// Opens a real, local file of exactly `size` bytes. Never follows a link and never triggers an iCloud download.
    private static func open(_ path: String, size: Int64) -> Int32? {
        guard let before = FS.info(path), FS.isFile(before), !FS.isDataless(before) else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var s = stat()
        guard fstat(fd, &s) == 0, Int64(s.st_size) == size, !FS.isDataless(s) else { close(fd); return nil }
        return fd
    }
    /// Quick check of the start, middle and end.
    static func partial(_ path: String, size: Int64) -> String? {
        guard let fd = open(path, size: size) else { return nil }
        defer { close(fd) }
        let part = 16_384
        var hash = SHA256(), buffer = [UInt8](repeating: 0, count: part)
        for offset in Set([0, max(0, size / 2), max(0, size - Int64(part))]).sorted() {
            let n = pread(fd, &buffer, part, off_t(offset))
            guard n >= 0 else { return nil }
            hash.update(data: buffer[0..<n])
        }
        return hex(hash.finalize())
    }
    /// SHA-256 of the whole file, read in pieces. Nil when it cannot be read, changed size, or the task was cancelled.
    static func full(_ path: String, size: Int64, onBytes: (Int64) -> Void = { _ in }) -> String? {
        guard let fd = open(path, size: size) else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var hash = SHA256(), total: Int64 = 0
        let count = 1 << 20, buffer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16_384)
        defer { buffer.deallocate() }
        while true {
            if Task.isCancelled { return nil }
            let n = read(fd, buffer, count)
            if n < 0 { if errno == EINTR { continue }; return nil }
            if n == 0 { break }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            total += Int64(n); onBytes(Int64(n))
        }
        return total == size ? hex(hash.finalize()) : nil
    }
    private static func hex(_ d: SHA256.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }
}

enum DuplicateFinder {
    static func find(_ files: [FileRecord], minimumSize: Int64, meter: ProgressMeter, from start: Double, to end: Double) async throws -> [DuplicateSet] {
        // Files with several hard links share their space with another name, so removing one frees nothing.
        let candidates = files.filter { $0.size >= minimumSize && $0.links == 1 && !$0.isInProject }
        let sameSize = Dictionary(grouping: candidates, by: \.size).values.filter { $0.count > 1 }.flatMap { $0 }
        let quick = try await parallelMap(sameSize) { _, f -> (FileRecord, String)? in
            meter.report("Duplicates", fraction: start, path: f.url)
            return FileHash.partial(f.url.path, size: f.size).map { (f, $0) }
        }.compactMap { $0 }
        let likely = Dictionary(grouping: quick) { "\($0.0.size):\($0.1)" }.values.filter { $0.count > 1 }.flatMap { $0.map(\.0) }.sorted { $0.size > $1.size }
        let total = Double(max(1, likely.reduce(0) { $0 + $1.size })), done = Counter()
        let hashed = try await parallelMap(likely) { _, f -> (FileRecord, String)? in
            FileHash.full(f.url.path, size: f.size) { n in
                meter.report("Duplicates", fraction: start + (end - start) * min(1, Double(done.add(n)) / total), path: f.url)
            }.map { (f, $0) }
        }.compactMap { $0 }
        return Dictionary(grouping: hashed) { "\($0.0.size):\($0.1)" }.values.filter { $0.count > 1 }
            .map { DuplicateSet(digest: $0[0].1, size: $0[0].0.size, files: $0.map(\.0)) }
    }

    /// Puts the copy to keep first: one that may not be removed, then one in a real folder, with an original name, and the oldest.
    static func order(_ files: [FileRecord], home: URL, policy: RemovalPolicy) -> [FileRecord] {
        func rank(_ f: FileRecord) -> Int {
            let p = f.url.path
            return (policy.allows(f.url) ? 100 : 0) + (isInBackup(f.url, home: home) ? 40 : 0) + (p.hasPrefix(home.sub("Downloads").path + "/") ? 20 : p.hasPrefix(home.sub("Desktop").path + "/") ? 10 : 0) + (isNamedLikeCopy(f.url) ? 1 : 0)
        }
        let ranks = Dictionary(uniqueKeysWithValues: files.map { ($0, rank($0)) })
        return files.sorted {
            let a = ranks[$0]!, b = ranks[$1]!
            if a != b { return a < b }
            if $0.created != $1.created { return $0.created < $1.created }
            return ($0.url.path.count, $0.url.path) < ($1.url.path.count, $1.url.path)
        }
    }
    /// Equal files are often wanted in two places. Only a copy that is plainly spare starts ticked: a loose file in Downloads or on
    /// the Desktop, or one named like a copy next to the file that stays. Backups are never thinned out by default.
    static func isSpare(_ copy: URL, keeper: URL, home: URL) -> Bool {
        if isInBackup(copy, home: home) || isInBackup(keeper, home: home) { return false }
        let folder = copy.deletingLastPathComponent()
        if [home.sub("Downloads").path, home.sub("Desktop").path].contains(folder.path) { return true }
        // A saved web page needs every file in its "_files" folder.
        return folder.path == keeper.deletingLastPathComponent().path && isNamedLikeCopy(copy) && !folder.lastPathComponent.lowercased().hasSuffix("_files")
    }
    static func isInBackup(_ u: URL, home: URL) -> Bool {
        let inside = u.deletingLastPathComponent().path
        return (inside.hasPrefix(home.path) ? String(inside.dropFirst(home.path.count)) : inside).lowercased().split(separator: "/")
            .contains { f in ["backup", "back-up", "back up", "restore", "archive", "snapshot"].contains { f.contains($0) } }
    }
    static func isNamedLikeCopy(_ u: URL) -> Bool {
        let n = u.deletingPathExtension().lastPathComponent.lowercased()
        return n.hasPrefix("copy of ") || n.range(of: #"( copy( \d+)?|\s?\(\d+\))$"#, options: .regularExpression) != nil
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var value: Int64 = 0
        func add(_ n: Int64) -> Int64 { lock.lock(); defer { lock.unlock() }; value += n; return value }
    }
}
