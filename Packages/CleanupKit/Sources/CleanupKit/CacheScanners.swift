import OrbitCore
import Foundation

/// Shared state for one cleanup scan. Scanners only read the disk and add candidates to the collector.
struct CleanupScan {
    let home: URL
    let collector: Collector
    /// Folders of other apps may only be opened with Full Disk Access, otherwise macOS asks for each app.
    let canReadProtected: Bool
    /// False when scanning a temporary home, so nothing outside it is listed.
    let includesSystem: Bool
    var apps: AppIndex { collector.apps }
    var running: RunningPrograms { collector.running }
    var library: URL { home.sub("Library") }
    var support: URL { library.sub("Application Support") }
    var caches: URL { library.sub("Caches") }
}

// MARK: Browsers

extension CleanupScan {
    struct Browser { let name: String, id: String, support: String?, caches: [String] }
    static let chromium: [Browser] = [
        .init(name: "Google Chrome", id: "com.google.Chrome", support: "Google/Chrome", caches: ["Google/Chrome", "com.google.Chrome"]),
        .init(name: "Google Chrome Beta", id: "com.google.Chrome.beta", support: "Google/Chrome Beta", caches: ["Google/Chrome Beta", "com.google.Chrome.beta"]),
        .init(name: "Google Chrome Canary", id: "com.google.Chrome.canary", support: "Google/Chrome Canary", caches: ["Google/Chrome Canary", "com.google.Chrome.canary"]),
        .init(name: "Chromium", id: "org.chromium.Chromium", support: "Chromium", caches: ["Chromium", "org.chromium.Chromium"]),
        .init(name: "Microsoft Edge", id: "com.microsoft.edgemac", support: "Microsoft Edge", caches: ["Microsoft Edge", "com.microsoft.edgemac"]),
        .init(name: "Brave", id: "com.brave.Browser", support: "BraveSoftware/Brave-Browser", caches: ["BraveSoftware/Brave-Browser", "com.brave.Browser"]),
        .init(name: "Arc", id: "company.thebrowser.Browser", support: "Arc/User Data", caches: ["Arc/User Data", "company.thebrowser.Browser"]),
        .init(name: "Dia", id: "company.thebrowser.dia", support: "Dia/User Data", caches: ["Dia/User Data", "company.thebrowser.dia"]),
        .init(name: "Vivaldi", id: "com.vivaldi.Vivaldi", support: "Vivaldi", caches: ["Vivaldi", "com.vivaldi.Vivaldi"]),
        .init(name: "Opera", id: "com.operasoftware.Opera", support: "com.operasoftware.Opera", caches: ["com.operasoftware.Opera"]),
        .init(name: "Comet", id: "ai.perplexity.comet", support: "Comet", caches: ["Comet", "ai.perplexity.comet"]),
    ]
    /// Folder names Chromium and Electron create for data they rebuild. Offline site data is not in this list.
    static let engineCaches: Set<String> = ["cache", "code cache", "gpucache", "gpupersistentcache", "dawncache", "dawngraphitecache", "dawnwebgpucache",
        "graphitedawncache", "grshadercache", "shadercache", "cacheddata", "cache.noindex", "component_crx_cache", "extensions_crx_cache", "cachedextensionvsixs", "media cache"]

    func browsers() {
        for b in Self.chromium {
            let app = apps[b.id]
            func add(_ u: URL) {
                collector.add(u, group: "browsers", key: b.id, title: app?.name ?? b.name, subtitle: "Web pages load a little slower the first time", app: app, symbol: "globe", ticked: true)
            }
            for c in b.caches {
                let root = caches.sub(c)
                // One entry per cache kind and profile, so the list shows what is inside.
                for u in FS.children(root) {
                    let inner = FS.folders(u).filter { Self.engineCaches.contains($0.lastPathComponent.lowercased()) }
                    if inner.isEmpty { add(u) } else { inner.forEach(add) }
                }
                collector.reserve(root)
            }
            if let s = b.support {
                let root = support.sub(s)
                engineCacheFolders(in: root).forEach(add)
                for profile in FS.folders(root) where FS.exists(profile.sub("Preferences")) { engineCacheFolders(in: profile).forEach(add) }
            }
        }
        for (name, id, folder) in [("Firefox", "org.mozilla.firefox", "Firefox"), ("Zen", "app.zen-browser.zen", "zen"), ("LibreWolf", "io.gitlab.librewolf-community", "librewolf")] {
            let app = apps[id]
            for u in FS.folders(caches.sub(folder + "/Profiles")) + [caches.sub(id)] {
                collector.add(u, group: "browsers", key: id, title: app?.name ?? name, subtitle: "Web pages load a little slower the first time", app: app, symbol: "globe", ticked: true)
            }
        }
        let safari = apps["com.apple.Safari"]
        var places = [caches.sub("com.apple.Safari")]
        if canReadProtected { places += FS.children(library.sub("Containers/com.apple.Safari/Data/Library/Caches")) }
        for u in places {
            collector.add(u, group: "browsers", key: "com.apple.Safari", title: "Safari", subtitle: "Web pages load a little slower the first time", app: safari, symbol: "safari", ticked: true)
        }
    }
    func engineCacheFolders(in folder: URL) -> [URL] {
        FS.folders(folder).filter { Self.engineCaches.contains($0.lastPathComponent.lowercased()) }
    }
}

// MARK: App caches

extension CleanupScan {
    /// Apple apps whose caches are plain downloads. Other Apple caches belong to system services and are left alone.
    static let appleApps: Set<String> = ["com.apple.maps", "com.apple.music", "com.apple.itunes", "com.apple.appstore", "com.apple.news", "com.apple.stocks",
        "com.apple.weather", "com.apple.helpd", "com.apple.helpviewer", "com.apple.python", "com.apple.preview", "com.apple.quicktimeplayerx", "com.apple.textedit", "com.apple.tv"]
    static let appleNames = ["com.apple.helpd": "Mac Help", "com.apple.itunes": "Music and media store", "com.apple.python": "Python"]
    /// System folders in Caches without an Apple style name.
    static let systemCaches: Set<String> = ["cloudkit", "geoservices", "familycircle", "familycircled", "passkit", "gamekit", "animoji", "metadata", "temporaryitems",
        "askpermissiond", "storekit", "knowledge", "icloud", "sync", "ssu", "rea"]
    /// Caches that are known to hold things an app does not simply make again.
    static let cautions: [(match: String, note: String)] = [
        ("jetbrains", "Also holds local file history from your projects."), ("androidstudio", "Also holds local file history from your projects."),
        ("spotify", "Songs saved for offline use may need to be downloaded again."), ("deezer", "Songs saved for offline use may need to be downloaded again."),
        ("tidal", "Songs saved for offline use may need to be downloaded again."), ("playwright", "Test browsers must be installed again by hand."),
        ("cypress", "The test app must be installed again by hand."), ("puppeteer", "Test browsers must be installed again by hand."),
        ("restic", "Backups run slowly until this is built again."), ("borg", "Also holds safety records for encrypted backups."), ("arq", "May hold backup data."),
        ("backup", "May hold backup data."), ("dropbox", "May hold files that are still syncing."), ("onedrive", "May hold files that are still syncing."),
        ("googledrive", "May hold files that are still syncing."), ("drivefs", "May hold files that are still syncing."), ("syncthing", "May hold files that are still syncing."),
        ("nextcloud", "May hold files that are still syncing."), ("outlook", "May hold messages that are not sent yet."), ("autosave", "May hold unsaved work."),
        ("draft", "May hold unsaved work."), ("recover", "May hold unsaved work."), ("virtualenv", "Holds Python environments, not a cache."),
        ("davinci", "May hold render files."), ("ableton", "May hold project files."),
    ]
    static func caution(_ path: String) -> String? {
        let p = path.lowercased().replacingOccurrences(of: " ", with: "")
        return cautions.first { p.contains($0.match) }?.note
    }

    func appCaches() {
        for u in FS.children(caches) { cacheFolder(u, depth: 2) }
        electronCaches(in: support, depth: 2)
        guard canReadProtected else { return }
        for box in FS.folders(library.sub("Containers")) {
            let id = containerID(box), low = id.lowercased()
            if low.hasPrefix("com.apple."), !Self.appleApps.contains(low) { continue }
            let app = apps.owner(of: id)
            for u in FS.children(box.sub("Data/Library/Caches")) { addCache(u, name: id, app: app) }
            electronCaches(in: box.sub("Data/Library/Application Support"), depth: 1, owner: (id, app))
        }
    }
    /// Newer containers have a random folder name and keep the app id in a metadata file.
    func containerID(_ box: URL) -> String {
        let name = box.lastPathComponent
        guard UUID(uuidString: name) != nil else { return name }
        return FS.plist(box.sub(".com.apple.containermanagerd.metadata.plist"))?["MCMMetadataIdentifier"] as? String ?? name
    }
    private func cacheFolder(_ u: URL, depth: Int) {
        let name = u.lastPathComponent, low = name.lowercased()
        if name.hasPrefix(".") || collector.isCovered(u) || Self.systemCaches.contains(low) { return }
        if low.hasPrefix("com.apple."), !Self.appleApps.contains(low) { return }
        let app = apps.owner(of: name)
        // A maker's folder such as "Google" can hold caches of several apps.
        let isMaker = ["google", "microsoft", "adobe", "jetbrains", "mozilla", "bravesoftware"].contains(low)
        if collector.containsClaimed(u) || (isMaker && app == nil) {
            if depth > 0 { for c in FS.children(u) { cacheFolder(c, depth: depth - 1) } }
            return
        }
        addCache(u, name: name, app: app)
    }
    private func addCache(_ u: URL, name: String, app: KnownApp?) {
        let caution = Self.caution(u.path.replacingOccurrences(of: home.path, with: ""))
        var ticked = caution == nil, note = caution
        if app == nil, !Self.appleApps.contains(name.lowercased()) {
            if AppIndex.isBundleID(name) { note = Collector.join("No installed app was found for this cache.", note) }
            else { ticked = false; note = Collector.join("Orbit does not know which app made this.", note) }
        }
        collector.add(u, group: "app-caches", key: app?.id ?? name.lowercased(), title: app?.name ?? Self.appleNames[name.lowercased()] ?? name, app: app, symbol: "shippingbox", ticked: ticked, note: note)
    }
    /// Finds web based apps by files that only Chromium profiles have, then lists their cache folders.
    private func electronCaches(in folder: URL, depth: Int, owner: (String, KnownApp?)? = nil, parent: String? = nil) {
        for u in FS.folders(folder) {
            let name = u.lastPathComponent
            if name.lowercased().hasPrefix("com.apple.") || name.hasPrefix(".") || Collector.isOwn(name) || collector.isCovered(u) { continue }
            let isProfile = ["Local State", "Local Storage", "Preferences", "Cookies", "Network/Cookies"].filter { FS.exists(u.sub($0)) }.count >= 2
            if isProfile {
                let app = owner?.1 ?? apps.owner(of: name)
                // Profile folders such as "Default" say little, so the app folder above them gives the name.
                let key = owner?.0 ?? (app == nil ? parent ?? name : name)
                for c in engineCacheFolders(in: u) + FS.folders(u.sub("Partitions")).flatMap(engineCacheFolders) { addCache(c, name: key, app: app) }
            } else if depth > 1 { electronCaches(in: u, depth: depth - 1, owner: owner, parent: name) }
        }
    }
}

// MARK: Logs

extension CleanupScan {
    func logs() {
        for u in FS.children(library.sub("Logs")) {
            let name = u.lastPathComponent, low = name.lowercased()
            if name.hasPrefix(".") || low == "coresimulator" { continue }
            if low == "diagnosticreports" || low == "crashreporter" {
                collector.add(u, group: "logs", key: "crash-reports", title: "Crash reports", subtitle: "Written when an app stops unexpectedly", symbol: "exclamationmark.triangle", ticked: true)
                continue
            }
            let app = apps.owner(of: name), isFolder = FS.isFolder(u)
            if app != nil || isFolder {
                collector.add(u, group: "logs", key: app?.id ?? low, title: app?.name ?? name, app: app, symbol: "doc.text", ticked: true)
            } else {
                collector.add(u, group: "logs", key: "other", title: "Other logs", symbol: "doc.text", ticked: true)
            }
        }
        collector.add(library.sub("Logs/CoreSimulator"), group: "logs", key: "simulator", title: "Simulator logs", symbol: "iphone", ticked: true)
        if canReadProtected {
            for box in FS.folders(library.sub("Containers")) {
                let id = containerID(box)
                if id.lowercased().hasPrefix("com.apple.") { continue }
                let app = apps.owner(of: id)
                for u in FS.children(box.sub("Data/Library/Logs")) {
                    collector.add(u, group: "logs", key: app?.id ?? id.lowercased(), title: app?.name ?? id, app: app, symbol: "doc.text", ticked: true)
                }
            }
        }
        guard includesSystem else { return }
        // Only finished log files. Files the system still writes to are left alone.
        let finished: Set<String> = ["gz", "bz2", "old", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
        let system = FS.children(URL(fileURLWithPath: "/private/var/log")).filter { finished.contains($0.pathExtension.lowercased()) }
            + FS.folders(URL(fileURLWithPath: "/Library/Logs")).filter { !$0.lastPathComponent.lowercased().hasPrefix("com.apple") && $0.lastPathComponent != "DiagnosticReports" }
        for u in system {
            collector.add(u, group: "logs", key: "system", title: "System logs", subtitle: "Shared by all users of this Mac", symbol: "gearshape.2", ticked: false, note: "macOS asks for your password to remove this.")
        }
    }
}
