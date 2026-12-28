import Foundation

public enum SectionID: String, CaseIterable, Codable, Sendable, Identifiable {
    case smartCare, cleanup, protection, performance, applications, startup, clutter, spaceLens, backup, assistant
    public var id: String { rawValue }
    /// The number key that opens the section together with Command. There are ten sections, so the last one is 0.
    public var shortcut: Character { Character(String((Self.allCases.firstIndex(of: self)! + 1) % 10)) }
}

/// Identity of a file captured at scan time, so a removal can refuse a path that was swapped afterwards.
public struct FileIdentity: Hashable, Sendable, Codable {
    public let device: Int64, inode: UInt64
    public init?(path: String) {
        var s = stat()
        guard lstat(path, &s) == 0 else { return nil }
        device = Int64(s.st_dev); inode = UInt64(s.st_ino)
    }
}

/// One real file or folder shown to the user with its full path.
public struct PathEntry: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public var bytes: Int64?
    public var isSelected: Bool
    /// False for things that may only be displayed.
    public var isRemovable: Bool
    /// Shown under the path, for example why an uncertain match is unticked.
    public var note: String?
    public let identity: FileIdentity?
    public init(url: URL, bytes: Int64? = nil, isSelected: Bool, isRemovable: Bool = true, note: String? = nil) {
        self.url = url.standardizedFileURL; self.bytes = bytes; self.isSelected = isSelected && isRemovable
        self.isRemovable = isRemovable; self.note = note
        identity = FileIdentity(path: self.url.path)
    }
    /// Path with the home folder shortened to ~.
    public var displayPath: String {
        let h = NSHomeDirectory(), p = url.path
        return p == h ? "~" : p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p
    }
}

public enum ItemAction: Hashable, Sendable {
    /// Move the selected paths to the Trash through SafeRemover.
    case trashPaths
    /// A task the owning engine runs, such as "flush-dns". `paths` are informational.
    case task(String)
}

public struct ScanItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String?
    /// File whose Finder icon represents the item, for example an .app bundle.
    public var iconURL: URL?
    /// Used when there is no iconURL.
    public var symbol: String?
    public var paths: [PathEntry]
    public var action: ItemAction
    /// Selection for .task items. For .trashPaths, selection lives on `paths`.
    public var isTaskSelected: Bool
    public var lastUsed: Date?
    /// Non-nil means the item cannot be acted on, with the reason to show.
    public var protectedReason: String?
    public init(id: String, title: String, subtitle: String? = nil, iconURL: URL? = nil, symbol: String? = nil,
                paths: [PathEntry] = [], action: ItemAction = .trashPaths, isTaskSelected: Bool = false,
                lastUsed: Date? = nil, protectedReason: String? = nil) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.iconURL = iconURL; self.symbol = symbol
        self.paths = paths; self.action = action; self.isTaskSelected = isTaskSelected
        self.lastUsed = lastUsed; self.protectedReason = protectedReason
    }
    public enum Selection: Sendable { case none, some, all }
    public var totalBytes: Int64 { paths.reduce(0) { $0 + ($1.bytes ?? 0) } }
    public var selectedBytes: Int64 {
        guard protectedReason == nil, action == .trashPaths else { return 0 }
        return paths.reduce(0) { $0 + ($1.isSelected ? $1.bytes ?? 0 : 0) }
    }
    public var selection: Selection {
        guard protectedReason == nil else { return .none }
        if case .task = action { return isTaskSelected ? .all : .none }
        let r = paths.filter(\.isRemovable), n = r.filter(\.isSelected).count
        return n == 0 ? .none : n == r.count ? .all : .some
    }
    public mutating func setSelected(_ on: Bool) {
        guard protectedReason == nil else { return }
        if case .task = action { isTaskSelected = on; return }
        for i in paths.indices where paths[i].isRemovable { paths[i].isSelected = on }
    }
}

public struct ScanGroup: Identifiable, Hashable, Sendable {
    public enum Unit: String, Sendable { case bytes, count }
    public let id: String
    public var title: String, subtitle: String, symbol: String
    public var unit: Unit
    public var items: [ScanItem]
    public init(id: String, title: String, subtitle: String, symbol: String, unit: Unit = .bytes, items: [ScanItem]) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.symbol = symbol; self.unit = unit; self.items = items
    }
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.totalBytes } }
    public var selectedBytes: Int64 { items.reduce(0) { $0 + $1.selectedBytes } }
    public var selectedCount: Int { items.filter { $0.selection != .none }.count }
}

public struct ScanReport: Sendable {
    public let section: SectionID
    public var groups: [ScanGroup]
    /// Honest limits to show, such as "3 folders need Full Disk Access".
    public var notices: [String]
    public var finishedAt: Date
    public init(section: SectionID, groups: [ScanGroup], notices: [String] = [], finishedAt: Date = Date()) {
        self.section = section; self.groups = groups; self.notices = notices; self.finishedAt = finishedAt
    }
}

public struct ScanProgress: Sendable {
    /// 0...1, or nil when unknown.
    public var fraction: Double?
    /// What is being checked now, such as "Browser caches".
    public var step: String
    public var currentPath: String?
    public var bytesFound: Int64
    /// Running totals by group id, so the ring can fill live.
    public var groupBytes: [String: Int64]
    public init(fraction: Double? = nil, step: String, currentPath: String? = nil, bytesFound: Int64 = 0, groupBytes: [String: Int64] = [:]) {
        self.fraction = fraction; self.step = step; self.currentPath = currentPath; self.bytesFound = bytesFound; self.groupBytes = groupBytes
    }
}
public typealias ProgressHandler = @Sendable (ScanProgress) -> Void

/// Every scan-review-act section implements this. scan() must be cancellable and must not change anything.
public protocol SectionEngine: Sendable {
    var section: SectionID { get }
    func scan(progress: @escaping ProgressHandler) async throws -> ScanReport
    /// Acts only on selected, unprotected content of `items`.
    func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome
}
public extension SectionEngine {
    func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome {
        await remover.trash(items, progress: progress)
    }
}

// MARK: Applications

/// Who signed an app, as far as macOS can confirm it.
public struct AppSignature: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Apple's certificate chain names the signer.
        case confirmed
        /// The signature does not match the app any more. With the name in it.
        case changed(String?)
        /// Signed with a certificate that does not come from Apple. The name in it can be anything.
        case unconfirmed(String?)
        /// No name at all.
        case anonymous, unsigned
    }
    public var state: State
    /// Only names that Apple's certificate confirms.
    public var developer: String?, team: String?
    public init(state: State, developer: String? = nil, team: String? = nil) { self.state = state; self.developer = developer; self.team = team }
}
public struct InstalledApp: Identifiable, Hashable, Sendable {
    public enum Source: String, Sendable { case apple, appStore, homebrew, identifiedDeveloper, unknown }
    public var id: String { url.path }
    public var name: String, bundleID: String?, version: String?
    public var url: URL
    /// The app bundle alone.
    public var appBytes: Int64
    /// Connected files outside the bundle that no other app uses. Nil until measured.
    public var dataBytes: Int64?
    public var totalBytes: Int64 { appBytes + (dataBytes ?? 0) }
    public var lastOpened: Date?
    public var source: Source
    public var isRunning: Bool
    /// Non-nil for Apple built-in apps and Orbit itself.
    public var protectedReason: String?
    /// Comes with macOS.
    public var isSystem = false
    /// Nil when it was not read.
    public var signature: AppSignature?
    /// The copyright line of the app. Whoever built the app wrote it, and nobody checked it.
    public var copyright: String?
    public init(name: String, bundleID: String?, version: String?, url: URL, appBytes: Int64, lastOpened: Date?, source: Source, isRunning: Bool, protectedReason: String?, dataBytes: Int64? = nil) {
        self.dataBytes = dataBytes
        self.name = name; self.bundleID = bundleID; self.version = version; self.url = url; self.appBytes = appBytes
        self.lastOpened = lastOpened; self.source = source; self.isRunning = isRunning; self.protectedReason = protectedReason
    }
}
public struct AppUpdate: Identifiable, Hashable, Sendable {
    public var id: String { app.id }
    public var app: InstalledApp, newVersion: String, releaseNotes: URL?, downloadURL: URL?
    public init(app: InstalledApp, newVersion: String, releaseNotes: URL?, downloadURL: URL?) {
        self.app = app; self.newVersion = newVersion; self.releaseNotes = releaseNotes; self.downloadURL = downloadURL
    }
}
public protocol AppsProviding: SectionEngine {
    /// Fast list first; sizes may be filled in by later elements of the stream.
    func installedApps() -> AsyncStream<[InstalledApp]>
    /// The app bundle plus every connected path. Certain matches ticked, uncertain ones unticked with a note.
    func connectedItem(for app: InstalledApp) async -> ScanItem
    /// Connected data without the app bundle, for Reset.
    func resetItem(for app: InstalledApp) async -> ScanItem
    func leftovers() async -> [ScanItem]
    func updates() async -> [AppUpdate]
    /// Asks a running app to quit normally. Returns false if it is still running.
    func quit(_ app: InstalledApp) async -> Bool
}

// MARK: Space Lens

public struct FolderNode: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public var url: URL, name: String, bytes: Int64, isDirectory: Bool
    public var itemCount: Int
    /// Non-nil when it can be shown but not removed.
    public var protectedReason: String?
    public var isUnreadable: Bool
    public init(url: URL, name: String, bytes: Int64, isDirectory: Bool, itemCount: Int = 0, protectedReason: String? = nil, isUnreadable: Bool = false) {
        self.url = url; self.name = name; self.bytes = bytes; self.isDirectory = isDirectory
        self.itemCount = itemCount; self.protectedReason = protectedReason; self.isUnreadable = isUnreadable
    }
}
public struct VolumeInfo: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public var url: URL, name: String, totalBytes: Int64, freeBytes: Int64, isInternal: Bool, isEjectable: Bool
    public init(url: URL, name: String, totalBytes: Int64, freeBytes: Int64, isInternal: Bool, isEjectable: Bool) {
        self.url = url; self.name = name; self.totalBytes = totalBytes; self.freeBytes = freeBytes; self.isInternal = isInternal; self.isEjectable = isEjectable
    }
}
public protocol SpaceMapping: Sendable {
    func volumes() -> [VolumeInfo]
    /// Scans once and caches; later calls for subfolders are instant.
    func map(_ root: URL, progress: @escaping ProgressHandler) async throws
    /// Children of a folder inside a mapped root, largest first.
    func children(of folder: URL) async -> [FolderNode]
    func forget(_ urls: [URL]) async
}

// MARK: Live monitor

public struct ProcessUsage: Identifiable, Hashable, Sendable {
    public var id: Int32 { pid }
    public var pid: Int32, name: String, cpuPercent: Double, memoryBytes: Int64, bundleURL: URL?
    public init(pid: Int32, name: String, cpuPercent: Double, memoryBytes: Int64, bundleURL: URL?) {
        self.pid = pid; self.name = name; self.cpuPercent = cpuPercent; self.memoryBytes = memoryBytes; self.bundleURL = bundleURL
    }
}
public struct BatteryInfo: Hashable, Sendable {
    public var percent: Int, isCharging: Bool, isPluggedIn: Bool
    public var minutesLeft: Int?, healthPercent: Int?, cycles: Int?, temperatureC: Double?
    public init(percent: Int, isCharging: Bool, isPluggedIn: Bool, minutesLeft: Int? = nil, healthPercent: Int? = nil, cycles: Int? = nil, temperatureC: Double? = nil) {
        self.percent = percent; self.isCharging = isCharging; self.isPluggedIn = isPluggedIn; self.minutesLeft = minutesLeft
        self.healthPercent = healthPercent; self.cycles = cycles; self.temperatureC = temperatureC
    }
}
public struct ConnectedDevice: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case headphones, mouse, keyboard, trackpad, phone, drive, other }
    public let id: String
    public var name: String, kind: Kind, batteryPercent: Int?, volumeURL: URL?
    public init(id: String, name: String, kind: Kind, batteryPercent: Int? = nil, volumeURL: URL? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.batteryPercent = batteryPercent; self.volumeURL = volumeURL
    }
}
public struct SystemAlert: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case lowDisk(VolumeInfo), highMemory, appNotResponding(ProcessUsage), lowDeviceBattery(ConnectedDevice), appMovedToTrash(URL)
    }
    public let id: String
    public var kind: Kind, title: String, message: String
    public init(id: String, kind: Kind, title: String, message: String) { self.id = id; self.kind = kind; self.title = title; self.message = message }
}
public struct SystemSnapshot: Sendable {
    public enum Pressure: String, Sendable { case normal, warning, critical }
    public var date: Date
    /// 0...100
    public var cpuPercent: Double, cpuPerCore: [Double]
    public var memoryUsed: Int64, memoryTotal: Int64, swapUsed: Int64, memoryPressure: Pressure
    public var battery: BatteryInfo?
    public var volumes: [VolumeInfo]
    /// Bytes per second.
    public var downloadRate: Double, uploadRate: Double
    public var networkName: String?
    public var devices: [ConnectedDevice]
    public var topCPU: [ProcessUsage], topMemory: [ProcessUsage]
    public var alerts: [SystemAlert]
    public init(date: Date = Date(), cpuPercent: Double = 0, cpuPerCore: [Double] = [], memoryUsed: Int64 = 0, memoryTotal: Int64 = 0, swapUsed: Int64 = 0,
                memoryPressure: Pressure = .normal, battery: BatteryInfo? = nil, volumes: [VolumeInfo] = [], downloadRate: Double = 0, uploadRate: Double = 0,
                networkName: String? = nil, devices: [ConnectedDevice] = [], topCPU: [ProcessUsage] = [], topMemory: [ProcessUsage] = [], alerts: [SystemAlert] = []) {
        self.date = date; self.cpuPercent = cpuPercent; self.cpuPerCore = cpuPerCore; self.memoryUsed = memoryUsed; self.memoryTotal = memoryTotal
        self.swapUsed = swapUsed; self.memoryPressure = memoryPressure; self.battery = battery; self.volumes = volumes
        self.downloadRate = downloadRate; self.uploadRate = uploadRate; self.networkName = networkName; self.devices = devices
        self.topCPU = topCPU; self.topMemory = topMemory; self.alerts = alerts
    }
}
public struct SpeedTestResult: Sendable { 
    public var downloadMbps: Double, uploadMbps: Double?, latencyMs: Double?
    public init(downloadMbps: Double, uploadMbps: Double?, latencyMs: Double?) { self.downloadMbps = downloadMbps; self.uploadMbps = uploadMbps; self.latencyMs = latencyMs }
}
public protocol SystemMonitoring: Sendable {
    /// A new snapshot about every `interval` seconds until the consumer stops iterating.
    func snapshots(every interval: TimeInterval) -> AsyncStream<SystemSnapshot>
    func quit(pid: Int32, force: Bool) async -> Bool
    func eject(_ volume: URL) async throws
    func speedTest() async throws -> SpeedTestResult
}
