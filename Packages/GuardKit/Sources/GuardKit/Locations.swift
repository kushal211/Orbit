import Foundation
import OrbitCore

/// Every place the Protection scan reads. Tests point it at a temporary folder.
struct GuardLocations: Sendable {
    var home: String
    var launchFolders: [String]
    var appFolders: [String]
    var downloads: String
    var browsers: [Browser]
    /// Prefix for absolute paths of threat indicators; empty on a real Mac.
    var systemRoot = ""

    static var real: GuardLocations {
        let h = NSHomeDirectory()
        return GuardLocations(home: h, launchFolders: [h + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"],
                              appFolders: ["/Applications", h + "/Applications"], downloads: h + "/Downloads", browsers: Browser.known(home: h))
    }
}

struct Browser: Sendable, Hashable {
    enum Engine: Sendable { case chromium, firefox, safari }
    let key: String, name: String, bundleID: String, engine: Engine
    /// Folder that holds the profiles.
    let data: String
    var extensionsPage = ""

    static func known(home: String) -> [Browser] {
        let s = home + "/Library/Application Support/"
        return [
            Browser(key: "chrome", name: "Google Chrome", bundleID: "com.google.Chrome", engine: .chromium, data: s + "Google/Chrome", extensionsPage: "chrome://extensions/"),
            Browser(key: "edge", name: "Microsoft Edge", bundleID: "com.microsoft.edgemac", engine: .chromium, data: s + "Microsoft Edge", extensionsPage: "edge://extensions/"),
            Browser(key: "brave", name: "Brave", bundleID: "com.brave.Browser", engine: .chromium, data: s + "BraveSoftware/Brave-Browser", extensionsPage: "brave://extensions/"),
            Browser(key: "arc", name: "Arc", bundleID: "company.thebrowser.Browser", engine: .chromium, data: s + "Arc/User Data", extensionsPage: "arc://extensions/"),
            Browser(key: "dia", name: "Dia", bundleID: "company.thebrowser.dia", engine: .chromium, data: s + "Dia/User Data", extensionsPage: "chrome://extensions/"),
            Browser(key: "firefox", name: "Firefox", bundleID: "org.mozilla.firefox", engine: .firefox, data: s + "Firefox/Profiles"),
            Browser(key: "safari", name: "Safari", bundleID: "com.apple.Safari", engine: .safari, data: home + "/Library/Safari"),
        ]
    }

    /// Profile folders with the name shown in the browser. nil when the folder may not be read.
    func profiles() -> [(path: String, name: String)]? {
        guard let names = Disk.names(data) else { return nil }
        switch engine {
        case .safari: return names.isEmpty ? [] : [(data, "")]
        case .firefox: return names.filter { !$0.hasPrefix(".") }.map { (data + "/" + $0, $0.split(separator: ".").last.map(String.init) ?? $0) }
        case .chromium:
            let info = (Disk.json(data + "/Local State")?["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]]
            let found = names.filter { ($0 == "Default" || $0.hasPrefix("Profile ")) }
            return found.map { (data + "/" + $0, found.count == 1 ? "" : info?[$0]?["name"] as? String ?? $0) }
        }
    }
}

/// How sure Orbit is. The label opens every subtitle in the Protection section.
enum Severity: String { case known = "Known threat", modified = "Modified app", check = "Worth checking" }

/// Shared by the checks: builds path rows that respect the removal policy.
struct EntryBuilder: Sendable {
    let policy: RemovalPolicy
    func entry(_ path: String, selected: Bool = false, removable: Bool = true, note: String? = nil, measure: Bool = true) -> PathEntry {
        let url = URL(fileURLWithPath: path)
        var why = note, can = removable
        if can { do { try policy.check(url) } catch { can = false; why = (error as? RemovalRefusal)?.message ?? why } }
        return PathEntry(url: url, bytes: measure ? FileSizer.allocatedBytes(of: url) : nil, isSelected: selected && can, isRemovable: can, note: why)
    }
}
