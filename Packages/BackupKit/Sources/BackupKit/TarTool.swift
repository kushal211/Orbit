import Foundation
import OrbitCore

/// Ends the running tools when the user stops, also from another thread.
final class Stopper: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false, running: [Process] = []
    var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true; for p in running where p.isRunning { p.terminate() } } }
    /// Starts nothing after a stop.
    func start(_ list: [Process]) throws {
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            running.removeAll { !$0.isRunning }
            for p in list { try p.run(); running.append(p) }
        }
    }
}

struct TarFailure: Error { let status: Int32, message: String; var isWriteError: Bool { message.contains("No space left") || message.contains("Write error") } }

/// Runs the tar and gzip that come with macOS. No shell is involved, so no name can be read as a command.
struct TarTool: Sendable {
    let stopper: Stopper
    private func process(_ tool: String, _ args: [String]) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        // Without a language, names with accents could be altered.
        p.environment = ["LC_ALL": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
        return p
    }
    /// Reads a pipe to its end on another thread, so no tool waits for a full one.
    private final class Drain: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var tail = Data()
        init(_ pipe: Pipe, line: ((Data) -> Bool)? = nil) {
            DispatchQueue.global(qos: .utility).async { [self] in
                TarTool.lines(pipe.fileHandleForReading) { l in
                    if line?(l) != true, tail.count < 60_000 { tail.append(l); tail.append(10) }
                }
                done.signal()
            }
        }
        func text() -> String { done.wait(); return String(decoding: tail, as: UTF8.self) }
    }
    static func lines(_ h: FileHandle, _ each: (Data) -> Void) {
        var rest = Data()
        while let d = try? h.read(upToCount: 1 << 17), !d.isEmpty {
            rest.append(d)
            var start = rest.startIndex
            while let n = rest[start...].firstIndex(of: 10) { each(rest[start..<n]); start = n + 1 }
            rest = Data(rest[start...])
        }
        if !rest.isEmpty { each(rest) }
    }

    /// Writes exactly the listed members. `path` must exist and be empty.
    /// - Parameter written: called with the number of members written so far.
    /// - Returns: what tar complained about, and the number of members it began, when it gave up before the end; otherwise nil.
    ///   The caller finds out what is missing by reading the archive.
    func create(_ path: String, members: [String], written: @escaping @Sendable (Int) -> Void) throws -> (text: String, failedAt: Int?) {
        let p = process("/usr/bin/tar", ["-c", "-v", "-z", "-f", path, "--no-recursion", "--null", "-C", "/", "-T", "-"]), input = Pipe(), errors = Pipe()
        p.standardInput = input; p.standardOutput = FileHandle.nullDevice; p.standardError = errors
        try stopper.start([p])
        nonisolated(unsafe) var n = 0
        let out = Drain(errors) { l in
            guard l.starts(with: [97, 32]) else { return false }
            n += 1; if n % 32 == 0 { written(n) }
            return true
        }
        let to = input.fileHandleForWriting
        // Without this, a tar that ended early would end Orbit too.
        _ = fcntl(to.fileDescriptor, F_SETNOSIGPIPE, 1)
        var chunk = Data()
        do {
            for m in members {
                chunk.append(contentsOf: m.utf8); chunk.append(0)
                if chunk.count > 1 << 16 { try to.write(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
            }
            try to.write(contentsOf: chunk)
        } catch {}
        try? to.close()
        let text = out.text()
        p.waitUntilExit()
        if stopper.isStopped { throw CancellationError() }
        let f = TarFailure(status: p.terminationStatus, message: text)
        if p.terminationStatus != 0, f.isWriteError || p.terminationReason == .uncaughtSignal { throw f }
        // Every member has a line, and so has every complaint.
        let gaveUp = p.terminationStatus != 0 && n + text.split(separator: "\n").count < members.count
        return (text, gaveUp ? n : nil)
    }

    /// Unpacks with gzip, which checks the whole file, and hands the content to tar.
    private func read(_ archive: URL, tar args: [String], progress: (@Sendable (Double) -> Void)?, line: (Data) -> Void) throws {
        let from = try FileHandle(forReadingFrom: archive)
        defer { try? from.close() }
        let total = max(Double((try? from.seekToEnd()) ?? 1), 1); try from.seek(toOffset: 0)
        let g = process("/usr/bin/gzip", ["-dc"]), t = process("/usr/bin/tar", args)
        let input = Pipe(), middle = Pipe(), output = Pipe(), ge = Pipe(), te = Pipe()
        g.standardInput = input; g.standardOutput = middle; g.standardError = ge
        t.standardInput = middle; t.standardOutput = output; t.standardError = te
        try stopper.start([g, t])
        let gText = Drain(ge), tText = Drain(te), to = input.fileHandleForWriting
        _ = fcntl(to.fileDescriptor, F_SETNOSIGPIPE, 1)
        let fed = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var readFailed = false
        DispatchQueue.global(qos: .utility).async {
            var done = 0.0, more = true
            while more {
                more = autoreleasepool {
                    do {
                        guard let d = try from.read(upToCount: 1 << 20), !d.isEmpty else { return false }
                        done += Double(d.count); progress?(done / total)
                        do { try to.write(contentsOf: d) } catch { return false }
                        return true
                    } catch { readFailed = true; return false }
                }
            }
            try? to.close(); fed.signal()
        }
        Self.lines(output.fileHandleForReading, line)
        fed.wait(); t.waitUntilExit(); g.waitUntilExit()
        let a = gText.text(), b = tText.text()
        if stopper.isStopped { throw CancellationError() }
        // gzip's 2 is only a warning, about zeros after the end. tar mentions an entry that goes through a link, but does not fail.
        if readFailed || g.terminationStatus == 1 || g.terminationReason == .uncaughtSignal || t.terminationStatus != 0 || b.contains("cannot insert") { throw TarFailure(status: t.terminationStatus, message: b + a) }
    }

    /// Every member with its size and the fingerprint of its content. Throws when the archive is damaged.
    func entries(_ archive: URL, progress: (@Sendable (Double) -> Void)? = nil, _ each: (ArchiveEntry) -> Void) throws {
        try read(archive, tar: ["-cf", "-", "--format=mtree", "--options=!all,type,size,link,sha256", "@-"], progress: progress) { if let e = Self.entry($0) { each(e) } }
    }
    static func entry(_ line: Data) -> ArchiveEntry? {
        let parts = line.split(separator: 32, omittingEmptySubsequences: true)
        guard let first = parts.first, first.first != 35 else { return nil }
        var path = plain(first)
        if path.hasPrefix("./") { path.removeFirst(2) }
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty, path != "." else { return nil }
        var kind = ArchiveEntry.Kind.other, size: Int64 = 0, sha: String?, link: String?
        for p in parts.dropFirst() {
            guard let eq = p.firstIndex(of: 61) else { continue }
            let v = p[p.index(after: eq)...]
            switch String(decoding: p[..<eq], as: UTF8.self) {
            case "type": switch String(decoding: v, as: UTF8.self) { case "file": kind = .file; case "dir": kind = .folder; case "link": kind = .link; default: kind = .other }
            case "size": size = Int64(String(decoding: v, as: UTF8.self)) ?? 0
            case "sha256digest", "sha256": sha = String(decoding: v, as: UTF8.self)
            case "link": link = plain(v)
            default: break
            }
        }
        return ArchiveEntry(path: path, kind: kind, bytes: size, sha256: sha, linkTarget: link)
    }
    /// Turns \ooo back into bytes.
    private static func plain(_ d: Data) -> String {
        var out: [UInt8] = [], b = Array(d)[...]
        while let c = b.first {
            if c == 92, b.count >= 4, b.dropFirst().prefix(3).allSatisfy({ (48...55).contains($0) }) {
                out.append(b.dropFirst().prefix(3).reduce(UInt8(0)) { $0 &* 8 &+ ($1 - 48) }); b = b.dropFirst(4)
            } else { out.append(c); b = b.dropFirst() }
        }
        return String(decoding: out, as: UTF8.self)
    }
    /// The raw member names, where `..` and a leading slash are still visible.
    func names(_ archive: URL, _ each: (String) -> Void) throws { try read(archive, tar: ["-tf", "-"], progress: nil) { each(String(decoding: $0, as: UTF8.self)) } }
    /// Unpacks into an empty folder. tar refuses to write outside it.
    func extract(_ archive: URL, to folder: URL, progress: @escaping @Sendable (Double) -> Void) throws { try read(archive, tar: ["-xpf", "-", "-C", folder.path], progress: progress) { _ in } }
}
