import Foundation
import Observation
import OrbitCore

/// Sample data for previews, screenshots and tests. Nothing here reads or changes the Mac.
public struct FixtureEngine: SectionEngine {
    public let section: SectionID
    let report: ScanReport
    let stepDelay: Duration
    let failure: String?
    public init(_ report: ScanReport, stepDelay: Duration = .zero, failure: String? = nil) {
        section = report.section; self.report = report; self.stepDelay = stepDelay; self.failure = failure
    }
    public func scan(progress: @escaping ProgressHandler) async throws -> ScanReport {
        var found: [String: Int64] = [:]
        for (n, g) in report.groups.enumerated() {
            try Task.checkCancellation()
            found[g.id] = g.totalBytes
            progress(ScanProgress(fraction: Double(n + 1) / Double(report.groups.count + 1), step: g.title, currentPath: g.items.first?.paths.first?.displayPath,
                                  bytesFound: found.values.reduce(0, +), groupBytes: found))
            if stepDelay > .zero { try await Task.sleep(for: stepDelay) }
        }
        if let failure { throw FixtureError(message: failure) }
        return report
    }
    public func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome {
        var o = await remover.trash(items, progress: progress)
        o.completedTasks += items.filter { $0.action != .trashPaths && $0.isTaskSelected }.map(\.title)
        return o
    }
}
struct FixtureError: LocalizedError { let message: String; var errorDescription: String? { message } }

public struct FixtureApps: AppsProviding {
    public let section = SectionID.applications
    let apps: [InstalledApp], stepDelay: Duration, quits: Bool
    public init(apps: [InstalledApp] = Fixtures.apps, stepDelay: Duration = .zero, quits: Bool = true) { self.apps = apps; self.stepDelay = stepDelay; self.quits = quits }
    public func scan(progress: @escaping ProgressHandler) async throws -> ScanReport { ScanReport(section: section, groups: []) }
    public func installedApps() -> AsyncStream<[InstalledApp]> { let a = apps; return AsyncStream { $0.yield(a); $0.finish() } }
    public func connectedItem(for app: InstalledApp) async -> ScanItem {
        if stepDelay > .zero { try? await Task.sleep(for: stepDelay) }
        return ScanItem(id: app.id, title: app.name, iconURL: app.url, paths: [PathEntry(url: app.url, bytes: app.appBytes, isSelected: true)] + data(app), protectedReason: app.protectedReason)
    }
    public func resetItem(for app: InstalledApp) async -> ScanItem { ScanItem(id: app.id, title: app.name, iconURL: app.url, paths: data(app)) }
    private func data(_ app: InstalledApp) -> [PathEntry] {
        let id = app.bundleID ?? app.name, s = app.appBytes
        return [
            PathEntry(url: Fixtures.home("Library/Application Support/\(app.name)"), bytes: s / 6, isSelected: true),
            PathEntry(url: Fixtures.home("Library/Caches/\(id)"), bytes: s / 11, isSelected: true),
            PathEntry(url: Fixtures.home("Library/Preferences/\(id).plist"), bytes: 8_192, isSelected: true),
            PathEntry(url: Fixtures.home("Library/Saved Application State/\(id).savedState"), bytes: 45_056, isSelected: true),
            PathEntry(url: Fixtures.home("Library/Group Containers/group.\(id)"), bytes: s / 40, isSelected: false, note: "Other apps from this developer may use this folder."),
        ]
    }
    public func leftovers() async -> [ScanItem] { Fixtures.leftovers }
    public func updates() async -> [AppUpdate] { Fixtures.updates(apps) }
    public func quit(_ app: InstalledApp) async -> Bool { quits }
}

public actor FixtureStartup: StartupProviding {
    private var items = [
        StartupItem(id: "a", label: "com.tonearm.helper", title: "Tonearm Helper", kind: "Login item of Tonearm", isOn: true),
        StartupItem(id: "b", label: "com.northwind.updater", title: "Northwind Updater", kind: "Background item", paths: [PathEntry(url: Fixtures.home("Library/LaunchAgents/com.northwind.updater.plist"), isSelected: false, isRemovable: false)], isOn: true),
        StartupItem(id: "c", label: "com.huddle.launcher", title: "Huddle", kind: "Background item", isOn: false),
        StartupItem(id: "d", label: "org.paperplane.helper", title: "org.paperplane.helper", kind: "System background item", isOn: true, control: .settings("Runs for every user of this Mac, so it is changed in System Settings.")),
    ]
    public init() {}
    public func startupItems() -> [StartupItem]? { items }
    public func setStartup(_ item: StartupItem, on: Bool) -> String? {
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].isOn = on }
        return nil
    }
}

public struct FixtureSpace: SpaceMapping {
    let stepDelay: Duration
    public init(stepDelay: Duration = .zero) { self.stepDelay = stepDelay }
    public func volumes() -> [VolumeInfo] {
        [VolumeInfo(url: URL(fileURLWithPath: "/"), name: "Macintosh HD", totalBytes: 494_000_000_000, freeBytes: 232_000_000_000, isInternal: true, isEjectable: false),
         VolumeInfo(url: URL(fileURLWithPath: "/Volumes/Backup SSD"), name: "Backup SSD", totalBytes: 1_000_000_000_000, freeBytes: 410_000_000_000, isInternal: false, isEjectable: true)]
    }
    public func map(_ root: URL, progress: @escaping ProgressHandler) async throws {
        progress(ScanProgress(step: "Reading folders", currentPath: "~/Movies/Studio Projects", bytesFound: 61_200_000_000, groupBytes: ["a": 42_000_000_000, "b": 12_000_000_000, "c": 7_200_000_000]))
        if stepDelay > .zero { try await Task.sleep(for: stepDelay) }
    }
    public func children(of folder: URL) async -> [FolderNode] {
        let gb = 1_000_000_000.0
        func n(_ name: String, _ size: Double, _ count: Int = 0, dir: Bool = true, why: String? = nil, locked: Bool = false) -> FolderNode {
            FolderNode(url: folder.appendingPathComponent(name), name: name, bytes: Int64(size * gb), isDirectory: dir, itemCount: count, protectedReason: why, isUnreadable: locked)
        }
        switch folder.lastPathComponent {
        case "Movies": return [n("Studio Projects", 28, 1_204), n("Exports", 9.4, 38), n("Coast trip 2025.mov", 3.1, dir: false), n("Interview raw.mov", 1.5, dir: false)]
        case "Studio Projects": return [n("Autumn film", 17.2, 640), n("Product tour", 8.1, 402), n("Tests", 2.7, 162)]
        default: return [
            n("Movies", 42, 1_246, why: "Kept by macOS"), n("Developer", 31.4, 48_210, why: "Kept by macOS"), n("Library", 26.8, 91_334, why: "Kept by macOS"), n("Downloads", 18.2, 412, why: "Kept by macOS"),
            n("Pictures", 14.1, 9_870, why: "Kept by macOS"), n("Virtual machines", 11.6, 14), n("Documents", 6.3, 2_318, why: "Kept by macOS"), n("Archive 2024.zip", 2.2, dir: false),
            n("Music", 1.4, 640, why: "Kept by macOS"), n("Private", 0, locked: true)]
        }
    }
    public func forget(_ urls: [URL]) async {}
}

@MainActor @Observable
public final class FixtureAssistant: AssistantViewModel {
    public var availability: AssistantAvailability
    public private(set) var messages: [AssistantMessage] = []
    public private(set) var isResponding = false
    public let suggestions = ["What takes the most space?", "Which apps have I not opened lately?", "What can I clean safely?"]
    @ObservationIgnored weak var context: (any AssistantContext)?
    public init(availability: AssistantAvailability = .ready, sampleChat: Bool = false) {
        self.availability = availability
        if sampleChat {
            messages = [.init(role: .user, text: "What can I clean safely?"),
                        .init(role: .assistant, text: "Cleanup found 12.4 GB that apps rebuild when they need it. Caches are the largest part at 8.1 GB, followed by Xcode data at 3.1 GB.\n\nThe local language model is left out, because downloading it again takes a while.",
                              links: [.init(title: "Review caches", section: .cleanup, groupID: "caches"), .init(title: "Open Cleanup", section: .cleanup)]),
                        .init(role: .user, text: "And apps I never use?"),
                        .init(role: .assistant, text: "Three apps were last opened more than six months ago. Together they take 3.6 GB.", links: [.init(title: "Show unused apps", section: .applications, groupID: "unused")])]
        }
    }
    public func attach(_ context: any AssistantContext) { self.context = context }
    public func send(_ text: String) {
        messages.append(.init(role: .user, text: text))
        messages.append(.init(role: .assistant, text: "This is a sample answer.", links: [.init(title: "Open Cleanup", section: .cleanup)]))
    }
    public func stop() { isResponding = false }
    public func clear() { messages = [] }
}

/// Keeps values in memory, so previews and tests never touch the real settings.
public final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    public override func object(forKey k: String) -> Any? { values[k] }
    public override func set(_ v: Any?, forKey k: String) { values[k] = v }
    public override func removeObject(forKey k: String) { values[k] = nil }
}

public enum Fixtures {
    static func home(_ p: String) -> URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(p) }
    private static func gb(_ v: Double) -> Int64 { Int64(v * 1_000_000_000) }
    private static func item(_ title: String, _ sub: String? = nil, symbol: String? = nil, app: String? = nil, on: Bool = true, note: String? = nil, _ paths: [(String, Double)]) -> ScanItem {
        ScanItem(id: title, title: title, subtitle: sub, iconURL: app.map { URL(fileURLWithPath: "/Applications/\($0).app") }, symbol: symbol,
                 paths: paths.map { PathEntry(url: $0.0.hasPrefix("/") ? URL(fileURLWithPath: $0.0) : home($0.0), bytes: gb($0.1), isSelected: on, note: note) })
    }
    private static func task(_ id: String, _ title: String, _ sub: String, _ symbol: String, on: Bool = false, paths: [PathEntry] = []) -> ScanItem {
        ScanItem(id: id, title: title, subtitle: sub, symbol: symbol, paths: paths, action: .task(id), isTaskSelected: on)
    }

    public static let cleanup = ScanReport(section: .cleanup, groups: [
        ScanGroup(id: "caches", title: "Caches", subtitle: "Apps rebuild these when needed", symbol: "shippingbox", items: [
            item("Northwind Browser", "Web pages and scripts", app: "Northwind Browser", [("Library/Caches/com.northwind.browser/Default/Cache", 2.1), ("Library/Caches/com.northwind.browser/Default/Code Cache", 0.8), ("Library/Application Support/Northwind/Default/GPUCache", 0.3)]),
            item("Tonearm", "Songs kept for offline play", app: "Tonearm", [("Library/Application Support/Tonearm/PersistentCache/Storage", 2.1), ("Library/Caches/com.tonearm.player", 0.3)]),
            item("Huddle", "Images and files from chats", app: "Huddle", [("Library/Application Support/Huddle/Cache", 1.1), ("Library/Application Support/Huddle/Service Worker/CacheStorage", 0.5)]),
            item("Paper Plane", "Media previews", app: "Paper Plane", [("Library/Caches/org.paperplane.mac", 0.9)]),
        ]),
        ScanGroup(id: "xcode", title: "Xcode", subtitle: "Build data and old simulators", symbol: "hammer", items: [
            item("Derived data", "Rebuilt with the next build", symbol: "hammer", [("Library/Developer/Xcode/DerivedData/Harbor-abc", 1.4), ("Library/Developer/Xcode/DerivedData/ModuleCache.noindex", 0.9)]),
            item("Device support", "For iOS versions you no longer use", symbol: "iphone", [("Library/Developer/Xcode/iOS DeviceSupport/17.2", 0.8)]),
        ]),
        ScanGroup(id: "ai", title: "AI tools", subtitle: "Old versions and local models", symbol: "cpu", items: [
            item("Local language model", "Not used in 4 months", symbol: "cpu", on: false, note: "Downloading it again takes a while.", [(".models/blobs/llm-8b", 4.7)]),
        ]),
        ScanGroup(id: "logs", title: "Logs", subtitle: "Reports from apps and macOS", symbol: "doc.text", items: [
            item("System logs", symbol: "doc.text", [("/Library/Logs/DiagnosticReports", 0.7)]), item("App logs", symbol: "doc.text", [("Library/Logs/Harbor", 0.5)]),
        ]),
        ScanGroup(id: "trash", title: "Trash", subtitle: "Files you already threw away", symbol: "trash", items: [
            task("empty-trash", "Empty Trash", "Deletes 1.3 GB for good", "trash", paths: [PathEntry(url: home(".Trash"), bytes: gb(1.3), isSelected: false, isRemovable: false)]),
        ]),
    ], notices: ["2 folders need Full Disk Access and were skipped."])

    public static let protection = ScanReport(section: .protection, groups: [
        ScanGroup(id: "downloads", title: "Downloads", subtitle: "Unsigned installer from the web", symbol: "arrow.down.circle", unit: .count, items: [
            item("FreeConverter.pkg", "Not signed by a known developer", symbol: "shippingbox", [("Downloads/FreeConverter.pkg", 0.04)])]),
        ScanGroup(id: "startup", title: "Startup items", subtitle: "Programs that start by themselves", symbol: "power", unit: .count, items: [
            item("com.oldupdater.agent", "Its app is gone", symbol: "gearshape.2", on: false, [("Library/LaunchAgents/com.oldupdater.agent.plist", 0)])]),
        ScanGroup(id: "privacy", title: "Privacy traces", subtitle: "Browser and recent file lists", symbol: "eye", unit: .count, items: [
            item("Browser history", "Northwind Browser", symbol: "clock", on: false, [("Library/Application Support/Northwind/Default/History", 0.02)]),
            item("Recent files list", symbol: "clock", on: false, [("Library/Application Support/com.apple.sharedfilelist/recent.sfl3", 0)])]),
    ])

    public static let performance = ScanReport(section: .performance, groups: [
        ScanGroup(id: "maintenance", title: "Maintenance", subtitle: "Takes a few minutes", symbol: "wrench.and.screwdriver", unit: .count, items: [
            task("flush-dns", "Flush DNS cache", "Helps when websites do not load", "network", on: true),
            task("thin-snapshots", "Thin local snapshots", "Frees space held by Time Machine", "clock.arrow.circlepath", on: true),
            task("launch-services", "Rebuild the Open With list", "Fixes double or missing entries", "list.bullet.rectangle", on: true),
            task("spotlight", "Rebuild the Spotlight index", "Search is incomplete while it runs", "magnifyingglass")]),
        ScanGroup(id: "login", title: "Login items", subtitle: "Open when you sign in", symbol: "person.crop.circle", unit: .count, items: [
            task("login-tonearm", "Turn off Tonearm", "Opens at login", "music.note"), task("login-huddle", "Turn off Huddle", "Opens at login", "bubble.left.and.bubble.right")]),
        ScanGroup(id: "background", title: "Background items", subtitle: "Run without a window", symbol: "moon", unit: .count, items: [
            task("bg-updater", "Turn off Old Updater", "Runs every hour", "arrow.triangle.2.circlepath")]),
    ])

    public static let clutter = ScanReport(section: .clutter, groups: [
        ScanGroup(id: "duplicates", title: "Duplicates", subtitle: "One copy is always kept", symbol: "square.on.square", items: [set("Coast trip 2025.mov", 1.3, ["Movies", "Downloads", "Desktop/Old"]), set("Archive.zip", 0.75, ["Desktop", "Downloads", "Documents/Old"])]),
        ScanGroup(id: "large", title: "Large and old", subtitle: "Not opened in a year", symbol: "archivebox", items: [
            item("Windows.iso", symbol: "opticaldisc", on: false, [("Downloads/Windows.iso", 5.4)]), item("Screen recording.mov", symbol: "film", on: false, [("Desktop/Screen recording.mov", 3.3)])]),
        ScanGroup(id: "similar", title: "Similar photos", subtitle: "Best shot kept in each set", symbol: "photo.on.rectangle", items: [
            ScanItem(id: "beach", title: "Beach, 3 photos", symbol: "photo", paths: (1...3).map { PathEntry(url: home("Pictures/Beach/IMG_010\($0).heic"), bytes: 4_100_000, isSelected: false) })]),
    ])
    private static func set(_ name: String, _ size: Double, _ dirs: [String]) -> ScanItem {
        ScanItem(id: name, title: name, subtitle: "\(dirs.count) copies", symbol: "doc.on.doc", paths: dirs.enumerated().map { n, d in
            PathEntry(url: home("\(d)/\(name)"), bytes: gb(size), isSelected: n > 0, note: n == 0 ? "The copy that stays" : nil) })
    }

    public static func report(_ s: SectionID) -> ScanReport {
        switch s { case .protection: protection; case .performance: performance; case .clutter: clutter; default: cleanup }
    }

    /// A long list, for checking that scrolling stays smooth.
    public static func huge(_ n: Int) -> ScanReport {
        ScanReport(section: .cleanup, groups: [ScanGroup(id: "caches", title: "Caches", subtitle: "Apps rebuild these when needed", symbol: "shippingbox", items: (0..<n).map { i in
            ScanItem(id: "i\(i)", title: "Cache \(i)", symbol: "shippingbox", paths: [PathEntry(url: home("Library/Caches/com.example.cache\(i)/a"), bytes: Int64((i * 7_919) % 90_000 + 1) * 10_000, isSelected: true),
                                                                                       PathEntry(url: home("Library/Caches/com.example.cache\(i)/b"), bytes: 1_000, isSelected: true)]) })])
    }

    /// Long names, deep paths and more groups than there are colors.
    public static let long: ScanReport = {
        let deep = "Library/Containers/com.a-developer-with-a-very-long-name.professional-video-editor.helper/Data/Library/Application Support/Professional Video Editor 2025/Render Files/Peak Data/High Quality Media/2025-11-03_Interview_with_a_very_long_title_final_v12.cache"
        let first = ScanGroup(id: "caches", title: "Caches", subtitle: "Apps rebuild these when needed", symbol: "shippingbox", items: [
            item("Professional Video Editor 2025 with an extraordinarily long name", "Render files, peak data and previews that are made again on demand", symbol: "film", note: "The app has to be closed, and rebuilding this can take more than an hour.", [(deep, 128.4), (deep + "/Second", 3.2)]),
            item("Averyveryverylongsinglewordwithoutanyspacesthatcannotwrapanywhere.bundle", symbol: "shippingbox", [("Library/Caches/" + String(repeating: "averylongfoldername", count: 9), 0.4)])])
        let rest = ["Browser data", "Developer tools", "Package managers", "Containers", "AI tools", "Installers", "Mail downloads", "Device backups", "Trash"].enumerated().map { n, t in
            ScanGroup(id: "g\(n)", title: t, subtitle: n == 1 ? "Build products, indexes, simulators and device support files that are made again" : "Kept by apps", symbol: "folder", items: n == 6 ? [] : [item(t + " item", symbol: "folder", on: n % 2 == 0, [("Library/Example/\(n)", Double(12 - n))])])
        }
        return ScanReport(section: .cleanup, groups: [first] + rest, notices: ["3 folders need Full Disk Access and were skipped.", "Close Professional Video Editor to include its open files."])
    }()

    private static func app(_ name: String, _ id: String, _ v: String, _ size: Double, days: Double?, _ source: InstalledApp.Source = .identifiedDeveloper, running: Bool = false, why: String? = nil) -> InstalledApp {
        var a = InstalledApp(name: name, bundleID: id, version: v, url: URL(fileURLWithPath: "/Applications/\(name).app"), appBytes: gb(size), lastOpened: days.map { Date(timeIntervalSinceNow: -$0 * 86_400) },
                     source: source, isRunning: running, protectedReason: why)
        a.isSystem = source == .apple
        if !a.isSystem { a.signature = source == .unknown ? AppSignature(state: .unconfirmed("Somebody")) : AppSignature(state: .confirmed, developer: source == .appStore ? nil : name + " Ltd", team: "ABCDE12345") }
        a.copyright = "Copyright © 2026 \(name)"
        return a
    }
    public static let apps: [InstalledApp] = [
        app("Harbor Studio", "com.harbor.studio", "16.2", 11.8, days: 0.1, .appStore, running: true),
        app("Filmroom", "com.filmroom.app", "11.1", 5.6, days: 12, .appStore), app("Bandstand", "com.bandstand.app", "10.4", 1.9, days: 320, .appStore),
        app("Northwind Browser", "com.northwind.browser", "131.0", 1.6, days: 0.05, running: true), app("Game Forge Hub", "com.gameforge.hub", "3.9", 1.4, days: 244),
        app("Huddle", "com.huddle.chat", "4.41", 0.61, days: 1), app("Tonearm", "com.tonearm.player", "1.2.52", 0.42, days: 2),
        app("Paper Plane", "org.paperplane.mac", "11.4", 0.31, days: 6, .homebrew), app("Old Recorder", "com.example.oldrecorder", "2.0", 0.3, days: 610, .unknown),
        app("Calculator", "com.apple.calculator", "12.0", 0.02, days: 30, .apple, why: "Part of macOS"),
    ]
    public static func updates(_ a: [InstalledApp]) -> [AppUpdate] {
        let new = ["Huddle": "4.43", "Tonearm": "1.2.60", "Northwind Browser": "132.0", "Paper Plane": "11.5"]
        return a.compactMap { x in new[x.name].map { AppUpdate(app: x, newVersion: $0, releaseNotes: x.name == "Paper Plane" ? nil : URL(string: "https://example.com/notes"), downloadURL: URL(string: "https://example.com/download")) } }
    }
    public static let leftovers: [ScanItem] = [
        item("Sketchbook Beta", "App deleted", symbol: "shippingbox", on: true, [("Library/Application Support/Sketchbook Beta", 0.5), ("Library/Caches/com.sketchbook.beta", 0.1)]),
        item("Vector Desk", "App deleted", symbol: "shippingbox", on: true, [("Library/Application Support/com.vectordesk.three", 0.2)]),
        item("com.example.helper", "Owner not certain", symbol: "questionmark.folder", on: false, note: "No installed app matches, but the name alone is not proof.", [("Library/Application Support/com.example.helper", 0.05)]),
    ]

    /// A model filled with sample data.
    @MainActor public static func model(delay: Duration = .zero, engines: [SectionID: any SectionEngine]? = nil, apps: FixtureApps? = nil, remover: SafeRemover? = nil,
                                        assistant: FixtureAssistant? = nil, access: Bool = true, onboarding: Bool = false, settings: OrbitSettings? = nil, deep: (any DeepScanning)? = nil, backup: (any BackupProviding)? = FixtureBackup(), updates: (any OrbitUpdating)? = FixtureUpdates()) -> OrbitAppModel {
        let settings = settings ?? OrbitSettings(store: MemoryDefaults())
        settings.onboardingDone = !onboarding
        let all: [SectionID: any SectionEngine] = engines ?? Dictionary(uniqueKeysWithValues: [SectionID.cleanup, .protection, .performance, .clutter].map { ($0, FixtureEngine(report($0), stepDelay: delay)) })
        return OrbitAppModel(engines: all, apps: apps ?? FixtureApps(stepDelay: delay), space: FixtureSpace(stepDelay: delay), startup: FixtureStartup(), remover: remover ?? SafeRemover(dryRun: true),
                             assistant: assistant ?? FixtureAssistant(), settings: settings, loginItem: FixtureLoginItem(), deepScan: deep, backup: backup, updates: updates, hasFullDiskAccess: { access }, revealInFinder: { _ in }, openURL: { _ in })
    }
}

/// Pretends to find and install a version. It uses no network and changes nothing.
public final class FixtureUpdates: OrbitUpdating, @unchecked Sendable {
    public static let newer = OrbitUpdate(version: "1.4.0", notes: "Download the zip.\n\n## What is new\n\n- **Space Lens** remembers the folder you looked at last.\n- **Backup** shows how long a backup took.\n- **Cleanup** finds the caches of more apps.\n\n## Fixed\n\n- The menu bar value no longer jumps when the battery is full.",
        page: URL(string: "https://example.invalid/releases/v1.4.0")!, download: URL(string: "https://example.invalid/Orbit-1.4.0.zip"), bytes: 7_400_000, sha256: nil)
    public var found: OrbitUpdate?, problem: String?, blocked: String?, delay: Duration, checks = 0, installs = 0
    public init(found: OrbitUpdate? = nil, delay: Duration = .zero) { self.found = found; self.delay = delay }
    public var current: String { "1.3.0" }
    public func latest() async throws -> OrbitUpdate? { checks += 1; if let problem { throw OrbitUpdateError(problem) }; return found }
    public func obstacle() async -> String? { blocked }
    public func install(_ u: OrbitUpdate, mayReplace: @escaping @Sendable () async -> String?, progress: @escaping @Sendable (OrbitUpdateStep) -> Void) async throws {
        installs += 1; progress(.downloading(0.6)); try await Task.sleep(for: delay); progress(.checking)
        if let why = await mayReplace() { throw OrbitUpdateError(why) }
        progress(.installing)
    }
}

@MainActor public final class FixtureLoginItem: LoginItemControlling {
    public private(set) var isEnabled = false
    public var statusNote: String? { nil }
    public init() {}
    public func setEnabled(_ on: Bool) throws { isEnabled = on }
}
