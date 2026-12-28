import CryptoKit
import Foundation
import OrbitCore

/// Restores in two steps: unpack into a new hidden folder, then move each file into place. A file that is already there is never overwritten.
extension BackupEngine {
    // MARK: Reading an archive

    public func inspect(_ archive: URL, progress: @escaping @Sendable (RestoreProgress) -> Void) async throws -> ArchiveInfo {
        try await Self.cancellable { s in
            guard let before = FileRecord(path: archive.path), before.kind == .file else { throw BackupProblem("The archive is not there.") }
            let tar = TarTool(stopper: s), names = TarTool(stopper: s)
            // tar cleans up odd names in its detailed list, so the raw names are read as well.
            nonisolated(unsafe) var unsafe: String?, nameError: Error?
            let both = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: both) {
                do { try names.names(archive) { n in if unsafe == nil, n.hasPrefix("/") || n.split(separator: "/").contains("..") { unsafe = n } } } catch { nameError = error }
            }
            var list: [String: ArchiveEntry] = [:], failure: Error?
            do { try tar.entries(archive, progress: { progress(RestoreProgress(step: .reading, fraction: $0)) }) { list[$0.path] = $0 } } catch { failure = error }
            both.wait()
            if s.isStopped { throw CancellationError() }
            if let unsafe { throw BackupProblem("This archive wants to write outside its own folders, so Orbit does not restore it. The first such entry is \(unsafe).") }
            if let f = (failure ?? nameError) as? TarFailure {
                throw BackupProblem(f.message.contains("not in gzip format") ? "This is not a .tar.gz file." : f.message.contains("cannot insert") ? "This archive wants to write through a link, so Orbit does not restore it." : "The archive is damaged and could not be read to the end. Nothing was changed.")
            }
            if let e = failure ?? nameError { throw BackupProblem("The archive could not be read. \(e.localizedDescription)") }
            guard !list.isEmpty else { throw BackupProblem("The archive is empty.") }
            for e in list.values {
                var p = (e.path as NSString).deletingLastPathComponent
                while !p.isEmpty, p != "/" {
                    if let k = list[p]?.kind, k != .folder { throw BackupProblem("This archive wants to write through a link, so Orbit does not restore it. The entry is \(e.path).") }
                    p = (p as NSString).deletingLastPathComponent
                }
            }
            return ArchiveInfo(url: archive, identity: FileIdentity(path: archive.path), modified: Self.modified(archive.path), entries: list.values.sorted { $0.path < $1.path })
        }
    }
    static func modified(_ p: String) -> Date? { FileRecord(path: p).map { Date(timeIntervalSince1970: Double($0.seconds) + Double($0.nanoseconds) / 1e9) } }

    // MARK: Comparing

    /// Turns a member name into a place on this Mac.
    struct Places: Sendable {
        let target: @Sendable (String) -> String
        /// The top entries to restore. A folder that holds the home folders is not one of them, but what is in it.
        let tops: [String]
        var users: Set<String> = []
        var otherUser: String?
    }
    func places(_ info: ArchiveInfo, _ place: RestorePlace, destination: String) -> Places {
        let homes = (home as NSString).deletingLastPathComponent + "/", mine = (home as NSString).lastPathComponent, home = home
        /// The user name and the rest, for a path in someone's home folder.
        let split: @Sendable (String) -> (String, String)? = { p in
            guard p.hasPrefix(homes) else { return nil }
            let rest = p.dropFirst(homes.count), user = rest.prefix { $0 != "/" }
            return user.isEmpty || user == "Shared" ? nil : (String(user), String(rest.dropFirst(user.count)))
        }
        var tops = info.roots
        while let i = tops.firstIndex(where: { homes.hasPrefix("/" + $0 + "/") }) {
            let above = tops.remove(at: i)
            tops += info.entries.map(\.path).filter { ($0 as NSString).deletingLastPathComponent == above }
        }
        tops.sort()
        let users = tops.map { split("/" + $0)?.0 }, names = Set(users.compactMap { $0 })
        switch place {
        case .original:
            return Places(target: { m in guard let (u, rest) = split("/" + m), u != mine else { return "/" + m }; return home + rest }, tops: tops, users: names, otherUser: names.sorted().first { $0 != mine })
        case .folder:
            let one = Set(users).count == 1 && users.first != .some(nil)
            return Places(target: { m in if one, let (_, rest) = split("/" + m) { return destination + rest }; return destination + "/" + m }, tops: tops, users: names)
        }
    }

    public func prepareRestore(_ info: ArchiveInfo, to place: RestorePlace, progress: @escaping @Sendable (RestoreProgress) -> Void) async throws -> RestorePlan {
        try await Self.cancellable { [self] s in
            func check(_ m: Places, on folder: String) throws {
                guard !m.tops.isEmpty else { throw BackupProblem("The archive holds nothing to restore.") }
                try Self.refuseClashes(info, on: folder)
            }
            let stamp = BackupNames.stamp(Date()), needed = info.bytes + info.bytes / 50
            switch place {
            case .folder(let chosen):
                guard let base = FileWalk.real(chosen.path), FileRecord(path: base)?.kind == .folder else { throw BackupProblem("The chosen folder is not there.") }
                guard access(base, W_OK) == 0 else { throw BackupProblem("Orbit may not write in the chosen folder. Choose another one.") }
                let to = Self.free(base + "/" + Self.title(info.url)), map = places(info, place, destination: to)
                var files: [String: (Int64, Int)] = [:]
                try check(map, on: base)
                let roots = Set(map.tops)
                for e in info.entries {
                    var r = e.path; while !r.isEmpty, !roots.contains(r) { r = (r as NSString).deletingLastPathComponent }
                    if r.isEmpty { continue }
                    files[r, default: (0, 0)].0 += e.bytes; if e.kind != .folder { files[r]!.1 += 1 }
                }
                let changes = map.tops.map { RestoreChange(path: map.target($0), state: .new, bytes: files[$0]!.0, files: max(files[$0]!.1, 1)) }
                return RestorePlan(info: info, place: place, destination: URL(fileURLWithPath: to), changes: changes, freeBytes: Volume(base).free, neededBytes: needed, replacedFolder: URL(fileURLWithPath: to))
            case .original:
                let map = places(info, place, destination: "/")
                guard map.otherUser == nil || map.users.count == 1 else { throw BackupProblem("This archive holds the files of more than one user, so they cannot all go to your Home folder. Restore it to another location.") }
                try check(map, on: home)
                let first = Self.existing(map.target(map.tops[0])), onHomeDisk = FileIdentity(path: first)?.device == FileIdentity(path: home)?.device
                var real: [String: String] = [:], changes: [RestoreChange] = [], cover: [String: Int] = [:]
                let total = Double(max(info.entries.count, 1))
                for (n, e) in info.entries.enumerated() {
                    if n % 64 == 0 { if s.isStopped { throw CancellationError() }; progress(RestoreProgress(step: .comparing, fraction: Double(n) / total, path: map.target(e.path))) }
                    // Inside a folder that is new or cannot be restored, the folder's row stands for everything.
                    if let c = cover[(e.path as NSString).deletingLastPathComponent] {
                        if e.kind == .folder { cover[e.path] = c } else { changes[c].files += 1; changes[c].bytes += e.bytes }
                        continue
                    }
                    let t = map.target(e.path), state = Self.compare(e, t, stop: { s.isStopped })
                    if e.kind == .folder {
                        guard let state else { if FileRecord(path: t)?.kind == .link { real[t] = FileWalk.real(t) }; continue }
                        cover[e.path] = changes.count; changes.append(RestoreChange(path: t, state: state, bytes: 0, files: 0))
                    } else { changes.append(RestoreChange(path: t, state: state ?? .same, bytes: e.bytes)) }
                }
                if s.isStopped { throw CancellationError() }
                for i in changes.indices where changes[i].files == 0 { changes[i].files = 1 }
                let touched = changes.filter { $0.state == .new || $0.state == .different }.map(\.path)
                let top = onHomeDisk ? home : Volume(first).root
                return RestorePlan(info: info, place: place, destination: URL(fileURLWithPath: home), changes: changes, freeBytes: Volume(first).free, neededBytes: needed, realPlaces: real, otherUser: map.otherUser,
                                   openApps: Self.openApps(touched, home: home, isOpen: isOpen), replacedFolder: URL(fileURLWithPath: (top == "/" ? "" : top) + "/Orbit replaced files/" + stamp))
            }
        }
    }
    /// Most disks see "Read" and "read" as one name, so one of the two files would be lost.
    private static func refuseClashes(_ info: ArchiveInfo, on folder: String) throws {
        if (try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == true { return }
        var names: [String: String] = [:]; names.reserveCapacity(info.entries.count)
        for e in info.entries {
            if let other = names.updateValue(e.path, forKey: e.path.lowercased().precomposedStringWithCanonicalMapping) {
                throw BackupProblem("The archive holds two names that this disk sees as the same: \(other) and \(e.path). One would be lost, so nothing is restored. A disk that tells upper and lower case apart can hold both.")
            }
        }
    }
    static func title(_ u: URL) -> String {
        let n = u.lastPathComponent
        for e in [".tar.gz", ".tgz"] where n.lowercased().hasSuffix(e) && n.count > e.count { return String(n.dropLast(e.count)) }
        return n + " restored"
    }
    private static func free(_ p: String) -> String { var out = p, k = 2; while FileIdentity(path: out) != nil { out = "\(p)-\(k)"; k += 1 }; return out }
    /// The nearest folder at or above a path that exists.
    private static func existing(_ p: String) -> String { var p = p; while p.count > 1 { if let r = FileWalk.real(p), FileRecord(path: r)?.kind == .folder { return r }; p = (p as NSString).deletingLastPathComponent }; return "/" }

    /// What is at a place now, next to an entry. Nil for a folder that is there already.
    private static func compare(_ e: ArchiveEntry, _ t: String, stop: () -> Bool) -> RestoreChange.State? {
        guard let now = FileRecord(path: t) else { return errno == ENOENT || errno == ENOTDIR ? .new : .blocked("It cannot be read.") }
        if e.kind == .folder { return isFolder(t) ? nil : .blocked("A file is there now.") }
        if now.kind == .folder { return .blocked("A folder is there now.") }
        switch e.kind {
        case .file: return now.kind == .file && now.size == e.bytes && e.sha256 != nil && hash(t, stop) == e.sha256 ? .same : .different
        case .link: return now.kind == .link && (try? FileManager.default.destinationOfSymbolicLink(atPath: t)) == e.linkTarget ? .same : .different
        default: return now.kind == .special ? .same : .blocked("A file is there now.")
        }
    }
    static func isFolder(_ p: String) -> Bool { var s = stat(); return stat(p, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR }
    static func hash(_ p: String, _ stop: () -> Bool) -> String? {
        guard let h = FileHandle(forReadingAtPath: p) else { return nil }
        defer { try? h.close() }
        var sum = SHA256(), more = true
        while more {
            if stop() { return nil }
            let ok = autoreleasepool { () -> Bool in
                do { let d = try h.read(upToCount: 1 << 20) ?? Data(); more = !d.isEmpty; sum.update(data: d); return true } catch { return false }
            }
            guard ok else { return nil }
        }
        return sum.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Restoring

    public func restore(_ plan: RestorePlan, replacesDifferent: Bool) -> AsyncStream<RestoreEvent> {
        guard let stopper = begin() else { var r = RestoreReport(); r.stoppedBecause = Self.busy; let done = r; return AsyncStream { $0.yield(.finished(done)); $0.finish() } }
        return AsyncStream { out in
            Task.detached { [self] in
                let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Restoring a backup")
                defer { ProcessInfo.processInfo.endActivity(awake) }
                var report = RestoreReport(); report.wasDryRun = dryRun
                if !dryRun {
                    let r = try? await Self.work { [self] in unpackAndMove(plan, replacesDifferent, stopper) { out.yield(.progress($0)) } }
                    report = r?.report ?? report
                    if let s = r?.staging { report.leftover = await discard(s) }
                }
                end(); out.yield(.finished(report)); out.finish()
            }
        }
    }

    private func unpackAndMove(_ plan: RestorePlan, _ replaces: Bool, _ stopper: Stopper, _ tell: @escaping @Sendable (RestoreProgress) -> Void) -> (report: RestoreReport, staging: String?) {
        var r = RestoreReport()
        func nothing(_ why: String?, _ staging: String? = nil) -> (RestoreReport, String?) { r.stoppedBecause = why; r.wasStopped = stopper.isStopped; return (r, staging) }
        let info = plan.info, archive = info.url
        guard FileIdentity(path: archive.path) == info.identity, info.identity != nil, Self.modified(archive.path) == info.modified else { return nothing("The archive changed or is no longer there. Choose it again.") }
        var isOriginal = false, to = plan.destination.path
        if case .original = plan.place { isOriginal = true }
        let map = places(info, plan.place, destination: to)
        guard !map.tops.isEmpty else { return nothing("The archive holds nothing to restore.") }
        if isOriginal {
            let touched = plan.changes.filter { $0.state == .new || $0.state == .different }.map(\.path), open = Self.openApps(touched, home: home, isOpen: isOpen)
            guard open.isEmpty else { return nothing("Quit \(open.joined(separator: " and ")) first, because its files would change.") }
        }
        // Unpack on the disk the files go to, so moving them is quick and cannot run out of space.
        let near = Self.existing(isOriginal ? map.target(map.tops[0]) : (to as NSString).deletingLastPathComponent)
        let base = isOriginal && FileIdentity(path: near)?.device == FileIdentity(path: home)?.device ? home : near
        guard Volume(base).free >= plan.neededBytes else { return nothing("There is not enough free space to unpack the archive.") }
        let staging = base + "/.orbit-restore-\(BackupNames.stamp(Date()))-\(UUID().uuidString.prefix(4))"
        guard mkdir(staging, 0o700) == 0 else { return nothing("Orbit could not make a folder to unpack in. \(String(cString: strerror(errno))).") }

        tell(RestoreProgress(step: .unpacking, fraction: 0))
        var complaint = ""
        do { try TarTool(stopper: stopper).extract(archive, to: URL(fileURLWithPath: staging)) { tell(RestoreProgress(step: .unpacking, fraction: $0 * 0.8)) } }
        catch let e as TarFailure { complaint = e.message }
        catch { return nothing(stopper.isStopped ? nil : "The archive could not be unpacked.", staging) }
        // tar also complains about small things, such as an attribute. What counts is that every file is there.
        for e in info.entries {
            let u = FileRecord(path: staging + "/" + e.path)
            let ok = switch e.kind { case .file: u?.kind == .file && (u?.size == e.bytes || e.sha256 == nil); case .folder: u?.kind == .folder; case .link: u?.kind == .link; case .other: true }
            guard ok else { return nothing(complaint.contains("No space left") ? "The disk is full. Nothing was changed." : "\((e.path as NSString).lastPathComponent) could not be unpacked. Nothing was changed.", staging) }
        }
        if stopper.isStopped { return nothing(nil, staging) }

        if !isOriginal {
            to = Self.free(to)
            guard mkdir(to, 0o755) == 0 else { return nothing("Orbit could not make the new folder. \(String(cString: strerror(errno))).", staging) }
        }
        let final = isOriginal ? map : places(info, plan.place, destination: to)
        r.destination = URL(fileURLWithPath: to)
        var m = Mover(home: home, replacedFolder: plan.replacedFolder.path, replaces: replaces && isOriginal, total: Double(max(info.items, 1)), stopper: stopper, tell: tell)
        for root in final.tops { m.place(staging + "/" + root, final.target(root)) }
        r.restored = m.restored; r.same = m.same; r.kept = m.kept.count; r.setAside = m.setAside; r.failures = m.failures; r.wasStopped = stopper.isStopped
        if m.setAside > 0 { r.replacedFolder = plan.replacedFolder }

        if !r.wasStopped {
            tell(RestoreProgress(step: .checking, fraction: 0.97))
            let bad = Set(m.failures.map(\.name))
            func isKnown(_ t: String) -> Bool { var p = t; while p.count > 1 { if bad.contains(p) { return true }; p = (p as NSString).deletingLastPathComponent }; return false }
            for (n, e) in info.entries.enumerated() where e.kind == .file || e.kind == .link {
                if n % 64 == 0, stopper.isStopped { r.wasStopped = true; break }
                let t = final.target(e.path)
                if m.kept.contains(t) || (!bad.isEmpty && isKnown(t)) { continue }
                let now = FileRecord(path: t)
                if now?.kind != (e.kind == .file ? .file : .link) || (e.kind == .file && e.sha256 != nil && now?.size != e.bytes) { r.failures.append(ActionFailure(name: t, reason: "It is not as it was in the archive.")) }
            }
        }
        return (r, staging)
    }

    private struct Mover {
        let home: String, replacedFolder: String, replaces: Bool, total: Double, stopper: Stopper, tell: @Sendable (RestoreProgress) -> Void
        var restored = 0, same = 0, setAside = 0, seen = 0, kept = Set<String>(), failures: [ActionFailure] = []
        private var told = 0

        init(home: String, replacedFolder: String, replaces: Bool, total: Double, stopper: Stopper, tell: @escaping @Sendable (RestoreProgress) -> Void) {
            self.home = home; self.replacedFolder = replacedFolder; self.replaces = replaces; self.total = total; self.stopper = stopper; self.tell = tell
        }
        private mutating func fail(_ t: String, _ why: String) { failures.append(ActionFailure(name: t, reason: why)) }
        private func reason(_ e: Int32) -> String { e == EACCES || e == EPERM ? "It is locked or needs administrator rights." : String(cString: strerror(e)) + "." }
        private mutating func count(_ n: Int, _ path: String) {
            seen += n
            if seen - told >= 32 || told == 0 { told = seen; tell(RestoreProgress(step: .moving, fraction: 0.8 + 0.17 * min(Double(seen) / total, 1), path: path)) }
        }

        mutating func place(_ s: String, _ t: String) {
            if stopper.isStopped { return }
            guard let new = FileRecord(path: s) else { return }
            let now = FileRecord(path: t), missing = now == nil
            if missing, errno != ENOENT { return fail(t, reason(errno)) }
            if new.kind == .folder {
                if !missing { return BackupEngine.isFolder(t) ? inside(s, t) : fail(t, "A file is there now, so this folder was not restored.") }
                var files = 0; FileWalk.walk([s]) { if $0.kind != .folder { files += 1 } }
                let e = move(s, t)
                if e == 0 { restored += files; count(files, t) } else if e == EACCES || e == EPERM { rebuild(s, t) } else { fail(t, reason(e)) }
                return
            }
            count(1, t)
            guard let now else {
                let e = move(s, t)
                if e == 0 { restored += 1 } else { fail(t, reason(e)) }
                return
            }
            if now.kind == .folder { return fail(t, "A folder is there now, so this file was not restored.") }
            if isSame(s, new, t, now) { same += 1; return }
            guard replaces else { kept.insert(t); return }
            let aside = replacedFolder + (t.hasPrefix(home + "/") ? String(t.dropFirst(home.count)) : t)
            var e = move(t, aside)
            guard e == 0 else { return fail(t, "The current file could not be set aside, so it was kept. " + reason(e)) }
            e = move(s, t)
            if e == 0 { restored += 1; setAside += 1; return }
            // The current file goes back to where it was.
            if move(aside, t) == 0 { fail(t, reason(e)) } else { setAside += 1; fail(t, reason(e) + " The file that was there is now at \(aside).") }
        }
        private mutating func inside(_ s: String, _ t: String) {
            // Only the unpacked copy is opened up, so its files can be moved out.
            var st = stat(); if lstat(s, &st) == 0, st.st_mode & 0o700 != 0o700 { chmod(s, (st.st_mode & 0o7777) | 0o700) }
            Self.unlock(s)
            guard let list = try? FileManager.default.contentsOfDirectory(atPath: s) else { return fail(t, "It could not be read after unpacking.") }
            for n in list.sorted() { place(s + "/" + n, t + "/" + n) }
        }
        /// For a folder that macOS does not let move: a new one with the same content and settings.
        private mutating func rebuild(_ s: String, _ t: String) {
            var st = stat()
            guard lstat(s, &st) == 0, mkdir(t, 0o700) == 0 else { return fail(t, reason(errno)) }
            inside(s, t)
            copyfile(s, t, nil, copyfile_flags_t(COPYFILE_METADATA)); chmod(t, st.st_mode & 0o7777)
        }
        private func isSame(_ s: String, _ a: FileRecord, _ t: String, _ b: FileRecord) -> Bool {
            guard a.kind == b.kind else { return false }
            switch a.kind {
            case .file: return a.size == b.size && FileManager.default.contentsEqual(atPath: s, andPath: t)
            case .link: return (try? FileManager.default.destinationOfSymbolicLink(atPath: s)) == (try? FileManager.default.destinationOfSymbolicLink(atPath: t))
            default: return true
            }
        }
        private static let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
        /// Takes the lock off an unpacked item. Returns all its flags when it had one.
        @discardableResult private static func unlock(_ p: String) -> UInt32? {
            var s = stat()
            guard lstat(p, &s) == 0, s.st_flags & locks != 0, lchflags(p, s.st_flags & ~locks) == 0 else { return nil }
            return s.st_flags
        }
        /// Moves without ever replacing anything. Returns 0 or the error number.
        private func move(_ from: String, _ to: String) -> Int32 {
            // A file that was locked when it was saved is locked again in its place. A file of the user stays as it is.
            let flags = from.contains("/.orbit-restore-") ? Self.unlock(from) : nil
            let e = moveUnlocked(from, to)
            if let flags { lchflags(e == 0 ? to : from, flags) }
            return e
        }
        private func moveUnlocked(_ from: String, _ to: String) -> Int32 {
            let folder = (to as NSString).deletingLastPathComponent
            if !BackupEngine.isFolder(folder) {
                do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: folder.hasPrefix(replacedFolder) ? [.posixPermissions: 0o700] : nil) } catch { return EACCES }
            }
            if renameatx_np(AT_FDCWD, from, AT_FDCWD, to, UInt32(RENAME_EXCL)) == 0 { return 0 }
            let e = errno
            if e == ENOTSUP || e == EINVAL { return FileIdentity(path: to) != nil ? EEXIST : Darwin.rename(from, to) == 0 ? 0 : errno }
            // An unpacked file on another disk is copied; the unpacked one is cleared away later.
            // It gets its real name only when all of it is there.
            if e == EXDEV, from.contains("/.orbit-restore-") {
                let half = folder + "/.orbit-unfinished-" + UUID().uuidString
                guard copyfile(from, half, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC)) == 0 else { return errno == 0 ? EIO : errno }
                return BackupEngine.rename(half, to: to) == to ? 0 : EEXIST
            }
            return e
        }
    }
}
