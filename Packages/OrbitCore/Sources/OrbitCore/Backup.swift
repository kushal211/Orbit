import Foundation

// MARK: Choosing

/// Something that can be backed up as one archive.
public struct BackupItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case group, folder, certificates }
    public let id: String
    public var title: String, symbol: String, kind: Kind
    /// Only paths that exist.
    public var paths: [String]
    /// The start of the file name, such as "claude" in claude-backup-….tar.gz.
    public var archiveName: String
    /// Can contain keys or logins.
    public var holdsSecrets: Bool
    /// An AI tool.
    public var isAgent = false
    /// Why it is offered, when that is not obvious.
    public var note: String?
    /// An installed app whose icon stands for it.
    public var iconPath: String?
    public init(id: String, title: String, symbol: String, kind: Kind, paths: [String], archiveName: String, holdsSecrets: Bool = false) {
        self.id = id; self.title = title; self.symbol = symbol; self.kind = kind; self.paths = paths; self.archiveName = archiveName; self.holdsSecrets = holdsSecrets
    }
}

/// What one backup held, to tick the same again.
public struct BackupSelection: Codable, Equatable, Sendable {
    public var ticked: Set<String> = [], excluded: Set<String> = [], groups: Set<String> = [], leftOut: Set<String> = []
    public init() {}
    /// How many archives it makes.
    public var count: Int { var c = BackupChoices(); c.selection = self; return groups.count + c.roots.count }
}

/// What the user ticked. Kept between backups.
public struct BackupChoices: Codable, Equatable, Sendable {
    public private(set) var ticked: Set<String> = [], excluded: Set<String> = []
    /// Ids of ticked groups, which always keep their own archive.
    public var groups: Set<String> = []
    public var folder: String?
    public var showsHidden = false
    /// Paths of ticked groups, or inside them, that are not backed up.
    public private(set) var leftOut: Set<String> = []
    /// Rows in place of icons.
    public var showsList = false
    /// What the last backup held. Nil before the first one.
    public var last: BackupSelection?
    /// Folders that backups were saved in, newest first.
    public private(set) var recentFolders: [String] = []
    public init() {}
    private enum CodingKeys: String, CodingKey { case ticked, excluded, groups, folder, showsHidden, leftOut, showsList, last, recentFolders }
    /// Choices saved by an earlier version lack the newer parts.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        ticked = try c.decodeIfPresent(Set<String>.self, forKey: .ticked) ?? []; excluded = try c.decodeIfPresent(Set<String>.self, forKey: .excluded) ?? []
        groups = try c.decodeIfPresent(Set<String>.self, forKey: .groups) ?? []; folder = try c.decodeIfPresent(String.self, forKey: .folder)
        showsHidden = try c.decodeIfPresent(Bool.self, forKey: .showsHidden) ?? false; leftOut = try c.decodeIfPresent(Set<String>.self, forKey: .leftOut) ?? []
        showsList = try c.decodeIfPresent(Bool.self, forKey: .showsList) ?? false; last = try c.decodeIfPresent(BackupSelection.self, forKey: .last)
        recentFolders = try c.decodeIfPresent([String].self, forKey: .recentFolders) ?? []
    }
    /// Only the ticks, without where to save and how to show them.
    public var selection: BackupSelection {
        get { var s = BackupSelection(); s.ticked = ticked; s.excluded = excluded; s.groups = groups; s.leftOut = leftOut; return s }
        set { ticked = newValue.ticked; excluded = newValue.excluded; groups = newValue.groups; leftOut = newValue.leftOut }
    }
    public mutating func save(in path: String) { folder = path; recentFolders = Array(([path] + recentFolders.filter { $0 != path }).prefix(4)) }
    /// Places that are too large to be one archive. They can be opened, not ticked.
    public static let wholePlaces: Set<String> = ["/", "/Volumes", "/System", "/Users", "/dev"]

    static func isInside(_ p: String, _ folder: String) -> Bool { p.hasPrefix(folder == "/" ? "/" : folder + "/") && p != folder }
    /// The nearest decision at or above a path counts.
    public func covers(_ path: String) -> Bool {
        var p = path
        while true {
            if excluded.contains(p) { return false }
            if ticked.contains(p) { return true }
            if p == "/" || p.isEmpty { return false }
            p = (p as NSString).deletingLastPathComponent
        }
    }
    public func state(_ path: String) -> ScanItem.Selection {
        if covers(path) { return excluded.contains { Self.isInside($0, path) } ? .some : .all }
        return ticked.contains { Self.isInside($0, path) } ? .some : .none
    }
    public mutating func toggle(_ path: String) {
        let off = state(path) == .all
        ticked = ticked.filter { $0 != path && !Self.isInside($0, path) }
        excluded = excluded.filter { $0 != path && !Self.isInside($0, path) }
        if off { if covers(path) { excluded.insert(path) } } else if !covers(path) { ticked.insert(path) }
    }
    // MARK: Parts of a group

    /// The state of something that belongs to a ticked group.
    public func partState(_ path: String) -> ScanItem.Selection {
        if leftOut.contains(where: { $0 == path || Self.isInside(path, $0) }) { return .none }
        return leftOut.contains { Self.isInside($0, path) } ? .some : .all
    }
    public mutating func togglePart(_ path: String) {
        let s = partState(path)
        leftOut = leftOut.filter { $0 != path && !Self.isInside($0, path) }
        if s == .all { leftOut.insert(path) }
    }
    /// What is left out at or below the paths of a group.
    public func partsLeftOut(_ paths: [String]) -> [String] { leftOut.filter { o in paths.contains { o == $0 || Self.isInside(o, $0) } }.sorted() }
    public mutating func includeAllParts(_ paths: [String]) { leftOut.subtract(partsLeftOut(paths)) }

    /// The paths that become an archive of their own.
    public var roots: [String] { ticked.filter { $0 == "/" || !covers(($0 as NSString).deletingLastPathComponent) }.sorted() }
    public func exclusions(under root: String) -> [String] { excluded.filter { Self.isInside($0, root) }.sorted() }
    public var isEmpty: Bool { ticked.isEmpty && groups.isEmpty }
}

/// One row of the file browser.
public struct BrowserEntry: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String, name: String, isFolder: Bool
    /// Non-nil when it can be opened but not ticked.
    public var lockedReason: String?
    public init(path: String, name: String, isFolder: Bool, lockedReason: String? = nil) { self.path = path; self.name = name; self.isFolder = isFolder; self.lockedReason = lockedReason }
}

// MARK: Backup

/// One archive that is about to be made.
public struct BackupPlanItem: Identifiable, Hashable, Sendable {
    public var item: BackupItem
    public var id: String { item.id }
    public var excluded: [String]
    public var outputName: String
    public var bytes: Int64, files: Int
    public var unreadable: [String], cloudFiles: Int, cloudBytes: Int64
    /// Links among the paths, and the real place that is backed up with them.
    public var links: [String: String]
    /// Other drives that are connected inside the folders. Their files are not in the backup.
    public var otherDrives: [String] = []
    /// Orbit's own backups in the folder to save in, which are not backed up again.
    public var ownBackups: [String] = []
    public init(item: BackupItem, excluded: [String] = [], outputName: String, bytes: Int64 = 0, files: Int = 0, unreadable: [String] = [], cloudFiles: Int = 0, cloudBytes: Int64 = 0, links: [String: String] = [:]) {
        self.item = item; self.excluded = excluded; self.outputName = outputName; self.bytes = bytes; self.files = files
        self.unreadable = unreadable; self.cloudFiles = cloudFiles; self.cloudBytes = cloudBytes; self.links = links
    }
}
public struct EarlierBackup: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String, bytes: Int64
    public init(path: String, bytes: Int64) { self.path = path; self.bytes = bytes }
}
/// Everything the review shows. The backup does exactly this.
public struct BackupPlan: Sendable, Identifiable {
    public let id = UUID()
    public var items: [BackupPlanItem], folder: URL
    /// Remembered paths, or names of suggested items, that no longer exist.
    public var gone: [String] = []
    public var volumeName = "", freeBytes: Int64 = 0, macFreeBytes: Int64 = 0
    /// The files and the backup are on the same disk.
    public var isSameDisk = false
    /// The largest file the drive's format can hold, or nil without a limit.
    public var maxFileBytes: Int64?
    /// The drive cannot limit files to one user.
    public var isOpenToAll = false
    public var earlier: [EarlierBackup] = [], openApps: [String] = []
    /// Chosen in the review.
    public var leftOut: Set<String> = [], leavesOutCloudFiles = false
    public init(items: [BackupPlanItem], folder: URL) { self.items = items; self.folder = folder }
    public var cloudFiles: Int { items.reduce(0) { $0 + $1.cloudFiles } }
    public var cloudBytes: Int64 { items.reduce(0) { $0 + $1.cloudBytes } }
    public var bytes: Int64 {
        items.reduce(0) { $0 + $1.bytes } - earlier.reduce(0) { $0 + (leftOut.contains($1.path) ? $1.bytes : 0) } - (leavesOutCloudFiles ? cloudBytes : 0)
    }
    public var needsPassword: Bool { items.contains { $0.item.kind == .certificates } }
    /// Certificates first: macOS may ask for a password, and the user is still here.
    public var runOrder: [BackupPlanItem] { items.filter { $0.item.kind == .certificates } + items.filter { $0.item.kind != .certificates } }
}

/// One archive of a plan as a tar command.
public struct BackupCommand: Identifiable, Hashable, Sendable {
    public let id: String, title: String, text: String
    public init(id: String, title: String, text: String) { self.id = id; self.title = title; self.text = text }
}

public struct BackupProgress: Hashable, Sendable {
    public enum Step: String, Sendable { case listing, writing, checking, exporting }
    public var title: String, index: Int, count: Int, step: Step
    /// Of everything, 0...1.
    public var fraction: Double, path: String?
    /// Ids of the items that were tried and could not be saved.
    public var failed: Set<String> = []
    public init(title: String = "", index: Int = 0, count: Int = 1, step: Step = .listing, fraction: Double = 0, path: String? = nil) {
        self.title = title; self.index = index; self.count = count; self.step = step; self.fraction = fraction; self.path = path
    }
}
public struct BackupResult: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String, output: URL?, bytes: Int64
    /// Expected, but not in the backup.
    public var missed: [String]
    /// Changed on disk while it was read.
    public var changed: [String]
    /// Sockets and pipes, which hold no data.
    public var skipped: [String]
    public var failure: String?
    /// Left out on purpose, and shown in the review before.
    public var notIncluded: [String] = []
    /// Something worth knowing about a saved item.
    public var note: String?
    public init(id: String, title: String, output: URL? = nil, bytes: Int64 = 0, missed: [String] = [], changed: [String] = [], skipped: [String] = [], failure: String? = nil) {
        self.id = id; self.title = title; self.output = output; self.bytes = bytes; self.missed = missed; self.changed = changed; self.skipped = skipped; self.failure = failure
    }
    public var isComplete: Bool { output != nil && failure == nil && missed.isEmpty && changed.isEmpty }
}
public struct BackupReport: Sendable {
    public var results: [BackupResult], folder: URL?, date: Date, wasStopped: Bool, wasDryRun: Bool
    /// Unfinished files that could not be moved to the Trash.
    public var leftovers: [URL]
    public init(results: [BackupResult], folder: URL? = nil, date: Date = Date(), wasStopped: Bool = false, wasDryRun: Bool = false, leftovers: [URL] = []) {
        self.results = results; self.folder = folder; self.date = date; self.wasStopped = wasStopped; self.wasDryRun = wasDryRun; self.leftovers = leftovers
    }
    public var isComplete: Bool { !results.isEmpty && !wasStopped && !wasDryRun && results.allSatisfy(\.isComplete) }
}
public enum BackupEvent: Sendable { case progress(BackupProgress), finished(BackupReport) }

// MARK: Restore

/// A backup that Orbit or its Terminal commands made earlier.
public struct SavedBackup: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL, name: String, date: Date, bytes: Int64?
    /// A folder with .p12 files, which Keychain Access opens.
    public var isCertificates: Bool
    public init(url: URL, name: String, date: Date, bytes: Int64?, isCertificates: Bool = false) { self.url = url; self.name = name; self.date = date; self.bytes = bytes; self.isCertificates = isCertificates }
}

public struct ArchiveEntry: Hashable, Sendable {
    public enum Kind: Sendable { case file, folder, link, other }
    /// Relative to the root of the disk, as stored.
    public let path: String
    public var kind: Kind, bytes: Int64
    /// Nil for folders, links and second names of the same file.
    public var sha256: String?, linkTarget: String?
    public init(path: String, kind: Kind, bytes: Int64 = 0, sha256: String? = nil, linkTarget: String? = nil) { self.path = path; self.kind = kind; self.bytes = bytes; self.sha256 = sha256; self.linkTarget = linkTarget }
}
/// The content of an archive that was read to the end without an error.
public struct ArchiveInfo: Sendable {
    public let url: URL, identity: FileIdentity?, modified: Date?
    public var entries: [ArchiveEntry]
    public init(url: URL, identity: FileIdentity?, modified: Date?, entries: [ArchiveEntry]) {
        self.url = url; self.identity = identity; self.modified = modified; self.entries = entries
        bytes = entries.reduce(0) { $0 + $1.bytes }
        let all = Set(entries.map(\.path))
        roots = entries.map(\.path).filter { !all.contains(($0 as NSString).deletingLastPathComponent) }
        items = entries.reduce(0) { $0 + ($1.kind == .folder ? 0 : 1) }
    }
    public let bytes: Int64
    /// The top paths, without everything inside them.
    public let roots: [String]
    /// Without folders.
    public let items: Int
}
public enum RestorePlace: Hashable, Sendable { case original, folder(URL) }
public struct RestoreChange: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable { case new, different, same, blocked(String) }
    public var id: String { path }
    /// Where it goes on this Mac.
    public let path: String
    public var state: State, bytes: Int64
    /// Files in a new folder that is listed as one row.
    public var files: Int
    public init(path: String, state: State, bytes: Int64, files: Int = 1) { self.path = path; self.state = state; self.bytes = bytes; self.files = files }
}
public struct RestorePlan: Sendable, Identifiable {
    public let id = UUID()
    public let info: ArchiveInfo, place: RestorePlace
    /// Where everything goes: the Home folder, or the new folder in the chosen place.
    public var destination: URL
    public var changes: [RestoreChange]
    public var freeBytes: Int64, neededBytes: Int64
    /// Folders on this Mac that are links, with the real place.
    public var realPlaces: [String: String]
    /// Set when the archive came from another user name.
    public var otherUser: String?
    /// Apps to quit first, because their files would change.
    public var openApps: [String]
    public var replacedFolder: URL
    public init(info: ArchiveInfo, place: RestorePlace, destination: URL, changes: [RestoreChange], freeBytes: Int64, neededBytes: Int64, realPlaces: [String: String] = [:], otherUser: String? = nil, openApps: [String] = [], replacedFolder: URL) {
        self.info = info; self.place = place; self.destination = destination; self.changes = changes; self.freeBytes = freeBytes; self.neededBytes = neededBytes
        self.realPlaces = realPlaces; self.otherUser = otherUser; self.openApps = openApps; self.replacedFolder = replacedFolder
    }
    public func count(_ s: RestoreChange.State) -> Int { changes.reduce(0) { $0 + ($1.state == s ? $1.files : 0) } }
    public var blocked: Int { changes.reduce(0) { if case .blocked = $1.state { $0 + 1 } else { $0 } } }
    public var hasRoom: Bool { freeBytes >= neededBytes }
    public var canStart: Bool { hasRoom && openApps.isEmpty && (count(.new) + count(.different) > 0) }
}
public struct RestoreProgress: Hashable, Sendable {
    public enum Step: String, Sendable { case reading, comparing, unpacking, moving, checking }
    public var step: Step, fraction: Double?, path: String?
    public init(step: Step = .reading, fraction: Double? = nil, path: String? = nil) { self.step = step; self.fraction = fraction; self.path = path }
}
public struct RestoreReport: Sendable {
    public var restored = 0, same = 0, kept = 0, setAside = 0
    public var failures: [ActionFailure] = []
    /// Why nothing was changed.
    public var stoppedBecause: String?
    public var destination: URL?, replacedFolder: URL?
    /// The unpacked folder, when it could not be moved to the Trash.
    public var leftover: URL?
    public var wasStopped = false, wasDryRun = false
    public init() {}
    public var isComplete: Bool { failures.isEmpty && stoppedBecause == nil && !wasStopped && !wasDryRun }
}
public enum RestoreEvent: Sendable { case progress(RestoreProgress), finished(RestoreReport) }

public struct BackupProblem: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

public protocol BackupProviding: Sendable {
    /// Suggested items that exist on this Mac.
    func suggestions() async -> [BackupItem]
    /// Nil when the folder cannot be read.
    func contents(of folder: String, showsHidden: Bool) async -> [BrowserEntry]?
    /// True for a folder, and for a link to one.
    func isFolder(_ path: String) async -> Bool
    /// Bytes that would be read. Cancellable.
    func measure(_ paths: [String], excluding: [String]) async -> Int64
    /// Unfinished files that an earlier run left in the folder.
    func leftovers(in folder: URL) async -> [URL]
    /// Finished backups directly in the folder, newest first. Nil when the folder cannot be read.
    func savedBackups(in folder: URL) async -> [SavedBackup]?
    /// Looks at every file and changes nothing.
    func prepare(_ choices: BackupChoices) async throws -> BackupPlan
    func run(_ plan: BackupPlan, password: String?) -> AsyncStream<BackupEvent>
    /// The same backup as tar commands for Terminal, one for each archive, without certificates.
    func commands(_ plan: BackupPlan) async -> [BackupCommand]

    /// Reads the whole archive. Throws when it is damaged or unsafe.
    func inspect(_ archive: URL, progress: @escaping @Sendable (RestoreProgress) -> Void) async throws -> ArchiveInfo
    func prepareRestore(_ info: ArchiveInfo, to place: RestorePlace, progress: @escaping @Sendable (RestoreProgress) -> Void) async throws -> RestorePlan
    func restore(_ plan: RestorePlan, replacesDifferent: Bool) -> AsyncStream<RestoreEvent>
    /// Ends the backup or restore that is running. The stream still reports what was done.
    func stop()
}
