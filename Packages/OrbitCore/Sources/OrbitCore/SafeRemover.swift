import Foundation

public enum Orbit {
    /// When true, no file or system setting may be changed anywhere in the app.
    public static let isDryRun = ProcessInfo.processInfo.environment["ORBIT_DRY_RUN"] == "1"
}

public struct TrashedFile: Sendable, Hashable { public let original: URL, trashed: URL }
public struct ActionFailure: Sendable, Hashable, Identifiable {
    public var id: String { name + reason }
    public let name: String, reason: String
    public init(name: String, reason: String) { self.name = name; self.reason = reason }
}
public struct ActionOutcome: Sendable {
    public var bytes: Int64, trashed: [TrashedFile], completedTasks: [String], failures: [ActionFailure], wasDryRun: Bool
    public init(bytes: Int64 = 0, trashed: [TrashedFile] = [], completedTasks: [String] = [], failures: [ActionFailure] = [], wasDryRun: Bool = Orbit.isDryRun) {
        self.bytes = bytes; self.trashed = trashed; self.completedTasks = completedTasks; self.failures = failures; self.wasDryRun = wasDryRun
    }
    public mutating func merge(_ o: ActionOutcome) {
        bytes += o.bytes; trashed += o.trashed; completedTasks += o.completedTasks; failures += o.failures; wasDryRun = wasDryRun || o.wasDryRun
    }
}

/// Moves one file to the Trash and returns where it went.
public protocol Trasher: Sendable { func trash(_ url: URL) throws -> URL }

public struct SystemTrasher: Trasher {
    public init() {}
    public func trash(_ url: URL) throws -> URL {
        var out: NSURL?
        do { try FileManager.default.trashItem(at: url, resultingItemURL: &out) }
        catch let e as NSError where e.code == NSFileWriteNoPermissionError || (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EACCES) || (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EPERM) {
            return try finderTrash(url)
        }
        guard let u = out as URL? else { throw CocoaError(.fileWriteUnknown) }
        return u
    }
    /// AppleScript follows a link when it turns a path into an alias, so Finder would remove what the link points to.
    static func mayAskFinder(_ url: URL) -> Bool {
        var s = stat()
        return lstat(url.path, &s) == 0 && s.st_mode & S_IFMT != S_IFLNK
    }
    /// Finder shows the standard administrator prompt and keeps the item in the Trash.
    private func finderTrash(_ url: URL) throws -> URL {
        guard Self.mayAskFinder(url) else { throw CocoaError(.fileWriteNoPermission) }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // The path is passed as an argument, never spliced into the script.
        p.arguments = ["-e", "on run argv", "-e", "set f to POSIX file (item 1 of argv) as alias", "-e", "with timeout of 900 seconds", "-e", "tell application \"Finder\" to set r to (delete f) as alias", "-e", "end timeout",
                       "-e", "return POSIX path of r", "-e", "end run", "--", url.path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        p.waitUntilExit()
        guard p.terminationStatus == 0, out.hasPrefix("/") else { throw CocoaError(.fileWriteNoPermission) }
        return URL(fileURLWithPath: out)
    }
}

public enum RemovalRefusal: Error, Equatable, Sendable {
    case notAbsolute, missing, protected, outsideAllowedFolders, symlinkedParent, changedSinceScan, mountPoint, containsUnticked
    public var message: String {
        switch self {
        case .notAbsolute: "The path is not valid."
        case .missing: "It is no longer there."
        case .protected: "This location is protected, so Orbit never removes it."
        case .outsideAllowedFolders: "This is outside the folders Orbit may clean."
        case .symlinkedParent: "Its folder is a link to another place."
        case .changedSinceScan: "It changed after the scan. Scan again to review it."
        case .mountPoint: "This is a disk, not a folder."
        case .containsUnticked: "Something inside it is not ticked, so the folder stays."
        }
    }
}

/// Decides whether a path may be removed. Comparison ignores case, because the default Mac file system does.
public struct RemovalPolicy: Sendable {
    let home: String
    let allowedRoots: [String]
    private let readIgnored: @Sendable () -> [String]
    public init(home: String = NSHomeDirectory(), extraAllowedRoots: [String] = [], ignoredPaths: [String] = []) {
        self.init(home: home, extraAllowedRoots: extraAllowedRoots, currentIgnoredPaths: { ignoredPaths })
    }
    /// Reads the ignored list at every check, so a change in Settings counts at once and not after a restart.
    public init(home: String = NSHomeDirectory(), extraAllowedRoots: [String] = [], currentIgnoredPaths: @escaping @Sendable () -> [String]) {
        self.home = Self.real(home) ?? home
        allowedRoots = ([self.home, "/Applications", "/Library", "/Users/Shared", "/private/var/log", "/private/var/folders", "/Volumes"]
            + extraAllowedRoots.map { Self.real($0) ?? $0 }).map { $0.lowercased() }
        readIgnored = currentIgnoredPaths
    }
    static func real(_ p: String) -> String? {
        guard let r = realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
    static func normal(_ p: String) -> String {
        for x in ["/var", "/tmp", "/etc"] where p == x || p.hasPrefix(x + "/") { return "/private" + p }
        return p
    }
    static let homeTrees = [".ssh", ".gnupg", ".aws", ".kube", ".trash", "library/keychains", "library/mobile documents", "library/cloudstorage", "library/mail",
        "library/messages", "library/photos", "library/accounts", "library/calendars", "library/reminders", "library/application support/addressbook",
        "library/application support/com.apple.tcc", "library/identityservices", "library/passes", "library/group containers/group.com.apple.notes",
        "library/containers/com.apple.notes", "library/application support/mobilesync"]
    static let systemTrees = ["/library/keychains", "/library/apple", "/library/systemextensions", "/library/preferences/systemconfiguration", "/library/security", "/library/developer/privateframeworks"]
    static let homeExact = ["desktop", "documents", "downloads", "library", "movies", "music", "pictures", "public", "applications", "developer", "sites", ".config", ".local", ".local/share", ".local/bin", ".cache"]

    /// Throws when `url` must not be removed. Checked at scan time (to hide checkboxes) and again right before removal.
    public func check(_ url: URL, identity: FileIdentity? = nil) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0), !url.pathComponents.contains("..") else { throw RemovalRefusal.notAbsolute }
        let path = Self.normal(url.standardizedFileURL.path), low = path.lowercased(), h = home.lowercased()
        func under(_ root: String) -> Bool { low.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
        if allowedRoots.contains(low) || low == "/" { throw RemovalRefusal.protected }
        guard allowedRoots.contains(where: under) else { throw RemovalRefusal.outsideAllowedFolders }
        // An ignored folder protects itself, its contents and every parent that contains it.
        let ignored = readIgnored().map { Self.normal($0).lowercased() }
        if ignored.contains(where: { low == $0 || under($0) || $0.hasPrefix(low + "/") }) { throw RemovalRefusal.protected }
        let home1 = Self.homeExact.map { h + "/" + $0 }, trees = Self.homeTrees.map { h + "/" + $0 } + Self.systemTrees
        // Backups may be removed one at a time, never as a whole.
        let backup = h + "/library/application support/mobilesync/backup"
        let isOneBackup = low.hasPrefix(backup + "/") && !low.dropFirst(backup.count + 1).contains("/")
        if home1.contains(low) { throw RemovalRefusal.protected }
        if !isOneBackup, trees.contains(where: { low == $0 || under($0) || $0.hasPrefix(low + "/") }) { throw RemovalRefusal.protected }
        let parent = (low as NSString).deletingLastPathComponent
        // Never a whole top-level Library folder, such as ~/Library/Preferences.
        if parent == h + "/library" || parent == "/library" || low == "/applications/utilities" { throw RemovalRefusal.protected }
        if parent == "/volumes" { throw RemovalRefusal.mountPoint }
        let parts = low.split(separator: "/")
        if parts.contains(where: { $0.hasSuffix(".photoslibrary") || $0.hasSuffix(".musiclibrary") || $0.hasSuffix(".tvlibrary") }) { throw RemovalRefusal.protected }
        if low.hasSuffix("/orbit.app") || low.contains("/com.kushal.orbit.") { throw RemovalRefusal.protected }

        var s = stat()
        guard lstat(path, &s) == 0 else { throw RemovalRefusal.missing }
        let realParent = Self.real((path as NSString).deletingLastPathComponent)
        guard let realParent, realParent.lowercased() == parent else { throw RemovalRefusal.symlinkedParent }
        var ps = stat()
        if lstat(realParent, &ps) == 0, ps.st_dev != s.st_dev { throw RemovalRefusal.mountPoint }
        if let identity, identity != FileIdentity(path: path) { throw RemovalRefusal.changedSinceScan }
    }
    public func allows(_ url: URL) -> Bool { (try? check(url)) != nil }
}

/// The only type in Orbit that removes files. It moves them to the Trash and can put them back.
public actor SafeRemover {
    public nonisolated let policy: RemovalPolicy
    private let trasher: Trasher
    private let dryRun: Bool
    public init(policy: RemovalPolicy = RemovalPolicy(), trasher: Trasher = SystemTrasher(), dryRun: Bool = Orbit.isDryRun) {
        self.policy = policy; self.trasher = trasher; self.dryRun = dryRun
    }

    /// Trashes the selected, removable paths of unprotected .trashPaths items.
    public func trash(_ items: [ScanItem], progress: ProgressHandler = { _ in }) async -> ActionOutcome {
        var entries: [PathEntry] = [], seen = Set<String>()
        for i in items where i.protectedReason == nil && i.action == .trashPaths {
            for p in i.paths where p.isSelected && p.isRemovable && seen.insert(p.url.path.lowercased()).inserted { entries.append(p) }
        }
        // A folder must not take along something inside it that was offered and left unticked.
        var blocked = Set<String>()
        for i in items where i.protectedReason == nil && i.action == .trashPaths {
            for p in i.paths where p.isRemovable && !p.isSelected && !seen.contains(p.url.path.lowercased()) {
                var u = (p.url.path.lowercased() as NSString).deletingLastPathComponent
                while u.count > 1 { if seen.contains(u) { blocked.insert(u) }; u = (u as NSString).deletingLastPathComponent }
            }
        }
        // A selected folder already covers anything selected inside it.
        let all = seen.subtracting(blocked)
        entries.removeAll { e in
            var p = (e.url.path.lowercased() as NSString).deletingLastPathComponent
            while p.count > 1 { if all.contains(p) { return true }; p = (p as NSString).deletingLastPathComponent }
            return false
        }
        var out = ActionOutcome(wasDryRun: dryRun)
        for (n, e) in entries.enumerated() {
            if Task.isCancelled { out.failures.append(.init(name: "Remaining items", reason: "Stopped before they were removed.")); break }
            progress(ScanProgress(fraction: Double(n) / Double(entries.count), step: "Moving to Trash", currentPath: e.displayPath, bytesFound: out.bytes))
            do {
                // An entry without an identity was missing or unreadable at scan time.
                guard let id = e.identity else { throw RemovalRefusal.changedSinceScan }
                if blocked.contains(e.url.path.lowercased()) { throw RemovalRefusal.containsUnticked }
                try policy.check(e.url, identity: id)
                if !dryRun { out.trashed.append(TrashedFile(original: e.url, trashed: try trasher.trash(e.url))) }
                out.bytes += e.bytes ?? 0
            } catch let r as RemovalRefusal { out.failures.append(.init(name: e.displayPath, reason: r.message)) }
            catch { out.failures.append(.init(name: e.displayPath, reason: error.localizedDescription)) }
        }
        progress(ScanProgress(fraction: 1, step: "Done", bytesFound: out.bytes))
        return out
    }

    /// Puts files back. Never overwrites something that now exists at the original path.
    public func restore(_ files: [TrashedFile]) async -> [ActionFailure] {
        guard !dryRun else { return [] }
        return files.compactMap { f in
            if FileIdentity(path: f.original.path) != nil { return .init(name: f.original.path, reason: "Something else is there now. The removed copy is still in the Trash.") }
            do {
                try FileManager.default.createDirectory(at: f.original.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: f.trashed, to: f.original); return nil
            } catch { return .init(name: f.original.path, reason: error.localizedDescription) }
        }
    }
}
