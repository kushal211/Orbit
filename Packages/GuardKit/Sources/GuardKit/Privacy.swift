import Foundation
import OrbitCore

/// Traces of what was opened and visited. Everything here starts unticked.
struct PrivacyCheck: Sendable {
    let locations: GuardLocations, entries: EntryBuilder, isRunning: @Sendable (String) -> Bool

    struct Trace: Sendable { let id: String, title: String, detail: String, symbol: String, browser: Browser?, main: String }
    struct Result: Sendable { var items: [ScanItem] = [], unreadable: [String] = [] }

    /// Helper files of an SQLite database. They only make sense together with it.
    static let companions = ["-journal", "-wal", "-shm"]

    func run() async throws -> Result {
        await offload {
            var r = Result()
            for t in recentItems(&r) + browserTraces(&r) {
                if Task.isCancelled { break }
                if let i = item(t) { r.items.append(i) }
            }
            return r
        }
    }

    private func item(_ t: Trace) -> ScanItem? {
        guard Disk.presence(t.main) == .exists else { return nil }
        var paths = [entries.entry(t.main)]
        for c in Self.companions where Disk.presence(t.main + c) == .exists { paths.append(entries.entry(t.main + c, note: "Part of the file above. Removed together with it.")) }
        var detail = t.detail
        if let b = t.browser, isRunning(b.bundleID) { detail = "Quit \(b.name) first. " + detail }
        return ScanItem(id: t.id, title: t.title, subtitle: detail, symbol: t.symbol, paths: paths)
    }

    private func recentItems(_ r: inout Result) -> [Trace] {
        var out: [Trace] = []
        let folder = locations.home + "/Library/Application Support/com.apple.sharedfilelist"
        // Only lists of recent things. The same folder also holds the Finder sidebar, which must stay.
        let known = ["com.apple.LSSharedFileList.RecentDocuments": "Recent documents", "com.apple.LSSharedFileList.RecentApplications": "Recent apps",
                     "com.apple.LSSharedFileList.RecentServers": "Recent servers", "com.apple.LSSharedFileList.RecentHosts": "Recent network computers"]
        if let names = Disk.names(folder) {
            for n in names {
                guard n.contains(".sfl"), let title = known[(n as NSString).deletingPathExtension] else { continue }
                out.append(Trace(id: "privacy:" + folder + "/" + n, title: title, detail: "The list in the Apple menu. Your files stay where they are.", symbol: "clock.arrow.circlepath", browser: nil, main: folder + "/" + n))
            }
            let perApp = folder + "/com.apple.LSSharedFileList.ApplicationRecentDocuments"
            if Disk.presence(perApp) == .exists {
                out.append(Trace(id: "privacy:" + perApp, title: "Recent documents in each app", detail: "The Open Recent menus. Your files stay where they are.", symbol: "doc.badge.clock", browser: nil, main: perApp))
            }
        } else { r.unreadable.append("recent items") }
        let quarantine = locations.home + "/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2"
        out.append(Trace(id: "privacy:" + quarantine, title: "Download history kept by macOS", detail: "Addresses of files you downloaded with any app.", symbol: "arrow.down.circle", browser: nil, main: quarantine))
        return out
    }

    private func browserTraces(_ r: inout Result) -> [Trace] {
        var out: [Trace] = []
        for b in locations.browsers {
            guard let profiles = b.profiles() else { r.unreadable.append(b.name); continue }
            for p in profiles {
                func add(_ kind: String, _ title: String, _ detail: String, _ symbol: String, _ path: String) {
                    out.append(Trace(id: "privacy:\(b.key):\(kind):\(path)", title: "\(b.name) \(title)" + (p.name.isEmpty ? "" : " (\(p.name))"), detail: detail, symbol: symbol, browser: b, main: path))
                }
                let signOut = "You will be signed out of web sites."
                switch b.engine {
                case .chromium:
                    add("history", "history", "Visited pages, searches and the list of downloads.", "clock", p.path + "/History")
                    // Newer versions keep cookies in the Network folder.
                    let modern = p.path + "/Network/Cookies"
                    add("cookies", "cookies", signOut, "circle.grid.cross", Disk.presence(modern) == .exists ? modern : p.path + "/Cookies")
                case .firefox: add("cookies", "cookies", signOut, "circle.grid.cross", p.path + "/cookies.sqlite")
                case .safari:
                    add("history", "history", "Visited pages. With iCloud, pages from your other devices can come back.", "clock", p.path + "/History.db")
                    add("cookies", "cookies", signOut, "circle.grid.cross", locations.home + "/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies")
                }
            }
        }
        return out
    }
}
