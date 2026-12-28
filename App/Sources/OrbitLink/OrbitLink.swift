import AppKit
import OrbitCore

/// Links such as orbitapp://cleanup, or orbitapp://applications/leftovers for a group inside a section.
public struct OrbitLink: Equatable, Sendable {
    public static let scheme = "orbitapp"
    public let section: SectionID, groupID: String?
    public init(section: SectionID, groupID: String? = nil) { self.section = section; self.groupID = groupID }

    /// Nil for anything that does not name a section. A link can only show a screen; it never starts an action.
    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let host = url.host(percentEncoded: false)?.lowercased(),
              let s = SectionID.allCases.first(where: { $0.rawValue.lowercased() == host }) else { return nil }
        section = s
        let g = url.pathComponents.first { $0 != "/" }
        groupID = g.flatMap { !$0.isEmpty && $0.count <= 64 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } ? $0 : nil }
    }
    public var url: URL { URL(string: "\(Self.scheme)://\(section.rawValue)" + (groupID.map { "/" + $0 } ?? ""))! }
}

public enum OrbitApps {
    public static let mainID = "com.kushal.orbit.app", menuID = "com.kushal.orbit.menu"

    /// The menu bar app stored inside the main app.
    public static func menuApp(in main: URL = Bundle.main.bundleURL) -> URL? {
        existing(main.appendingPathComponent("Contents/Library/LoginItems/OrbitMenu.app"))
    }
    /// The main app around the menu bar app: Orbit.app/Contents/Library/LoginItems/OrbitMenu.app.
    public static func mainApp(around menu: URL = Bundle.main.bundleURL) -> URL? {
        var u = menu
        for _ in 0..<4 { u.deleteLastPathComponent() }
        return u.pathExtension == "app" ? existing(u) : nil
    }
    private static func existing(_ u: URL) -> URL? { FileManager.default.fileExists(atPath: u.path) ? u : nil }

    /// A test run stays a test run in the app it opens.
    @MainActor public static func configuration(activates: Bool) -> NSWorkspace.OpenConfiguration {
        let c = NSWorkspace.OpenConfiguration()
        c.activates = activates; c.addsToRecentItems = false
        if Orbit.isDryRun { c.environment = ["ORBIT_DRY_RUN": "1"] }
        return c
    }

    @MainActor public static func openMain(_ link: OrbitLink?) {
        let app = mainApp() ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: mainID)
        guard let app else { NSSound.beep(); return }
        let c = configuration(activates: true)
        if let link { NSWorkspace.shared.open([link.url], withApplicationAt: app, configuration: c) }
        else { NSWorkspace.shared.openApplication(at: app, configuration: c) }
    }
    /// Closes both apps and opens the main one again from the same place, as after an update.
    @MainActor public static func restart() {
        guard !Orbit.isDryRun else { return }
        let menus = NSRunningApplication.runningApplications(withBundleIdentifier: menuID)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Waits up to 30 seconds until every given process has ended. Paths are arguments, never part of the script.
        p.arguments = ["-c", "app=$1; shift; n=0; for i in \"$@\"; do while kill -0 \"$i\" 2>/dev/null && [ $n -lt 150 ]; do sleep 0.2; n=$((n+1)); done; done; exec /usr/bin/open \"$app\"", "orbit", Bundle.main.bundlePath, "\(getpid())"] + menus.map { "\($0.processIdentifier)" }
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { NSSound.beep(); return }
        menus.forEach { $0.terminate() }
        NSApp.terminate(nil)
    }
    /// Starts the menu bar app if it is not open yet.
    @MainActor public static func startMenu() {
        guard let u = menuApp(), NSRunningApplication.runningApplications(withBundleIdentifier: menuID).isEmpty else { return }
        NSWorkspace.shared.openApplication(at: u, configuration: configuration(activates: false))
    }
}

/// Holds a lock for as long as the app runs, so a second copy can notice the first one.
public final class SingleInstance {
    private let fd: Int32
    /// Nil when another copy holds the lock.
    public init?(_ name: String, folder: URL = URL.applicationSupportDirectory.appendingPathComponent("Orbit")) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = open(folder.appendingPathComponent(name + ".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        // Without a lock file it is better to run than to refuse.
        if f >= 0, flock(f, LOCK_EX | LOCK_NB) != 0 { close(f); return nil }
        fd = f
    }
    deinit { if fd >= 0 { close(fd) } }

    @MainActor public static func activateOther(_ bundleID: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { $0.processIdentifier != getpid() }?.activate()
    }
}
