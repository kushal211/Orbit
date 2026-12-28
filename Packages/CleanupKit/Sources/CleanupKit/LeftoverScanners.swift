import OrbitCore
import Foundation

extension CleanupScan {
    static let installerTypes: Set<String> = ["dmg", "pkg", "mpkg", "xip"]

    func installers() {
        func look(_ folder: URL, depth: Int) {
            for u in FS.children(folder) where !u.lastPathComponent.hasPrefix(".") {
                guard let s = FS.info(u.path) else { continue }
                if Self.installerTypes.contains(u.pathExtension.lowercased()) {
                    let added = max(FS.created(s), FS.modified(s))
                    collector.add(u, group: "installers", key: u.path.lowercased(), title: u.lastPathComponent, subtitle: "Added \(Ages.text(since: added))", symbol: "opticaldiscdrive",
                                  ticked: false, note: Date().timeIntervalSince(added) < 7 * 86_400 ? "Added this week." : nil)
                } else if FS.isFolder(s), u.pathExtension.isEmpty, depth > 0 { look(u, depth: depth - 1) }
            }
        }
        look(home.sub("Downloads"), depth: 2)
    }

    func mailDownloads() {
        guard canReadProtected else { return }
        for u in FS.children(library.sub("Containers/com.apple.mail/Data/Library/Mail Downloads")) where !u.lastPathComponent.hasPrefix(".") {
            let names = FS.children(u).map(\.lastPathComponent).filter { !$0.hasPrefix(".") }
            collector.add(u, group: "mail", key: "mail", title: "Opened attachments", subtitle: "Copies made when you opened an attachment", app: apps["com.apple.mail"], symbol: "paperclip",
                          ticked: false, note: Collector.join("The original stays in Mail. Changes you made to this copy are lost.", names.isEmpty ? nil : names.prefix(3).joined(separator: ", ")))
        }
    }

    func deviceBackups() {
        guard canReadProtected else { return }
        for u in FS.folders(support.sub("MobileSync/Backup")) {
            let info = FS.plist(u.sub("Info.plist")), date = info?["Last Backup Date"] as? Date
            let title = info?["Device Name"] as? String ?? info?["Display Name"] as? String ?? "Device backup"
            let parts = [info?["Product Name"] as? String, (info?["Product Version"] as? String).map { "version \($0)" }, date.map { "backed up \(Ages.text(since: $0))" }].compactMap { $0 }
            collector.add(u, group: "backups", key: u.lastPathComponent, title: title, subtitle: parts.isEmpty ? nil : parts.joined(separator: ", "), symbol: "iphone",
                          ticked: false, note: "This may be the only backup of this device.", lastUsed: date)
        }
    }

    func broken() {
        for u in FS.children(library.sub("Preferences")) + FS.children(library.sub("Preferences/ByHost")) where u.pathExtension == "plist" {
            // Files changed a moment ago may still be in use, and unreadable files are not proof of damage.
            guard let s = FS.info(u.path), FS.isFile(s), !FS.isDataless(s), Date().timeIntervalSince(FS.modified(s)) > 3600, let d = try? Data(contentsOf: u),
                  (try? PropertyListSerialization.propertyList(from: d, format: nil)) == nil else { continue }
            let app = apps.owner(of: u.lastPathComponent)
            collector.add(u, group: "broken", key: "preferences", title: "Damaged preference files", subtitle: "Apps cannot read these files", symbol: "slider.horizontal.3",
                          ticked: false, note: "\(app.map { "Belongs to \($0.name). " } ?? "")The file is not a valid settings file.")
        }
        for folder in [library.sub("LaunchAgents")] + (includesSystem ? ["/Library/LaunchAgents", "/Library/LaunchDaemons"].map { URL(fileURLWithPath: $0) } : []) {
            for u in FS.children(folder) where u.pathExtension == "plist" {
                guard let p = FS.plist(u), let missing = Self.missingProgram(p) else { continue }
                let label = p["Label"] as? String ?? u.deletingPathExtension().lastPathComponent
                collector.add(u, group: "broken", key: "login:" + u.path.lowercased(), title: label, subtitle: "Background item whose program is gone", symbol: "bolt.slash",
                              ticked: false, note: Collector.join("Its program is missing: \(missing).", folder.path.hasPrefix("/Library") ? "macOS asks for your password to remove this." : nil))
            }
        }
    }
    /// The missing program of a launch agent, or nil when it exists or cannot be judged.
    static func missingProgram(_ p: [String: Any]) -> String? {
        let args = p["ProgramArguments"] as? [String] ?? []
        guard let program = p["Program"] as? String ?? args.first, program.hasPrefix("/"), p["BundleProgram"] == nil else { return nil }
        func isMissing(_ path: String) -> Bool {
            // A program on a disk that is not connected now is not broken.
            guard path.hasPrefix("/"), !path.hasPrefix("/Volumes/"), !path.contains("$"), !path.contains("*") else { return false }
            var s = stat()
            return stat(path, &s) != 0 && errno == ENOENT
        }
        if isMissing(program) { return program }
        let shells: Set<String> = ["sh", "bash", "zsh", "python3", "python", "ruby", "perl", "node", "osascript"]
        if shells.contains((program as NSString).lastPathComponent), args.count > 1, args[1].hasPrefix("/"), !args[1].contains(" "), isMissing(args[1]) { return args[1] }
        return nil
    }

    // MARK: Trash

    /// Everything Finder deletes when it empties the Trash: this disk, connected disks and iCloud Drive. Nil when a part may not be read.
    static func trashContents(home: URL, includesSystem: Bool) -> [URL]? {
        var places = [home.sub(".Trash")]
        if includesSystem {
            places += FS.folders(URL(fileURLWithPath: "/Volumes")).map { $0.sub(".Trashes/\(getuid())") }
            places += ["Library/Mobile Documents/.Trash", "Library/Mobile Documents/com~apple~CloudDocs/.Trash"].map(home.sub)
        }
        var all: [URL] = []
        for p in places {
            guard let inside = FS.contents(p) else { return nil }
            all += inside.filter { $0.lastPathComponent != ".DS_Store" }
        }
        return all
    }
    func trash() -> [String] {
        guard let all = Self.trashContents(home: home, includesSystem: includesSystem) else {
            return canReadProtected ? ["The Trash could not be read, so it is not listed."] : []
        }
        guard !all.isEmpty else { return [] }
        let paths = all.map { PathEntry(url: $0, isSelected: false, isRemovable: false) }
        collector.append(ScanItem(id: CleanupEngine.emptyTrashID, title: "Trash", subtitle: "Emptying the Trash cannot be undone", symbol: "trash", paths: paths, action: .task(CleanupEngine.emptyTrashID)), group: "trash")
        return []
    }
}
