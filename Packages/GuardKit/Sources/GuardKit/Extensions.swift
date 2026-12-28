import Foundation
import OrbitCore

/// A browser extension that can do something worth knowing about.
struct BrowserExtension: Sendable {
    let browser: Browser, profile: String, id: String, name: String, version: String?, path: String
    let abilities: [String]
    let isEnabled: Bool, isFromStore: Bool
    /// The app that contains a Safari extension.
    var app: String?
}

struct ExtensionCheck: Sendable {
    let locations: GuardLocations
    struct Result: Sendable { var risky: [BrowserExtension] = [], total = 0, unreadable: [String] = [] }

    func run() async -> Result {
        var r = await offload { () -> Result in
            var r = Result()
            for b in locations.browsers where b.engine != .safari {
                guard let profiles = b.profiles() else { r.unreadable.append(b.name); continue }
                for p in profiles { b.engine == .chromium ? Self.chromium(b, p.path, p.name, &r) : Self.firefox(b, p.path, p.name, &r) }
            }
            return r
        }
        if let safari = locations.browsers.first(where: { $0.engine == .safari }) { await Self.safari(safari, &r) }
        r.risky.sort { ($0.browser.name, $0.name) < ($1.browser.name, $1.name) }
        return r
    }

    /// Plain descriptions of the permissions that matter. Empty when nothing stands out.
    static func abilities(permissions: [String], hosts: [String]) -> [String] {
        let p = Set(permissions.map { $0.lowercased() }), all = hosts + permissions
        var out: [String] = []
        let everywhere = all.contains { ["<all_urls>", "*://*/*", "http://*/*", "https://*/*", "*://*/", "file:///*"].contains($0) }
        if everywhere { out.append("read and change every web site you visit") }
        if everywhere, p.contains("cookies") { out.append("read your sign-in cookies") }
        if p.contains("debugger") { out.append("control browser tabs like a developer tool") }
        if p.contains("proxy") { out.append("send your web traffic through another server") }
        if p.contains("nativemessaging") { out.append("talk to an app on this Mac") }
        if p.contains("history") { out.append("read your browsing history") }
        if p.contains("management") { out.append("manage your other extensions") }
        if p.contains("clipboardread") { out.append("read the clipboard") }
        if p.contains("desktopcapture") { out.append("record the screen after asking") }
        if p.contains("browsingdata") { out.append("clear your browsing data") }
        if p.contains("privacy") { out.append("change privacy settings") }
        return out
    }

    static func manifestAbilities(_ m: [String: Any]) -> [String] {
        let permissions = (m["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
        var hosts = (m["host_permissions"] as? [Any] ?? []).compactMap { $0 as? String }
        for c in m["content_scripts"] as? [[String: Any]] ?? [] { hosts += c["matches"] as? [String] ?? [] }
        return abilities(permissions: permissions, hosts: hosts)
    }

    static func displayName(_ m: [String: Any], folder: String, fallback: String) -> String {
        guard let raw = m["name"] as? String, !raw.isEmpty else { return fallback }
        guard raw.hasPrefix("__MSG_"), raw.hasSuffix("__") else { return raw }
        let key = raw.dropFirst(6).dropLast(2).lowercased()
        for locale in ["en", "en_US", "en_GB", m["default_locale"] as? String ?? ""] where !locale.isEmpty {
            let table = Disk.json("\(folder)/_locales/\(locale)/messages.json") ?? [:]
            if let e = table.first(where: { $0.key.lowercased() == key })?.value as? [String: Any], let t = e["message"] as? String { return t }
        }
        return fallback
    }

    private static func chromium(_ b: Browser, _ profile: String, _ name: String, _ r: inout Result) {
        var settings: [String: [String: Any]] = [:]
        for file in ["Preferences", "Secure Preferences"] {
            let e = (Disk.json(profile + "/" + file)?["extensions"] as? [String: Any])?["settings"] as? [String: [String: Any]] ?? [:]
            settings.merge(e) { $0.merging($1) { _, new in new } }
        }
        var folders: [String: String] = [:]
        guard let ids = Disk.names(profile + "/Extensions") else { r.unreadable.append(b.name); return }
        for id in ids where isChromiumID(id) {
            let versions = (Disk.names("\(profile)/Extensions/\(id)") ?? []).filter { !$0.hasPrefix(".") }
            if let v = versions.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) { folders[id] = "\(profile)/Extensions/\(id)/\(v)" }
        }
        // Extensions loaded from a folder by hand are only recorded in the settings (location 4).
        for (id, s) in settings where folders[id] == nil && s["location"] as? Int == 4 && isChromiumID(id) {
            if let p = s["path"] as? String, p.hasPrefix("/") { folders[id] = p }
        }
        for (id, folder) in folders {
            guard let m = Disk.json(folder + "/manifest.json"), m["theme"] == nil else { continue }
            r.total += 1
            let s = settings[id], can = manifestAbilities(m)
            let disabled = !((s?["disable_reasons"] as? [Any])?.isEmpty ?? true) || (s?["disable_reasons"] as? Int ?? 0) != 0 || s?["state"] as? Int == 0
            let store = s?["from_webstore"] as? Bool ?? true
            guard !can.isEmpty || !store else { continue }
            r.risky.append(BrowserExtension(browser: b, profile: name, id: id, name: displayName(m, folder: folder, fallback: id), version: m["version"] as? String,
                                            path: folder, abilities: can, isEnabled: !disabled, isFromStore: store))
        }
    }
    static func isChromiumID(_ s: String) -> Bool { s.utf8.count == 32 && s.utf8.allSatisfy { $0 >= 0x61 && $0 <= 0x70 } }

    private static func firefox(_ b: Browser, _ profile: String, _ name: String, _ r: inout Result) {
        for a in Disk.json(profile + "/extensions.json")?["addons"] as? [[String: Any]] ?? [] {
            guard a["type"] as? String == "extension", a["location"] as? String == "app-profile", let id = a["id"] as? String, let path = a["path"] as? String else { continue }
            r.total += 1
            let u = a["userPermissions"] as? [String: Any]
            let can = abilities(permissions: u?["permissions"] as? [String] ?? [], hosts: u?["origins"] as? [String] ?? [])
            let signed = (a["signedState"] as? Int ?? 0) > 0
            guard !can.isEmpty || !signed else { continue }
            r.risky.append(BrowserExtension(browser: b, profile: name, id: id, name: (a["defaultLocale"] as? [String: Any])?["name"] as? String ?? id, version: a["version"] as? String,
                                            path: path, abilities: can, isEnabled: a["active"] as? Bool ?? true, isFromStore: signed))
        }
    }

    private static func safari(_ b: Browser, _ r: inout Result) async {
        for kind in ["com.apple.Safari.web-extension", "com.apple.Safari.extension"] {
            guard let t = await Tool.run("/usr/bin/pluginkit", ["-mAvvv", "-p", kind], timeout: 10), !t.timedOut, t.status == 0 else {
                if !r.unreadable.contains(b.name) { r.unreadable.append(b.name) }
                continue
            }
            for e in parsePluginKit(t.output) {
                r.total += 1
                let info = Disk.plist(e.path + "/Contents/Info.plist") ?? [:]
                var can: [String] = []
                if let m = Disk.json(e.path + "/Contents/Resources/manifest.json") { can = manifestAbilities(m) }
                else if let access = (info["NSExtension"] as? [String: Any])?["SFSafariWebsiteAccess"] as? [String: Any], access["Level"] as? String == "All" {
                    can = ["read and change every web site you visit"]
                }
                guard !can.isEmpty else { continue }
                r.risky.append(BrowserExtension(browser: b, profile: "", id: e.id, name: info["CFBundleDisplayName"] as? String ?? e.name ?? e.id, version: e.version, path: e.path,
                                                abilities: can, isEnabled: e.isEnabled, isFromStore: true, app: Disk.enclosingApp((e.path as NSString).deletingLastPathComponent)))
            }
        }
    }

    struct PluginEntry: Equatable { var id: String, version: String?, path = "", name: String?, isEnabled: Bool }
    /// Lines look like "+    com.example.ext(1.2)" followed by "Path = ..." and "Display Name = ...".
    static func parsePluginKit(_ output: String) -> [PluginEntry] {
        var out: [PluginEntry] = []
        for line in output.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let eq = t.range(of: " = ") {
                guard !out.isEmpty else { continue }
                let v = String(t[eq.upperBound...])
                switch t[..<eq.lowerBound] {
                case "Path": out[out.count - 1].path = v
                case "Display Name": out[out.count - 1].name = v
                default: break
                }
            } else if let open = t.lastIndex(of: "("), t.hasSuffix(")") {
                var id = String(t[..<open]), on = false
                if let f = id.first, "+-!=?".contains(f) { on = f == "+"; id = String(id.dropFirst()).trimmingCharacters(in: .whitespaces) }
                let version = String(t[t.index(after: open)...].dropLast())
                // "(3 plug-ins)" is the summary line.
                guard !id.isEmpty, !version.contains("plug-in") else { continue }
                out.append(PluginEntry(id: id, version: version, name: nil, isEnabled: on))
            }
        }
        return out.filter { !$0.path.isEmpty }
    }
}
