import Foundation
import OrbitCore

/// One file as it was when Orbit looked at it.
struct FileRecord: Sendable {
    enum Kind: Sendable { case file, folder, link, special }
    let path: String, kind: Kind, size: Int64
    /// Bytes that really have to be read. Less than the size for files with holes.
    let weight: Int64
    let seconds: Int, nanoseconds: Int
    let hasOtherNames: Bool
    /// Only in iCloud; reading it downloads it.
    let isInCloud: Bool

    init(path: String, _ s: stat) {
        self.path = path; size = Int64(s.st_size); seconds = s.st_mtimespec.tv_sec; nanoseconds = s.st_mtimespec.tv_nsec
        switch s.st_mode & S_IFMT { case S_IFREG: kind = .file; case S_IFDIR: kind = .folder; case S_IFLNK: kind = .link; default: kind = .special }
        isInCloud = s.st_flags & UInt32(SF_DATALESS) != 0
        hasOtherNames = kind == .file && s.st_nlink > 1
        weight = kind != .file ? 0 : isInCloud || s.st_flags & UInt32(UF_COMPRESSED) != 0 ? size : min(size, Int64(s.st_blocks) * 512)
    }
    init?(path: String) { var s = stat(); guard lstat(path, &s) == 0 else { return nil }; self.init(path: path, s) }
    /// The member name inside an archive.
    var member: String { String(path.drop { $0 == "/" }) }
    func differs(from o: FileRecord) -> Bool { kind != o.kind || (kind != .folder && (size != o.size || seconds != o.seconds || nanoseconds != o.nanoseconds)) }
}

enum FileWalk {
    struct Filter: Sendable {
        var excluded: Set<String> = []
        /// Finished and unfinished backups directly inside this folder are left out.
        var saveFolder: String?
        var skipsCloudFiles = false
        func leavesOut(_ path: String) -> Bool { excluded.contains(path) || isOwnBackup(path) }
        func isOwnBackup(_ path: String) -> Bool {
            guard let saveFolder, (path as NSString).deletingLastPathComponent == saveFolder else { return false }
            return BackupNames.isOwnOutput((path as NSString).lastPathComponent)
        }
    }

    /// Visits everything at and below the roots. Never follows links or enters another disk.
    /// - Parameter downloads: false keeps macOS from downloading iCloud folders just to list them.
    /// - Parameter otherDisk: called with a folder where another disk is connected. Its files are not visited.
    /// - Parameter own: called with a backup in the save folder that is left out.
    /// - Returns: false when it was stopped.
    @discardableResult static func walk(_ roots: [String], filter: Filter = Filter(), downloads: Bool = false, stop: () -> Bool = { false }, problem: (String) -> Void = { _ in }, otherDisk: (String) -> Void = { _ in }, own: (String) -> Void = { _ in }, visit: (FileRecord) -> Void) -> Bool {
        let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, downloads ? IOPOL_MATERIALIZE_DATALESS_FILES_ON : IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, before) }
        for root in separate(roots) where !filter.leavesOut(root) {
            guard let c = strdup(root) else { continue }
            defer { free(c) }
            var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
            guard let f = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { problem(root); continue }
            defer { fts_close(f) }
            var n = 0, device: dev_t?
            while true {
                errno = 0
                guard let e = fts_read(f) else { if errno != 0 { problem(root) }; break }
                n += 1
                if n % 64 == 0, stop() { return false }
                let info = Int32(e.pointee.fts_info)
                if info == FTS_DP { continue }
                let path = String(cString: e.pointee.fts_path)
                if filter.leavesOut(path) { if !filter.excluded.contains(path) { own(path) }; fts_set(f, e, FTS_SKIP); continue }
                switch info {
                case FTS_DNR, FTS_ERR, FTS_NS, FTS_DC: problem(path)
                default:
                    guard let s = e.pointee.fts_statp else { problem(path); continue }
                    let r = FileRecord(path: path, s.pointee)
                    if device == nil { device = s.pointee.st_dev } else if r.kind == .folder, s.pointee.st_dev != device { otherDisk(path) }
                    if r.isInCloud, filter.skipsCloudFiles { fts_set(f, e, FTS_SKIP); continue }
                    visit(r)
                }
            }
        }
        return !stop()
    }
    /// Drops a root that sits inside another one.
    static func separate(_ roots: [String]) -> [String] {
        var out: [String] = []
        for r in Set(roots).sorted(by: { ($0.count, $0) < ($1.count, $1) }) where !out.contains(where: { r.hasPrefix($0 == "/" ? "/" : $0 + "/") }) { out.append(r) }
        return out.sorted()
    }
    /// A linked item is backed up together with what it points to.
    static func withTargets(_ paths: [String]) -> (roots: [String], links: [String: String]) {
        var links: [String: String] = [:], all = paths
        for p in paths where FileRecord(path: p)?.kind == .link {
            guard let end = real(p), end != p else { continue }
            links[p] = end; all.append(end)
            // A link can point to another link. Each one is needed to get to the end again.
            var at = p
            for _ in 0..<32 {
                guard let to = try? FileManager.default.destinationOfSymbolicLink(atPath: at) else { break }
                let next = to.hasPrefix("/") ? to : (at as NSString).deletingLastPathComponent + "/" + to, last = (next as NSString).lastPathComponent
                guard last != "..", last != ".", let folder = real((next as NSString).deletingLastPathComponent) else { break }
                at = (folder == "/" ? "" : folder) + "/" + last
                guard FileRecord(path: at)?.kind == .link else { break }
                all.append(at)
            }
        }
        return (separate(all), links)
    }
    /// Paths left out below a linked folder also name the real place, because that is where the files are.
    static func excluded(_ paths: [String], links: [String: String]) -> [String] {
        paths + paths.flatMap { e in links.compactMap { l, to in e.hasPrefix(l + "/") ? to + e.dropFirst(l.count) : nil } }.sorted()
    }
    static func real(_ p: String) -> String? {
        guard let r = realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
}

enum BackupNames {
    private static let stampPattern = #"\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d"#
    static func isOwnOutput(_ name: String) -> Bool {
        name.range(of: "^(.+-backup-\(stampPattern)(-\\d+)?\\.tar\\.gz(\\.partial)?|Keychain-\(stampPattern)(-\\d+)?(\\.partial)?)$", options: .regularExpression) != nil
    }
    /// What a finished backup is called and when it was made. The name is nil for certificates.
    static func parts(_ file: String) -> (name: String?, date: Date)? {
        guard isOwnOutput(file), !isPartial(file), let r = file.range(of: stampPattern, options: [.regularExpression, .backwards]), let d = formatter.date(from: String(file[r])) else { return nil }
        // "-backup-" or "Keychain-" stands before the date.
        return (file.hasSuffix(".tar.gz") ? String(file[..<r.lowerBound].dropLast(8)) : nil, d)
    }
    static func isBackup(_ name: String) -> Bool { name.hasSuffix(".tar.gz") && name.contains("-backup-") }
    static func isPartial(_ name: String) -> Bool { name.hasSuffix(".partial") && isOwnOutput(name) }
    static func stamp(_ d: Date) -> String {
        formatter.string(from: d)
    }
    private static var formatter: DateFormatter { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"; return f }
    /// ".agents" becomes "agents", as in the user's own commands.
    static func base(_ path: String) -> String {
        let n = (path as NSString).lastPathComponent, s = String(n.drop { $0 == "." })
        return s.isEmpty || s == "/" ? "Disk" : s
    }
    /// Different names for items that share one: first with the parent folder in front, then with a number.
    static func unique(_ items: [(base: String, path: String?)]) -> [String] {
        var counts: [String: Int] = [:], used = Set<String>()
        for i in items { counts[i.base.lowercased(), default: 0] += 1 }
        return items.map { i in
            var n = i.base
            if counts[i.base.lowercased()]! > 1, let p = i.path { n = base((p as NSString).deletingLastPathComponent) + "-" + i.base }
            // A file name can have 255 bytes, and the date and ending need some of them.
            while n.utf8.count > 190 { n.removeLast() }
            var out = n, k = 2
            while !used.insert(out.lowercased()).inserted { out = "\(n)-\(k)"; k += 1 }
            return out
        }
    }
}
