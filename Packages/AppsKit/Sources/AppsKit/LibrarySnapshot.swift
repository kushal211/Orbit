import Foundation

struct LaunchJob: Sendable { var url: URL, label: String?, programs: [String], owners: [String], isReadable: Bool }
struct PlugIn: Sendable { var url: URL, id: String?, name: String }
struct CrashReport: Sendable { var url: URL, id: String?, name: String }

/// One reading of the Library folders. Nothing is changed and nothing inside containers is opened without permission.
struct LibrarySnapshot: Sendable {
    enum Place: Sendable, CaseIterable {
        case support, caches, preferences, byHost, containers, groupContainers, savedState, httpStorages, webKit, cookies, logs, scripts, recents, synced, autosave
        var folder: String {
            switch self {
            case .support: "Application Support"
            case .caches: "Caches"
            case .preferences: "Preferences"
            case .byHost: "Preferences/ByHost"
            case .containers: "Containers"
            case .groupContainers: "Group Containers"
            case .savedState: "Saved Application State"
            case .httpStorages: "HTTPStorages"
            case .webKit: "WebKit"
            case .cookies: "Cookies"
            case .logs: "Logs"
            case .scripts: "Application Scripts"
            case .recents: "Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"
            case .synced: "SyncedPreferences"
            case .autosave: "Autosave Information"
            }
        }
        /// Folders whose names are used only by apps, never by command line tools.
        var provesApp: Bool { [.containers, .savedState, .httpStorages, .webKit, .scripts].contains(self) }
        /// The identifier or name that a file name stands for, or nil when the file is something else.
        func key(_ name: String) -> String? {
            func cut(_ s: String) -> String? { name.lowercased().hasSuffix(s) ? String(name.dropLast(s.count)) : nil }
            switch self {
            case .preferences, .synced, .autosave: return cut(".plist")
            case .byHost:
                guard let base = cut(".plist"), let dot = base.lastIndex(of: "."), BundleID.isUUID(String(base[base.index(after: dot)...])) else { return nil }
                return String(base[..<dot])
            case .savedState: return cut(".savedstate")
            case .httpStorages: return cut(".binarycookies") ?? name
            case .cookies: return cut(".binarycookies")
            case .logs: return cut(".log") ?? name
            case .recents: return cut(".sfl") ?? cut(".sfl2") ?? cut(".sfl3") ?? cut(".sfl4")
            default: return name
            }
        }
    }
    struct Entry: Sendable { var url: URL, key: String, place: Place, isShared: Bool }

    var entries: [Entry] = []
    var jobs: [LaunchJob] = []
    var helpers: [URL] = []
    var plugIns: [PlugIn] = []
    var reports: [CrashReport] = []
    var receipts: [URL] = []
    var userCaches: [URL] = []
    var unreadable: [String] = []

    static let plugInFolders = ["Internet Plug-Ins", "QuickLook", "Spotlight", "PreferencePanes", "Services", "Input Methods", "Screen Savers", "ColorPickers",
        "Audio/Plug-Ins/Components", "Audio/Plug-Ins/HAL", "Audio/Plug-Ins/VST", "Audio/Plug-Ins/VST3", "Audio/Plug-Ins/CLAP", "Address Book Plug-Ins", "Automator", "Mail/Bundles"]

    static func read(_ env: AppsEnvironment) -> LibrarySnapshot {
        var s = LibrarySnapshot()
        let mine = env.home.appending(path: "Library"), containersOK = env.canReadContainers()
        func names(_ u: URL) -> [String] {
            if let n = Paths.names(in: u) { return n.filter { !$0.hasPrefix(".") }.sorted() }
            if Paths.exists(u.path) { s.unreadable.append(u.path) }
            return []
        }
        for (root, shared) in [(mine, false), (env.library, true)] {
            for place in Place.allCases where !shared || [.support, .caches, .preferences, .logs].contains(place) {
                let folder = root.appending(path: place.folder)
                for n in names(folder) {
                    guard let raw = place.key(n) else { continue }
                    var key: String? = raw
                    let u = folder.appending(path: n)
                    if BundleID.isUUID(raw) {
                        // Newer containers are named by a random id; the real name is inside.
                        key = nil
                        if containersOK, place == .containers || place == .groupContainers {
                            key = PropertyList.read(u.appending(path: ".com.apple.containermanagerd.metadata.plist"))?["MCMMetadataIdentifier"] as? String
                        }
                    }
                    if let key { s.entries.append(Entry(url: u, key: key, place: place, isShared: shared)) }
                }
            }
            for f in ["LaunchAgents", "LaunchDaemons"] where shared || f == "LaunchAgents" {
                for n in names(root.appending(path: f)) where n.lowercased().hasSuffix(".plist") { s.jobs.append(job(root.appending(path: f).appending(path: n))) }
            }
            for f in plugInFolders where !f.hasPrefix("Mail") || env.canReadContainers() {
                for n in names(root.appending(path: f)) {
                    let u = root.appending(path: f).appending(path: n)
                    s.plugIns.append(PlugIn(url: u, id: (AppInventory.info(of: u)?["CFBundleIdentifier"] as? String)?.lowercased(), name: (n as NSString).deletingPathExtension))
                }
            }
            for f in ["Logs/DiagnosticReports", "Logs/DiagnosticReports/Retired"] {
                for n in names(root.appending(path: f)) { if let r = report(root.appending(path: f).appending(path: n)) { s.reports.append(r) } }
            }
        }
        s.helpers = names(env.library.appending(path: "PrivilegedHelperTools")).map { env.library.appending(path: "PrivilegedHelperTools").appending(path: $0) }
        s.receipts = names(env.receipts).filter { $0.hasSuffix(".plist") || $0.hasSuffix(".bom") }.map { env.receipts.appending(path: $0) }
        s.userCaches = env.userCacheFolders.flatMap { f in names(f).map { f.appending(path: $0) } }
        return s
    }

    static func job(_ url: URL) -> LaunchJob {
        guard let d = PropertyList.read(url) else { return LaunchJob(url: url, label: nil, programs: [], owners: [], isReadable: false) }
        var programs = [d["Program"] as? String].compactMap { $0 }
        // The first argument is the program. Later ones matter when the program is a shell.
        programs += (d["ProgramArguments"] as? [String] ?? []).filter { $0.hasPrefix("/") }
        let owners = (d["AssociatedBundleIdentifiers"] as? [String]) ?? (d["AssociatedBundleIdentifiers"] as? String).map { [$0] } ?? []
        return LaunchJob(url: url, label: d["Label"] as? String, programs: programs, owners: owners.map { $0.lowercased() }, isReadable: true)
    }

    /// Crash reports start with one line of JSON that names the app. Older ones only have the file name.
    static func report(_ url: URL) -> CrashReport? {
        guard ["ips", "crash", "hang", "diag", "spin"].contains(url.pathExtension.lowercased()) else { return nil }
        let file = url.lastPathComponent
        guard let r = file.range(of: #"[-_]\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) else { return nil }
        var name = String(file[..<r.lowerBound]), id: String?
        if name.hasPrefix("ExcUserFault_") { name = String(name.dropFirst("ExcUserFault_".count)) }
        if url.pathExtension.lowercased() == "ips", let h = try? FileHandle(forReadingFrom: url) {
            defer { try? h.close() }
            if let d = try? h.read(upToCount: 8192), let line = d.split(separator: 10).first,
               let j = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { id = (j["bundleID"] as? String)?.lowercased() }
        }
        return CrashReport(url: url, id: id.flatMap { $0.isEmpty ? nil : $0 }, name: name)
    }
}
