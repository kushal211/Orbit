import Foundation
import OrbitCore

/// Backs up with tar and gzip, checks every archive, and restores. It never changes the files it reads.
public final class BackupEngine: BackupProviding, @unchecked Sendable {
    let home: String, remover: SafeRemover, dryRun: Bool, isOpen: @Sendable (String) -> Bool, certificates: Certificates
    /// For tests: called with a path right after an archive was written and before it is checked.
    var afterWriting: (@Sendable (String) -> Void)?
    private let lock = NSLock()
    private var current: Stopper?
    static let busy = "Another backup or restore is running. Wait until it has finished."

    public convenience init(remover: SafeRemover) {
        self.init(home: NSHomeDirectory(), remover: remover, dryRun: Orbit.isDryRun, keychain: NSHomeDirectory() + "/Library/Keychains/login.keychain-db") { Suggestions.isOpen($0) }
    }
    init(home: String, remover: SafeRemover, dryRun: Bool, keychain: String, isOpen: @escaping @Sendable (String) -> Bool) {
        self.home = FileWalk.real(home) ?? home; self.remover = remover; self.dryRun = dryRun; self.isOpen = isOpen; certificates = Certificates(path: keychain)
    }

    public func stop() { lock.withLock { current }?.stop() }
    /// One backup or restore at a time. Nil while another one is running.
    func begin() -> Stopper? { lock.withLock { guard current == nil else { return nil }; current = Stopper(); return current } }
    func end() { lock.withLock { current = nil } }
    private var isBusy: Bool { lock.withLock { current != nil } }
    /// File work blocks, so it stays off the threads that async code shares.
    static func work<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result(catching: f)) } }
    }
    /// Like work, for something that ends early when its task is cancelled.
    static func cancellable<T: Sendable>(_ f: @escaping @Sendable (Stopper) throws -> T) async throws -> T {
        let s = Stopper()
        return try await withTaskCancellationHandler { try await work { try f(s) } } onCancel: { s.stop() }
    }

    // MARK: Looking

    public func suggestions() async -> [BackupItem] {
        (try? await Self.work { [self] in Suggestions.withIcons(Suggestions.existing(home: home) + (((try? certificates.names().isEmpty) ?? false) ? [] : [Suggestions.certificates(certificates.path)])) }) ?? []
    }

    public func contents(of folder: String, showsHidden: Bool) async -> [BrowserEntry]? {
        try? await Self.work {
            // A linked folder is listed by its real place, but keeps its own path.
            let u = URL(fileURLWithPath: FileWalk.real(folder) ?? folder), keys: Set<URLResourceKey> = [.isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey]
            return try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: Array(keys), options: []).compactMap { e -> BrowserEntry? in
                let v = try? e.resourceValues(forKeys: keys), name = e.lastPathComponent
                guard showsHidden || !(name.hasPrefix(".") || v?.isHidden == true) else { return nil }
                let path = (folder as NSString).appendingPathComponent(name)
                return BrowserEntry(path: path, name: name, isFolder: v?.isDirectory == true, lockedReason: BackupChoices.wholePlaces.contains(path) ? "Open it and tick what is inside." : nil)
            }
            .sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    public func isFolder(_ path: String) async -> Bool {
        (try? await Self.work { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue }) ?? false
    }

    public func measure(_ paths: [String], excluding: [String]) async -> Int64 {
        (try? await Self.cancellable { s in
            var total: Int64 = 0
            let found = FileWalk.withTargets(paths)
            FileWalk.walk(found.roots, filter: .init(excluded: Set(FileWalk.excluded(excluding, links: found.links))), stop: { s.isStopped }) { total += $0.weight }
            return total
        }) ?? 0
    }

    public func savedBackups(in folder: URL) async -> [SavedBackup]? {
        try? await Self.work {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]).compactMap { u -> SavedBackup? in
                guard let (name, date) = BackupNames.parts(u.lastPathComponent) else { return nil }
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]), isFolder = v?.isDirectory == true
                // Certificates are saved as a folder, everything else as a file.
                guard isFolder == (name == nil) else { return nil }
                return SavedBackup(url: u, name: name ?? "Keychain certificates", date: date, bytes: isFolder ? nil : v?.fileSize.map(Int64.init), isCertificates: isFolder)
            }
            .sorted { $0.date != $1.date ? $0.date > $1.date : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    public func leftovers(in folder: URL) async -> [URL] {
        if isBusy { return [] }
        return (try? await Self.work { [self] in
            let made = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter(BackupNames.isPartial).sorted().map { folder.appendingPathComponent($0) }
            let unpacked = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).filter { $0.hasPrefix(".orbit-restore-") }.sorted().map { URL(fileURLWithPath: home + "/" + $0) }
            return made + unpacked
        }) ?? []
    }

    // MARK: Preparing

    public func prepare(_ choices: BackupChoices) async throws -> BackupPlan { try await Self.cancellable { [self] in try plan(choices, $0) } }

    private func plan(_ choices: BackupChoices, _ stopper: Stopper) throws -> BackupPlan {
        guard let chosen = choices.folder else { throw BackupProblem("Choose where to save first.") }
        guard let save = FileWalk.real(chosen), FileRecord(path: save)?.kind == .folder else { throw BackupProblem("The folder to save in is not there. Connect the drive or choose another folder.") }
        guard access(save, W_OK) == 0 else { throw BackupProblem("Orbit may not write in the folder to save in. Choose another one.") }

        let known = Suggestions.existing(home: home)
        let groups = known.filter { $0.kind == .group && choices.groups.contains($0.id) }
        var items = groups.compactMap { g -> BackupItem? in var g = g; g.paths.removeAll { choices.partState($0) == .none }; return g.paths.isEmpty ? nil : g }, gone: [String] = []
        for id in choices.groups.sorted() where id != "certificates" && !groups.contains(where: { $0.id == id }) {
            gone.append(Suggestions.groups.first { $0.id == id }?.title ?? (id.hasPrefix(Agent.foundPrefix) ? home + "/" + id.dropFirst(Agent.foundPrefix.count) : id))
        }
        // With the parts that are left out, so they do not get into the archive of a folder around them.
        let groupPaths = groups.flatMap(\.paths)
        for r in choices.roots where !groupPaths.contains(where: { r == $0 || r.hasPrefix($0 + "/") }) {
            if FileRecord(path: r) == nil { gone.append(r); continue }
            if BackupChoices.wholePlaces.contains(r) { throw BackupProblem("\(r) cannot be backed up as a whole. Open it and tick what is inside.") }
            items.append(known.first { $0.kind == .folder && $0.paths == [r] } ?? BackupItem(id: "path:" + r, title: (r as NSString).lastPathComponent, symbol: "folder", kind: .folder, paths: [r], archiveName: BackupNames.base(r), holdsSecrets: r == home || r.hasPrefix(home + "/.")))
        }
        var certificateNames: [String] = []
        if choices.groups.contains("certificates") {
            do { certificateNames = try certificates.names() } catch { throw BackupProblem("\(error.localizedDescription) Untick Keychain certificates to back up the rest.") }
            let c = Suggestions.certificates(certificates.path)
            if certificateNames.isEmpty { gone.append(c.title) } else { items.append(c) }
        }
        guard !items.isEmpty else { throw BackupProblem(gone.isEmpty ? "Tick something to back up first." : "Nothing that is ticked is still there.") }

        let stamp = BackupNames.stamp(Date()), names = BackupNames.unique(items.map { ($0.archiveName, $0.kind == .folder ? $0.paths.first : nil) })
        var p = BackupPlan(items: [], folder: URL(fileURLWithPath: save))
        p.gone = gone
        for (item, name) in zip(items, names) {
            if item.kind == .certificates { p.items.append(BackupPlanItem(item: item, outputName: "\(name)-\(stamp)", files: certificateNames.count)); continue }
            var i = BackupPlanItem(item: item, outputName: "\(name)-backup-\(stamp).tar.gz")
            // Only a group that is ticked has its own archive; otherwise its files belong to the folder around it.
            i.excluded = item.kind == .group ? choices.partsLeftOut(groups.first { $0.id == item.id }?.paths ?? []) : item.paths.flatMap { root in choices.exclusions(under: root) + groupPaths.filter { $0.hasPrefix(root + "/") } }
            let found = FileWalk.withTargets(item.paths)
            i.links = found.links; i.excluded = FileWalk.excluded(i.excluded, links: found.links)
            let done = FileWalk.walk(found.roots, filter: .init(excluded: Set(i.excluded), saveFolder: save), stop: { stopper.isStopped }, problem: { i.unreadable.append($0) }, otherDisk: { i.otherDrives.append($0) }, own: { i.ownBackups.append($0) }) { r in
                if r.kind != .folder { i.files += 1 }
                i.bytes += r.weight
                if r.isInCloud { i.cloudFiles += 1; i.cloudBytes += r.weight }
                if r.kind == .file, BackupNames.isBackup((r.path as NSString).lastPathComponent) { p.earlier.append(EarlierBackup(path: r.path, bytes: r.weight)) }
                if r.kind == .file, !r.isInCloud, access(r.path, R_OK) != 0 { i.unreadable.append(r.path) }
            }
            guard done else { throw CancellationError() }
            p.items.append(i)
        }
        p.earlier.sort { $0.bytes > $1.bytes }
        let v = Volume(save)
        p.volumeName = v.name; p.freeBytes = v.free; p.macFreeBytes = Volume(home).free
        p.maxFileBytes = v.format == "msdos" ? 4_294_967_295 : nil
        p.isOpenToAll = v.isOpenToAll
        p.isSameDisk = items.contains { i in i.paths.contains { Volume.disk($0) == v.diskName } }
        p.openApps = Self.openApps(items.flatMap(\.paths), home: home, isOpen: isOpen)
        return p
    }
    /// Open apps with files inside, around or at the given paths.
    static func openApps(_ paths: [String], home: String, isOpen: (String) -> Bool) -> [String] {
        Agent.known.filter { a in
            a.paths.contains { mine in let m = home + "/" + mine; return paths.contains { $0 == m || $0.hasPrefix(m + "/") || m.hasPrefix($0 + "/") } } && (a.apps.contains(where: isOpen) || a.tools.contains { isOpen("tool:" + $0) })
        }.map { $0.openName ?? $0.title }
    }

    public func commands(_ plan: BackupPlan) async -> [BackupCommand] { (try? await Self.work { [home] in TerminalCommand.all(plan, home: home) }) ?? [] }

    // MARK: Backing up

    public func run(_ plan: BackupPlan, password: String?) -> AsyncStream<BackupEvent> {
        guard let stopper = begin() else {
            return AsyncStream { $0.yield(.finished(BackupReport(results: plan.items.map { BackupResult(id: $0.id, title: $0.item.title, failure: Self.busy) }, folder: plan.folder))); $0.finish() }
        }
        return AsyncStream { out in
            Task.detached { [self] in
                let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Backing up")
                defer { ProcessInfo.processInfo.endActivity(awake) }
                var report = BackupReport(results: [], folder: plan.folder, wasDryRun: dryRun)
                if !dryRun {
                    let total = Double(max(plan.bytes, 1)), count = plan.items.count
                    var done = 0.0
                    for (n, i) in plan.runOrder.enumerated() {
                        if stopper.isStopped { break }
                        let share = Double(i.bytes) / total, before = done, failed = Set(report.results.filter { $0.output == nil }.map(\.id))
                        let tell: @Sendable (BackupProgress.Step, Double, String?) -> Void = { s, f, path in
                            var p = BackupProgress(title: i.item.title, index: n + 1, count: count, step: s, fraction: min(before + share * f, 1), path: path); p.failed = failed
                            out.yield(.progress(p))
                        }
                        let r = i.item.kind == .certificates ? await export(i, plan, password ?? "", tell) : await archive(i, plan, stopper, tell)
                        report.results.append(r.result)
                        if let l = r.leftover { report.leftovers.append(l) }
                        done += share
                        if r.endsRun { break }
                    }
                    for i in plan.items where !report.results.contains(where: { $0.id == i.id }) {
                        report.results.append(BackupResult(id: i.id, title: i.item.title, failure: stopper.isStopped ? "Stopped before it was backed up." : "Not started, because the drive is full or gone."))
                    }
                }
                report.wasStopped = stopper.isStopped; report.date = Date(); end()
                out.yield(.finished(report)); out.finish()
            }
        }
    }

    private struct Made: Sendable { var result: BackupResult, partial: String? = nil, endsRun = false, leftover: URL? = nil }

    private func archive(_ i: BackupPlanItem, _ plan: BackupPlan, _ stopper: Stopper, _ tell: @escaping @Sendable (BackupProgress.Step, Double, String?) -> Void) async -> Made {
        let after = afterWriting
        var m = (try? await Self.work { Self.make(i, plan, stopper, after, tell) }) ?? Made(result: BackupResult(id: i.id, title: i.item.title, failure: "It could not be started."))
        if let p = m.partial { m.leftover = await discard(p) }
        return m
    }

    /// Moves something Orbit left unfinished to the Trash. Returns it when that was not possible.
    func discard(_ path: String) async -> URL? {
        let u = URL(fileURLWithPath: path)
        guard FileIdentity(path: path) != nil else { return nil }
        let o = await remover.trash([ScanItem(id: path, title: u.lastPathComponent, paths: [PathEntry(url: u, isSelected: true)])])
        return o.trashed.isEmpty ? u : nil
    }

    private static func make(_ i: BackupPlanItem, _ plan: BackupPlan, _ stopper: Stopper, _ after: (@Sendable (String) -> Void)?, _ tell: @escaping @Sendable (BackupProgress.Step, Double, String?) -> Void) -> Made {
        var r = BackupResult(id: i.id, title: i.item.title)
        func failed(_ why: String, partial: String? = nil, ends: Bool = false) -> Made { r.failure = why; r.output = nil; return Made(result: r, partial: partial, endsRun: ends) }
        let save = plan.folder.path
        guard FileRecord(path: save)?.kind == .folder else { return failed("The folder to save in is no longer there.", ends: true) }

        // Orbit's own list of what must end up in the archive.
        tell(.listing, 0, nil)
        var records: [FileRecord] = []
        let filter = FileWalk.Filter(excluded: Set(i.excluded).union(plan.leftOut), saveFolder: save, skipsCloudFiles: plan.leavesOutCloudFiles)
        let roots = FileWalk.withTargets(i.item.paths).roots
        r.notIncluded = i.ownBackups
        for p in i.item.paths where FileRecord(path: p) == nil { r.missed.append(p) }
        let listed = FileWalk.walk(roots, filter: filter, downloads: !plan.leavesOutCloudFiles, stop: { stopper.isStopped }, problem: { r.missed.append($0) }, otherDisk: { r.notIncluded.append($0) }) { f in
            if f.kind == .special { r.skipped.append(f.path) } else { records.append(f) }
        }
        guard listed else { return failed("Stopped before it was backed up.") }
        guard !records.isEmpty else { return failed(r.missed.isEmpty ? "It holds nothing to back up." : "It could not be read or is no longer there.") }

        let final = save + "/" + i.outputName, partial = final + ".partial"
        // Made here first, so it is private from the start and never replaces a file.
        let fd = open(partial, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { let e = errno; return failed(e == ENOSPC ? "The drive is full." : "Orbit could not write in the folder to save in. \(String(cString: strerror(e))).", ends: [ENOSPC, EROFS, EIO, ENXIO, ENOENT].contains(e)) }
        close(fd)

        // A file that cannot be read to its end makes tar give up on the whole archive, so it is found and left out once.
        var seen: [Bool] = [], sums: [String?] = [], isSecondTry = false
        while true {
            var marks: [Int64] = [], sum: Int64 = 0; marks.reserveCapacity(records.count)
            for f in records { sum += f.weight; marks.append(sum) }
            let tar = TarTool(stopper: stopper), size = Double(max(sum, 1)), list = records, done = marks
            var failedAt: Int?
            do {
                failedAt = try tar.create(partial, members: records.map(\.member)) { n in
                    let k = min(n, list.count) - 1
                    tell(.writing, 0.8 * Double(done[k]) / size, list[k].path)
                }.failedAt
            } catch is CancellationError { return failed("Stopped before it was finished.", partial: partial) }
            catch {
                if FileRecord(path: save) == nil { return failed("The drive is no longer connected.", partial: partial, ends: true) }
                guard let e = error as? TarFailure, e.isWriteError else { return failed("tar ended with an error.", partial: partial) }
                return isFull(save) ? failed("The drive is full. Emptying the Trash frees the space of the unfinished file.", partial: partial, ends: true) : failed("The drive reported an error while the file was written.", partial: partial, ends: true)
            }
            after?(partial)

            // The check must read from the drive, not from memory that was never written to it.
            let out = open(partial, O_RDONLY); if out >= 0 { if fcntl(out, F_FULLFSYNC) != 0 { fsync(out) }; close(out) }
            tell(.checking, 0.8, nil)
            var place: [String: Int] = [:]; place.reserveCapacity(records.count)
            for (n, f) in records.enumerated() { place[f.member] = n }
            seen = [Bool](repeating: false, count: records.count); sums = [String?](repeating: nil, count: records.count)
            var isBroken = failedAt != nil
            if !isBroken {
                do {
                    try tar.entries(URL(fileURLWithPath: partial), progress: { tell(.checking, 0.8 + 0.1 * $0, nil) }) { e in
                        guard let n = place[e.path] else { return }
                        let f = records[n]
                        switch f.kind {
                        case .file: seen[n] = e.kind == .file && (e.bytes == f.size || (f.hasOtherNames && e.sha256 == nil)); sums[n] = e.sha256
                        case .folder: seen[n] = e.kind == .folder
                        case .link: seen[n] = e.kind == .link
                        case .special: break
                        }
                    }
                } catch is CancellationError { return failed("Stopped before it was checked.", partial: partial) }
                catch { isBroken = true }
            }
            if !isBroken { break }
            if FileRecord(path: save) == nil { return failed("The drive is no longer connected.", partial: partial, ends: true) }
            var bad = Set<String>()
            if !isSecondTry { for f in records where f.kind == .file { if stopper.isStopped { return failed("Stopped before it was finished.", partial: partial) }; if !canRead(f.path, { stopper.isStopped }) { bad.insert(f.path) } } }
            if stopper.isStopped { return failed("Stopped before it was finished.", partial: partial) }
            guard !bad.isEmpty else { return failed(isFull(save) ? "The drive is full. Emptying the Trash frees the space of the unfinished file." : "The archive could not be read back, so it was not kept.", partial: partial, ends: isFull(save)) }
            isSecondTry = true; r.missed += bad.sorted(); records.removeAll { bad.contains($0.path) }
        }
        // The content is compared too, because tar fills up with zeros what it could not read.
        let all = Double(max(records.reduce(0) { $0 + $1.weight }, 1))
        var compared = 0.0
        for (n, f) in records.enumerated() {
            if stopper.isStopped { return failed("Stopped before it was checked.", partial: partial) }
            // A file that is gone or different now was changed; one that is still the same was missed.
            func isChanged() -> Bool { FileRecord(path: f.path).map { f.differs(from: $0) } ?? true }
            if isChanged() { r.changed.append(f.path) } else if !seen[n] { r.missed.append(f.path) }
            else if let s = sums[n], hash(f.path, { stopper.isStopped }) != s {
                if stopper.isStopped { return failed("Stopped before it was checked.", partial: partial) }
                if isChanged() { r.changed.append(f.path) } else { r.missed.append(f.path) }
            }
            compared += Double(f.weight)
            if n % 32 == 0 || f.weight > 1 << 26 { tell(.checking, 0.9 + 0.1 * compared / all, f.path) }
        }

        guard let kept = rename(partial, to: final) else { return failed("The finished file could not get its name.", partial: partial) }
        r.output = URL(fileURLWithPath: kept); r.bytes = FileRecord(path: kept)?.size ?? 0
        return Made(result: r)
    }

    private static func isFull(_ folder: String) -> Bool { var s = statfs(); return statfs(folder, &s) == 0 && UInt64(s.f_bavail) * UInt64(s.f_bsize) < 16 << 20 }
    /// Reads a file to its end. A file that is gone counts as readable; the check reports it as changed.
    private static func canRead(_ p: String, _ stop: () -> Bool) -> Bool {
        let fd = open(p, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return errno == ENOENT || errno == EACCES || errno == EPERM }
        defer { close(fd) }
        return withUnsafeTemporaryAllocation(byteCount: 1 << 20, alignment: 16) { b in
            while !stop() { let n = read(fd, b.baseAddress, b.count); if n == 0 { return true }; if n < 0, errno != EINTR { return false } }
            return true
        }
    }

    /// Gives a finished file its name without ever replacing another one.
    static func rename(_ from: String, to: String) -> String? {
        let u = URL(fileURLWithPath: to), folder = u.deletingLastPathComponent().path, name = u.lastPathComponent
        let dot = name.hasSuffix(".tar.gz") ? name.index(name.endIndex, offsetBy: -7) : name.endIndex
        for k in 1..<1000 {
            let t = k == 1 ? to : "\(folder)/\(name[..<dot])-\(k)\(name[dot...])"
            if renameatx_np(AT_FDCWD, from, AT_FDCWD, t, UInt32(RENAME_EXCL)) == 0 { return t }
            if errno == EEXIST { continue }
            // Some drives cannot do both steps at once.
            guard errno == ENOTSUP || errno == EINVAL else { return nil }
            if FileIdentity(path: t) != nil { continue }
            return Darwin.rename(from, t) == 0 ? t : nil
        }
        return nil
    }

    private func export(_ i: BackupPlanItem, _ plan: BackupPlan, _ password: String, _ tell: @escaping @Sendable (BackupProgress.Step, Double, String?) -> Void) async -> Made {
        tell(.exporting, 0, nil)
        let certificates = certificates
        do {
            let r = try await Self.work { try certificates.export(to: plan.folder.appendingPathComponent(i.outputName), password: password) }
            var b = BackupResult(id: i.id, title: i.item.title, output: r.folder, bytes: r.bytes, missed: r.missed)
            b.note = r.keys == 0 ? "No private keys were saved, only the certificates." : r.keys == 1 ? "1 private key saved." : "\(r.keys) private keys saved."
            return Made(result: b)
        } catch let e as Certificates.Unfinished {
            return Made(result: BackupResult(id: i.id, title: i.item.title, failure: e.message), leftover: await discard(e.folder))
        } catch { return Made(result: BackupResult(id: i.id, title: i.item.title, failure: error.localizedDescription)) }
    }
}

struct Volume {
    var name = "", free: Int64 = 0, format = "", isOpenToAll = false, diskName = "", root = "/"
    init(_ path: String) {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return }
        func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        format = text(s.f_fstypename); root = text(s.f_mntonname)
        isOpenToAll = format == "msdos" || format == "exfat" || s.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0
        diskName = Self.whole(text(s.f_mntfromname))
        let u = URL(fileURLWithPath: path), v = try? u.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        name = v?.volumeName ?? ""
        let important = v?.volumeAvailableCapacityForImportantUsage ?? 0
        free = important > 0 ? important : Int64(v?.volumeAvailableCapacity ?? 0)
        // The volume that holds Home is the hidden data half of the startup disk.
        if root == "/System/Volumes/Data" { name = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? name }
    }
    static func disk(_ path: String) -> String { Volume(path).diskName }
    /// "/dev/disk3s5" is part of "/dev/disk3".
    private static func whole(_ d: String) -> String { d.range(of: #"^/dev/disk\d+"#, options: .regularExpression).map { String(d[$0]) } ?? d }
}
