import Foundation

/// The app's stored settings: a thin wrapper over a `UserDefaults`.
///
/// Keys kept from v1.1: `scriptPath`, `scopePath`, `menuBarOnly`. New in 2.0: `theme`,
/// `notificationsEnabled`. Pass a suite-named `UserDefaults` in tests.
public final class AppSettings {
    public enum Key {
        public static let scriptPath = "scriptPath"
        public static let scopePath = "scopePath"
        public static let menuBarOnly = "menuBarOnly"
        public static let theme = "theme"
        public static let notificationsEnabled = "notificationsEnabled"
    }

    /// Where the script lives when nothing has been chosen yet.
    public static var defaultScriptPath: String {
        NSHomeDirectory() + "/scripts/scan-me/scan-and-clean-malware.sh"
    }

    public static let defaultTheme = "aurora"

    /// The defaults domain the app used while it was called ScanMe.
    public static let legacyDomain = "com.kushal.scanme"
    /// Set once ScanMe's settings have been looked at, so they are imported only once.
    static let importedLegacyKey = "importedScanMeSettings"
    /// What is carried over from ScanMe. `lastScheduledLogPath` belongs to the Schedule
    /// screen; window frames and panel state are left behind.
    static let legacyKeys = [
        Key.scriptPath, Key.scopePath, Key.menuBarOnly, Key.theme, Key.notificationsEnabled,
        "lastScheduledLogPath",
    ]

    public let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Copies ScanMe's settings (`legacy`, the `com.kushal.scanme` domain) the first time
    /// Sweep runs. A key Sweep already has is kept. Returns the keys that were copied.
    @discardableResult
    public func importLegacySettings(from legacy: [String: Any]?) -> [String] {
        guard !defaults.bool(forKey: Self.importedLegacyKey) else { return [] }
        defaults.set(true, forKey: Self.importedLegacyKey)
        guard let legacy else { return [] }
        var copied: [String] = []
        for key in Self.legacyKeys where defaults.object(forKey: key) == nil {
            guard let value = legacy[key] else { continue }
            defaults.set(value, forKey: key)
            copied.append(key)
        }
        return copied
    }

    /// Path of `scan-and-clean-malware.sh`. Falls back to `defaultScriptPath` when unset.
    public var scriptPath: String {
        get {
            let stored = defaults.string(forKey: Key.scriptPath) ?? ""
            return stored.isEmpty ? Self.defaultScriptPath : stored
        }
        set { defaults.set(newValue, forKey: Key.scriptPath) }
    }

    /// Default scope folder. Empty means "let the script use its own default".
    public var scopePath: String {
        get { defaults.string(forKey: Key.scopePath) ?? "" }
        set { defaults.set(newValue, forKey: Key.scopePath) }
    }

    public var menuBarOnly: Bool {
        get { defaults.bool(forKey: Key.menuBarOnly) }
        set { defaults.set(newValue, forKey: Key.menuBarOnly) }
    }

    /// Theme id (`aurora`, `midnight`, `daylight`).
    public var theme: String {
        get {
            let stored = defaults.string(forKey: Key.theme) ?? ""
            return stored.isEmpty ? Self.defaultTheme : stored
        }
        set { defaults.set(newValue, forKey: Key.theme) }
    }

    /// On unless the user turned it off.
    public var notificationsEnabled: Bool {
        get { defaults.object(forKey: Key.notificationsEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.notificationsEnabled) }
    }

    /// `scriptPath` as a file URL (a leading `~` is expanded), or `nil` when blank.
    public var scriptURL: URL? {
        let trimmed = scriptPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL
    }

    /// `<script dir>/log`: where the script writes one log per run.
    public var logDirectory: URL? {
        scriptURL?.deletingLastPathComponent().appendingPathComponent("log", isDirectory: true)
    }

    /// The script path points at a readable regular file.
    public var scriptExists: Bool {
        guard let url = scriptURL else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    /// The scope to pass to the script, or `nil` when none is set.
    public var effectiveScope: String? {
        let trimmed = scopePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (trimmed as NSString).expandingTildeInPath
    }
}
