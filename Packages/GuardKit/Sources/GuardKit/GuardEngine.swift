import AppKit
import OrbitCore

/// Protection section: known threats, things worth checking, browser extensions, configuration profiles and privacy traces.
///
/// Group ids: "threats", "suspicious", "downloads", "extensions", "profiles", "privacy".
/// "threats" is always present, so the app can say "No known threats found" when it is empty.
public struct GuardEngine: SectionEngine {
    public var section: SectionID { .protection }

    private let entries: EntryBuilder
    private let locations: GuardLocations
    private let isRunning: @Sendable (String) -> Bool
    private let runTool: @Sendable (String, [String]) async -> Tool.Result?
    private let readsSystem: Bool

    /// - Parameter policy: the same removal policy that the app gives to its `SafeRemover`, so ignored folders match.
    public init(policy: RemovalPolicy = RemovalPolicy()) {
        self.init(policy: policy, locations: .real, readsSystem: true)
    }

    init(policy: RemovalPolicy, locations: GuardLocations, readsSystem: Bool,
         isRunning: @escaping @Sendable (String) -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty },
         runTool: @escaping @Sendable (String, [String]) async -> Tool.Result? = { await Tool.run($0, $1) }) {
        entries = EntryBuilder(policy: policy); self.locations = locations; self.readsSystem = readsSystem
        self.isRunning = isRunning; self.runTool = runTool
    }

    // MARK: Scan

    public func scan(progress: @escaping ProgressHandler) async throws -> ScanReport {
        var groups: [ScanGroup] = [], notices: [String] = []
        let found = Locked<[String: Int64]>([:])
        @Sendable func report(_ fraction: Double, _ step: String, _ path: String? = nil) {
            let g = found.value
            progress(ScanProgress(fraction: fraction, step: step, currentPath: path.map(SpaceMapper.display), bytesFound: g.values.reduce(0, +), groupBytes: g))
        }
        func add(_ g: ScanGroup) {
            groups.append(g); found.update { $0[g.id] = g.totalBytes }
        }

        report(0, "Launch agents and daemons")
        let launch = LaunchCheck(locations: locations, entries: entries)
        let jobs = try await launch.run()
        try Task.checkCancellation()

        report(0.15, "Installed apps")
        let apps = try await AppCheck(locations: locations, entries: entries).run { report(0.2, "Installed apps", $0) }

        report(0.45, "Downloads")
        let downloads = try await DownloadCheck(locations: locations).run { report(0.55, "Downloads", $0) }
        try Task.checkCancellation()

        // Known threats: one item per family, with everything that belongs to it.
        report(0.75, "Known threats")
        let entries = entries, locations = locations
        let threats = await offload { Self.threatItems(jobs, downloads, launch, entries, locations) }
        add(ScanGroup(id: "threats", title: "Known threats", subtitle: threats.isEmpty ? "No known threats found" : "Exact matches with known malware and adware",
                      symbol: "exclamationmark.shield", unit: .count, items: threats))

        let suspicious = await offload { Self.suspiciousItems(jobs, apps, launch, entries, locations) }
        if !suspicious.isEmpty {
            add(ScanGroup(id: "suspicious", title: "Worth checking", subtitle: "Apps and background programs with something unusual. Not the same as malware.",
                          symbol: "magnifyingglass", unit: .count, items: suspicious))
        }
        let files = await offload { Self.downloadItems(downloads, entries) }
        if !files.isEmpty {
            add(ScanGroup(id: "downloads", title: "Downloaded files", subtitle: "Apps, installers and scripts whose origin cannot be confirmed", symbol: "arrow.down.circle", unit: .count, items: files))
        }
        try Task.checkCancellation()

        report(0.8, "Browser extensions")
        let ext = readsSystem || !locations.browsers.contains(where: { $0.engine == .safari }) ? await ExtensionCheck(locations: locations).run()
            : await ExtensionCheck(locations: Self.withoutSafari(locations)).run()
        if !ext.risky.isEmpty {
            add(ScanGroup(id: "extensions", title: "Browser extensions", subtitle: "\(ext.risky.count) of \(ext.total) can do things worth knowing about",
                          symbol: "puzzlepiece.extension", unit: .count, items: extensionItems(ext.risky)))
        }
        try Task.checkCancellation()

        report(0.88, "Configuration profiles")
        if readsSystem {
            if let profiles = await ProfileCheck.run() {
                if !profiles.isEmpty {
                    add(ScanGroup(id: "profiles", title: "Configuration profiles", subtitle: "Settings that a company, school or app put on this Mac", symbol: "gearshape.2", unit: .count,
                                  items: profiles.map(Self.profileItem)))
                }
            } else { notices.append("Configuration profiles could not be read.") }
        }
        try Task.checkCancellation()

        report(0.93, "Privacy traces")
        let privacy = try await PrivacyCheck(locations: locations, entries: entries, isRunning: isRunning).run()
        if !privacy.items.isEmpty {
            add(ScanGroup(id: "privacy", title: "Privacy traces", subtitle: "Recent items, browser history and cookies", symbol: "hand.raised", items: privacy.items))
        }
        try Task.checkCancellation()

        if readsSystem { notices += await systemNotices() }
        let hidden = Array(Set(privacy.unreadable + ext.unreadable)).sorted()
        if !hidden.isEmpty { notices.append("Not checked without Full Disk Access: \(hidden.joined(separator: ", ")).") }
        if downloads.unreadable { notices.append("The Downloads folder could not be read.") }
        if downloads.wasCut { notices.append("Downloads has very many files. Only the first 20,000 were checked.") }
        if downloads.archives > 0 { notices.append("\(downloads.archives) \(downloads.archives == 1 ? "archive" : "archives") in Downloads (such as zip files) were not opened.") }
        if downloads.cloudOnly > 0 { notices.append("\(downloads.cloudOnly) items in Downloads are only in iCloud and were not checked.") }
        if downloads.unverified > 0 { notices.append("\(downloads.unverified) \(downloads.unverified == 1 ? "file" : "files") in Downloads could not be verified.") }
        let closed = jobs.unreadable + apps.unreadable
        if closed > 0 { notices.append("\(closed) \(closed == 1 ? "app or background program" : "apps or background programs") could not be read, so \(closed == 1 ? "it was" : "they were") not checked.") }
        if privacy.items.contains(where: { $0.id.hasPrefix("privacy:firefox") }) { notices.append("Firefox keeps history and bookmarks in one file, so Orbit leaves its history alone.") }
        notices.append("Orbit checks known names, places and signatures in Applications, Downloads and launch folders. It does not read every file and does not replace the malware protection built into macOS.")
        report(1, "Done")
        return ScanReport(section: .protection, groups: groups, notices: notices)
    }

    private static func withoutSafari(_ l: GuardLocations) -> GuardLocations { var l = l; l.browsers.removeAll { $0.engine == .safari }; return l }

    private func systemNotices() async -> [String] {
        var out: [String] = []
        if let r = await Tool.run("/usr/sbin/spctl", ["--status"], timeout: 5), r.output.contains("disabled") { out.append("Gatekeeper is off, so macOS does not check new apps. You can turn it on in System Settings, Privacy & Security.") }
        if let r = await Tool.run("/usr/bin/csrutil", ["status"], timeout: 5), r.output.contains("disabled") { out.append("System Integrity Protection is off, so macOS files are less protected.") }
        return out
    }

    // MARK: Building items

    private static func threatItems(_ jobs: LaunchCheck.Result, _ downloads: DownloadCheck.Result, _ launch: LaunchCheck, _ entries: EntryBuilder, _ locations: GuardLocations) -> [ScanItem] {
        ThreatFamily.all.compactMap { family in
            var paths: [PathEntry] = [], seen = Set<String>()
            func add(_ e: PathEntry) { if seen.insert(e.id.lowercased()).inserted { paths.append(e) } }
            for f in jobs.findings where f.family?.name == family.name { launch.paths(f, selected: true).forEach(add) }
            for f in downloads.findings where f.family?.name == family.name { add(entries.entry(f.path, selected: true)) }
            for p in family.paths + (paths.isEmpty ? [] : family.ordinaryPaths) {
                let full = p.hasPrefix("~/") ? ThreatFamily.expand(p, locations.home) : locations.systemRoot + p
                guard FileIdentity(path: full) != nil else { continue }
                let whole = entries.entry(full, selected: true)
                // The policy never removes a folder directly inside Library as a whole, but its contents may go.
                let inside = whole.isRemovable ? [] : (Disk.names(full) ?? []).map { entries.entry(full + "/" + $0, selected: true) }
                if inside.contains(where: \.isRemovable) { inside.forEach(add) } else { add(whole) }
            }
            guard !paths.isEmpty else { return nil }
            return ScanItem(id: "threat:" + family.name, title: family.name, subtitle: "\(Severity.known.rawValue). \(family.summary)", symbol: "exclamationmark.shield.fill", paths: paths)
        }
    }

    private static func suspiciousItems(_ jobs: LaunchCheck.Result, _ apps: AppCheck.Result, _ launch: LaunchCheck, _ entries: EntryBuilder, _ locations: GuardLocations) -> [ScanItem] {
        var out: [ScanItem] = []
        for f in apps.findings.sorted(by: { ($0.severity == .modified ? 0 : 1, $0.path) < ($1.severity == .modified ? 0 : 1, $1.path) })
        where ThreatFamily.matching(path: f.path, home: locations.home) == nil {
            let url = URL(fileURLWithPath: f.path)
            out.append(ScanItem(id: "app:" + f.path, title: url.deletingPathExtension().lastPathComponent, subtitle: "\(f.severity.rawValue). " + f.reasons.joined(separator: " "),
                                iconURL: url, paths: [entries.entry(f.path)]))
        }
        for f in jobs.findings where f.family == nil {
            let app = f.target?.path.flatMap(Disk.enclosingApp)
            var text = "\(Severity.check.rawValue). " + f.reasons.joined(separator: " ")
            if f.job.isDisabled { text += " It is turned off now." }
            out.append(ScanItem(id: "launch:" + f.job.plist, title: f.job.label, subtitle: text, iconURL: app.flatMap { Disk.presence($0) == .exists ? URL(fileURLWithPath: $0) : nil },
                                symbol: "gearshape.arrow.triangle.2.circlepath", paths: launch.paths(f, selected: false)))
        }
        return out
    }

    private static func downloadItems(_ r: DownloadCheck.Result, _ entries: EntryBuilder) -> [ScanItem] {
        r.findings.filter { $0.family == nil }.map { f in
            let url = URL(fileURLWithPath: f.path)
            let text = (["\(Severity.check.rawValue)."] + f.reasons + [f.origin?.text.map { $0 + "." }].compactMap { $0 }).joined(separator: " ")
            return ScanItem(id: "download:" + f.path, title: url.lastPathComponent, subtitle: text, iconURL: url, paths: [entries.entry(f.path)])
        }
    }

    private func extensionItems(_ list: [BrowserExtension]) -> [ScanItem] {
        list.map { e in
            var parts = [e.browser.name + (e.profile.isEmpty ? "" : " (\(e.profile))")]
            if !e.isEnabled { parts[0] += ", turned off" }
            var text = parts[0] + ". "
            if !e.isFromStore { text += "Not from the browser's store. " }
            if !e.abilities.isEmpty { text += "It can " + e.abilities.formatted(.list(type: .and, width: .standard).locale(Locale(identifier: "en_US"))) + ". " }
            let id = "extension:\(e.browser.key):\(e.profile):\(e.id)"
            switch e.browser.engine {
            case .chromium:
                // Deleting the folder does not work: the browser downloads the extension again. It has to be removed in the browser.
                return ScanItem(id: id, title: e.name, subtitle: text + "Orbit opens its page in \(e.browser.name), where you can remove it.", symbol: "puzzlepiece.extension",
                                paths: [entries.entry(e.path, removable: false, note: "Shown for information.")], action: .task("open-extension:\(e.browser.key):\(e.id)"))
            case .firefox:
                return ScanItem(id: id, title: e.name, subtitle: text + (isRunning(e.browser.bundleID) ? "Quit Firefox first." : ""), symbol: "puzzlepiece.extension", paths: [entries.entry(e.path)])
            case .safari:
                let app = e.app.map { ($0 as NSString).lastPathComponent }
                return ScanItem(id: id, title: e.name, subtitle: text, iconURL: e.app.map { URL(fileURLWithPath: $0) }, symbol: "puzzlepiece.extension",
                                paths: [entries.entry(e.path, removable: false, measure: false)],
                                protectedReason: "Turn it off in Safari, Settings, Extensions" + (app.map { ", or remove \($0) that contains it." } ?? "."))
            }
        }
    }

    private static func profileItem(_ p: ConfigurationProfile) -> ScanItem {
        var text = "\(Severity.check.rawValue). Applies to \(p.scope)."
        if let o = p.organization { text += " From \(o)." }
        if !p.controls.isEmpty { text += " It controls " + p.controls.formatted(.list(type: .and, width: .standard).locale(Locale(identifier: "en_US"))) + "." }
        return ScanItem(id: "profile:" + p.id, title: p.name, subtitle: text, symbol: "gearshape.2",
                        protectedReason: "Remove it in System Settings, General, Device Management. Your company or school may need it.")
    }

    // MARK: Acting

    public func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome {
        var out = ActionOutcome(), toTrash: [ScanItem] = [], pages: [Browser: [String]] = [:], names: [Browser: [String]] = [:]
        for var item in items where item.protectedReason == nil && item.selection != .none {
            if case .task(let task) = item.action {
                let f = task.split(separator: ":").map(String.init)
                guard f.count == 3, f[0] == "open-extension", ExtensionCheck.isChromiumID(f[2]), let b = locations.browsers.first(where: { $0.key == f[1] && $0.engine == .chromium }) else {
                    out.failures.append(.init(name: item.title, reason: "Orbit does not know this action.")); continue
                }
                pages[b, default: []].append(f[2]); names[b, default: []].append(item.title)
                continue
            }
            if let b = browser(of: item), isRunning(b.bundleID) {
                out.failures.append(.init(name: item.title, reason: "\(b.name) is open. Quit it and try again.")); continue
            }
            if let app = runningApp(in: item) {
                out.failures.append(.init(name: item.title, reason: "\(app) is open. Quit it and try again.")); continue
            }
            if item.id.hasPrefix("privacy:") { Self.pairCompanions(&item) }
            toTrash.append(item)
        }

        // Read the job names now: the files are gone afterwards.
        var labels: [String: String] = [:]
        for p in toTrash.flatMap(\.paths) where p.isSelected && locations.launchFolders.contains((p.url.path as NSString).deletingLastPathComponent) {
            labels[p.url.path] = LaunchJob(plist: p.url.path)?.label
        }
        if !toTrash.isEmpty { out.merge(await remover.trash(toTrash, progress: progress)) }
        for f in out.trashed { if let label = labels[f.original.path] { await stop(label, plist: f.original.path) } }

        for (b, ids) in pages where !Task.isCancelled {
            // One extension opens its own page; several open the full list once.
            let url = ids.count == 1 ? "\(b.extensionsPage)?id=\(ids[0])" : b.extensionsPage
            if !Orbit.isDryRun {
                let r = await runTool("/usr/bin/open", ["-b", b.bundleID, url])
                guard let r, r.status == 0, !r.timedOut else { out.failures.append(.init(name: names[b, default: []].joined(separator: ", "), reason: "\(b.name) could not be opened.")); continue }
            }
            out.completedTasks.append("Opened the extensions page in \(b.name)")
        }
        return out
    }

    private func browser(of item: ScanItem) -> Browser? {
        let f = item.id.split(separator: ":")
        guard f.count > 2, f[0] == "privacy" || f[0] == "extension" else { return nil }
        return locations.browsers.first { $0.key == f[1] }
    }

    private func runningApp(in item: ScanItem) -> String? {
        for p in item.paths where p.isSelected && p.url.pathExtension.lowercased() == "app" {
            if let id = Disk.plist(p.url.path + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String, isRunning(id) { return p.url.deletingPathExtension().lastPathComponent }
        }
        return nil
    }

    /// A database and its helper files are removed together or not at all.
    static func pairCompanions(_ item: inout ScanItem) {
        let ticked = Dictionary(item.paths.map { ($0.url.path, $0.isSelected) }, uniquingKeysWith: { a, _ in a })
        for i in item.paths.indices {
            for c in PrivacyCheck.companions where item.paths[i].url.path.hasSuffix(c) {
                if let main = ticked[String(item.paths[i].url.path.dropLast(c.count))] { item.paths[i].isSelected = main && item.paths[i].isRemovable }
            }
        }
    }

    /// Stops a job whose file was just removed, so it does not run until the next login. Jobs of the system domain need an
    /// administrator and stop at the next restart.
    private func stop(_ label: String, plist: String) async {
        guard !Orbit.isDryRun, !plist.hasPrefix("/Library/LaunchDaemons/") else { return }
        let service = "gui/\(getuid())/\(label)"
        // A file can carry any name. Only stop the job when it was really started from this file.
        guard let r = await runTool("/bin/launchctl", ["print", service]), r.status == 0,
              r.output.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "path = \(plist)" }) else { return }
        _ = await runTool("/bin/launchctl", ["bootout", service])
    }
}
