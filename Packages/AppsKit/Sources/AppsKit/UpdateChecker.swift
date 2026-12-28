import Foundation
import OrbitCore

struct FeedItem: Sendable, Equatable {
    var build: String?, short: String?, notes: String?, download: String?, link: String?
    var minimumSystem: String?, maximumSystem: String?, channel: String?, system: String?
}

/// Reads a Sparkle appcast.
final class AppcastParser: NSObject, XMLParserDelegate {
    private var items: [FeedItem] = [], current: FeedItem?, text = "", inDeltas = false
    static func parse(_ data: Data) -> [FeedItem]? {
        let d = AppcastParser(), p = XMLParser(data: data)
        p.delegate = d; p.shouldResolveExternalEntities = false
        return p.parse() ? d.items : nil
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        text = ""
        switch name {
        case "item": current = FeedItem()
        case "sparkle:deltas": inDeltas = true
        case "enclosure" where !inDeltas:
            guard var item = current else { return }
            // Some items list one file per system. Windows files are not for this Mac.
            if let os = a["sparkle:os"], !os.lowercased().hasPrefix("mac") {
                if item.download == nil { item.system = os }
            } else {
                item.system = nil
                item.download = a["url"]
                item.build = item.build ?? a["sparkle:version"]
                item.short = item.short ?? a["sparkle:shortVersionString"]
            }
            current = item
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { if text.utf8.count < 4096 { text += s } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines), v = t.isEmpty ? nil : t
        switch name {
        case "item": if let c = current { items.append(c) }; current = nil
        case "sparkle:deltas": inDeltas = false
        case "sparkle:version": if let v { current?.build = v }
        case "sparkle:shortVersionString": if let v { current?.short = v }
        case "sparkle:releaseNotesLink": if current?.notes == nil { current?.notes = v }
        case "sparkle:minimumSystemVersion": current?.minimumSystem = v
        case "sparkle:maximumSystemVersion": current?.maximumSystem = v
        case "sparkle:channel": current?.channel = v
        case "link": current?.link = v
        default: break
        }
        text = ""
    }
}

struct UpdateResult: Sendable {
    enum Origin: Sendable, Hashable { case sparkle, appStore, homebrew(String) }
    struct Found: Sendable { var update: AppUpdate, origin: Origin }
    var found: [Found] = []
    /// Names of apps whose update source did not answer.
    var failed: [String] = []
    /// App Store apps that share one listing with iPhone, where the Mac version cannot be told apart.
    var unclear: [String] = []
    /// Apps that publish no update information Orbit can read.
    var unknownCount = 0
}

struct UpdateChecker: Sendable {
    let env: AppsEnvironment
    var system: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }()

    func check(_ apps: [InstalledApp], progress: @escaping @Sendable (Double, String) -> Void = { _, _ in }) async -> UpdateResult {
        let mine = apps.filter { $0.protectedReason == nil && $0.source != .apple }
        let casks = AppInventory(env: env).casks()
        var store: [InstalledApp] = [], brew: [InstalledApp] = [], sparkle: [(InstalledApp, URL)] = [], out = UpdateResult()
        for a in mine {
            if a.source == .appStore, a.bundleID != nil { store.append(a) }
            else if let feed = Self.feed(of: a) { sparkle.append((a, feed)) }
            else if casks[a.url.lastPathComponent.lowercased()] != nil, env.brew != nil { brew.append(a) }
            else { out.unknownCount += 1 }
        }
        progress(0.1, "App Store")
        out.merge(await appStore(store))
        progress(0.3, "Homebrew")
        if !brew.isEmpty, !Task.isCancelled { out.merge(await homebrew(brew, casks: casks)) }
        progress(0.5, "Developer update feeds")
        for r in await parallelMap(sparkle, limit: 4, { await self.sparkle($0.0, feed: $0.1) }) { out.merge(r) }
        out.found.sort { $0.update.app.name.localizedStandardCompare($1.update.app.name) == .orderedAscending }
        return out
    }

    static func feed(of a: InstalledApp) -> URL? {
        guard let s = AppInventory.info(of: a.url)?["SUFeedURL"] as? String, let u = URL(string: s.trimmingCharacters(in: .whitespaces)),
              u.scheme?.lowercased() == "https", u.host() != nil else { return nil }
        return u
    }

    // MARK: Sparkle

    func sparkle(_ a: InstalledApp, feed: URL) async -> UpdateResult {
        guard let d = try? await env.fetch(feed), let items = AppcastParser.parse(d) else { return UpdateResult(failed: Task.isCancelled ? [] : [a.name]) }
        guard let info = AppInventory.info(of: a.url), let best = Self.best(items, info: info, system: system) else { return UpdateResult() }
        func link(_ s: String?) -> URL? {
            guard let s, let u = URL(string: s, relativeTo: feed)?.absoluteURL, u.scheme?.lowercased() == "https" else { return nil }
            return u
        }
        let up = AppUpdate(app: a, newVersion: best.short ?? best.build ?? "", releaseNotes: link(best.notes), downloadURL: link(best.download) ?? link(best.link))
        return UpdateResult(found: [.init(update: up, origin: .sparkle)])
    }
    /// The newest item that runs on this system and is newer than the installed version.
    static func best(_ items: [FeedItem], info: [String: Any], system: String) -> FeedItem? {
        let build = info["CFBundleVersion"] as? String, short = info["CFBundleShortVersionString"] as? String
        let usable = items.filter { i in
            i.channel == nil && i.system == nil && (i.build ?? i.short) != nil
                && (i.minimumSystem.map { !Version.isNewer($0, than: system) } ?? true) && (i.maximumSystem.map { !Version.isNewer(system, than: $0) } ?? true)
        }
        let newer = usable.filter { i in
            // Sparkle defines the build number as the one to compare. The visible version is the fallback.
            if let b = i.build, let build { return Version.isNewer(b, than: build) }
            if let s = i.short ?? i.build, let short { return Version.isNewer(s, than: short) }
            return false
        }
        return newer.max { Version.compare($0.build ?? $0.short ?? "", $1.build ?? $1.short ?? "") == .orderedAscending }
    }

    // MARK: App Store

    private struct Lookup: Decodable {
        struct App: Decodable { var bundleId: String?, version: String?, kind: String?, minimumOsVersion: String?, trackViewUrl: String? }
        var results: [App]
    }
    func appStore(_ apps: [InstalledApp], country: String = Locale.current.region?.identifier ?? "US") async -> UpdateResult {
        var out = UpdateResult()
        for start in stride(from: 0, to: apps.count, by: 40) {
            let batch = Array(apps[start..<min(start + 40, apps.count)])
            var c = URLComponents(string: "https://itunes.apple.com/lookup")!
            c.queryItems = [.init(name: "bundleId", value: batch.compactMap(\.bundleID).joined(separator: ",")), .init(name: "entity", value: "macSoftware"),
                            .init(name: "country", value: country)]
            guard let u = c.url, let d = try? await env.fetch(u), let answer = try? JSONDecoder().decode(Lookup.self, from: d) else {
                if !Task.isCancelled { out.failed += batch.map(\.name) }
                continue
            }
            for a in batch {
                let hits = answer.results.filter { $0.bundleId?.lowercased() == a.bundleID?.lowercased() }
                guard let hit = hits.first(where: { $0.kind == "mac-software" }) ?? hits.first, let v = hit.version, let have = a.version else { out.unknownCount += 1; continue }
                guard Version.isNewer(v, than: have) else { continue }
                guard hit.kind == "mac-software" else { out.unclear.append(a.name); continue }
                if let m = hit.minimumOsVersion, Version.isNewer(m, than: system) { continue }
                var page = hit.trackViewUrl.flatMap(URLComponents.init(string:))
                page?.scheme = "macappstore"
                out.found.append(.init(update: AppUpdate(app: a, newVersion: v, releaseNotes: hit.trackViewUrl.flatMap(URL.init(string:)), downloadURL: page?.url), origin: .appStore))
            }
        }
        return out
    }

    // MARK: Homebrew

    static func brewEnvironment(_ env: AppsEnvironment) -> [String: String] {
        let bin = env.brew?.deletingLastPathComponent().path ?? "/opt/homebrew/bin"
        return ["HOME": env.home.path, "PATH": "\(bin):/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_AUTO_UPDATE": "1",
                "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_COLOR": "1"]
    }
    func homebrew(_ apps: [InstalledApp], casks: [String: String]) async -> UpdateResult {
        struct Outdated: Decodable { struct Cask: Decodable { var name: String, current_version: String }; var casks: [Cask] }
        guard let brew = env.brew,
              let r = await Command.run(brew, ["outdated", "--cask", "--greedy", "--json=v2"], environment: Self.brewEnvironment(env), timeout: 40), !r.timedOut,
              // Some versions exit with 1 when something is outdated, so the output decides.
              let d = try? JSONDecoder().decode(Outdated.self, from: r.output) else { return UpdateResult(failed: Task.isCancelled ? [] : apps.map(\.name)) }
        var out = UpdateResult()
        for a in apps {
            guard let token = casks[a.url.lastPathComponent.lowercased()], let c = d.casks.first(where: { $0.name == token }), let have = a.version else { continue }
            // Homebrew adds build details after a comma. Apps can also update themselves, so the app's own version decides.
            let v = String(c.current_version.split(separator: ",").first ?? "")
            guard !v.isEmpty, v != "latest", Version.isNewer(v, than: have) else { continue }
            out.found.append(.init(update: AppUpdate(app: a, newVersion: v, releaseNotes: nil, downloadURL: URL(string: "https://formulae.brew.sh/cask/")?.appending(path: token)), origin: .homebrew(token)))
        }
        return out
    }
}

extension UpdateResult {
    mutating func merge(_ o: UpdateResult) {
        found += o.found; failed += o.failed; unclear += o.unclear; unknownCount += o.unknownCount
    }
}
