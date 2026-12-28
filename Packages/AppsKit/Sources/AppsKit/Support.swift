import Foundation

/// Path helpers. Comparisons ignore case because the default Mac file system does.
enum Paths {
    static func real(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }
    static func isInside(_ path: String, _ folder: String) -> Bool {
        path.lowercased().hasPrefix(folder.lowercased() + "/")
    }
    static func exists(_ path: String) -> Bool {
        var s = stat()
        return lstat(path, &s) == 0
    }
    static func isLink(_ path: String) -> Bool {
        var s = stat()
        return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFLNK
    }
    static func isInTrash(_ path: String) -> Bool {
        path.contains("/.Trash/") || path.contains("/.Trashes/")
    }
    static func modified(_ path: String) -> Date? {
        var s = stat()
        guard lstat(path, &s) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec))
    }
    static func names(in folder: URL) -> [String]? {
        try? FileManager.default.contentsOfDirectory(atPath: folder.path)
    }
}

enum PropertyList {
    static func read(_ url: URL, limit: Int = 8_000_000) -> [String: Any]? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: limit), !d.isEmpty else { return nil }
        return (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any]
    }
}

/// Maps with a fixed number of child tasks and keeps the input order.
func parallelMap<T: Sendable, R: Sendable>(_ input: [T], limit: Int, _ body: @escaping @Sendable (T) async -> R) async -> [R] {
    var out = [R?](repeating: nil, count: input.count)
    await withTaskGroup(of: (Int, R).self) { group in
        var next = 0
        func add() {
            guard next < input.count else { return }
            let i = next, v = input[i]
            next += 1
            group.addTask { (i, await body(v)) }
        }
        for _ in 0..<max(1, limit) { add() }
        while let (i, r) = await group.next() { out[i] = r; add() }
    }
    return out.compactMap { $0 }
}

struct CommandResult: Sendable { var status: Int32, output: Data, errorText: String, timedOut: Bool }

enum Command {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data(), late = false
        func set(_ d: Data) { lock.withLock { data = d } }
        func get() -> Data { lock.withLock { data } }
        func markLate() { lock.withLock { late = true } }
        var isLate: Bool { lock.withLock { late } }
    }
    /// Runs a tool with an argument array. Both pipes are drained, there is no input, and it is stopped at the timeout.
    static func run(_ tool: URL, _ arguments: [String], environment: [String: String], timeout: TimeInterval) async -> CommandResult? {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = tool; p.arguments = arguments; p.environment = environment
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
        let o = Box(), e = Box(), group = DispatchGroup()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<CommandResult?, Never>) in
                group.enter()
                p.terminationHandler = { _ in group.leave() }
                do { try p.run() } catch { p.terminationHandler = nil; group.leave(); done.resume(returning: nil); return }
                for (pipe, box) in [(out, o), (err, e)] {
                    DispatchQueue.global().async(group: group) { box.set(pipe.fileHandleForReading.readDataToEndOfFile()) }
                }
                let timer = DispatchWorkItem {
                    guard p.isRunning else { return }
                    o.markLate(); p.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                group.notify(queue: .global()) {
                    timer.cancel()
                    done.resume(returning: CommandResult(status: p.terminationStatus, output: o.get(),
                                                         errorText: String(decoding: e.get(), as: UTF8.self), timedOut: o.isLate))
                }
            }
        } onCancel: { if p.isRunning { p.terminate() } }
    }
}
