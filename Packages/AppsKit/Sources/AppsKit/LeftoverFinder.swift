import Foundation
import OrbitCore

/// Finds data whose app is no longer installed anywhere. When in doubt it leaves things unticked or out.
struct LeftoverFinder: Sendable {
    let installed: [AppFacts]
    let snapshot: LibrarySnapshot
    let env: AppsEnvironment
    let policy: RemovalPolicy
    var now = Date()

    private struct Candidate { var id: String, title: String, urls: [URL] = [], places = Set<LibrarySnapshot.Place>(), hasShared = false, onlyGroups = true }

    func find() async -> [ScanItem] {
        var byID: [String: Candidate] = [:]
        func add(_ raw: String, _ url: URL, place: LibrarySnapshot.Place?, shared: Bool, isGroup: Bool = false) {
            let id = raw.lowercased()
            guard BundleID.isReverseDNS(id), !BundleID.isApple(id), !BundleID.isGeneric(id), !id.hasPrefix("com.kushal.orbit.") else { return }
            var c = byID[id] ?? Candidate(id: id, title: raw.split(separator: ".").last.map(String.init) ?? raw)
            c.urls.append(url); c.hasShared = c.hasShared || shared; c.onlyGroups = c.onlyGroups && isGroup
            if let place, !isGroup { c.places.insert(place) }
            byID[id] = c
        }
        for e in snapshot.entries {
            if let split = BundleID.splitTeam(e.key) {
                guard !installed.contains(where: { $0.team == split.team || $0.groups.contains(e.key.lowercased()) }) else { continue }
                add(BundleID.withoutGroup(split.rest), e.url, place: e.place, shared: e.isShared, isGroup: true)
            } else if e.key.lowercased().hasPrefix("group.") || e.place == .groupContainers {
                guard !installed.contains(where: { $0.groups.contains(e.key.lowercased()) }) else { continue }
                add(BundleID.withoutGroup(e.key), e.url, place: e.place, shared: e.isShared, isGroup: true)
            } else { add(e.key, e.url, place: e.place, shared: e.isShared) }
        }
        var active = Set<String>()
        for j in snapshot.jobs {
            guard let l = j.label?.lowercased() else { continue }
            // A job whose program still exists, or is unknown, means the software is still there.
            if let p = j.programs.first, !Paths.exists(p) { add(j.label ?? l, j.url, place: nil, shared: Paths.isInside(j.url.path, env.library.path)) }
            else { active.insert(l); active.formUnion(j.owners) }
        }
        for h in snapshot.helpers { active.insert(h.lastPathComponent.lowercased()) }
        let packages = Set(snapshot.receipts.map { $0.deletingPathExtension().lastPathComponent.lowercased() })

        // "com.a.app.helper" is listed together with "com.a.app".
        var merged: [String: Candidate] = [:]
        for id in byID.keys.sorted(by: { ($0.count, $0) < ($1.count, $1) }) {
            guard let c = byID[id] else { continue }
            if let parent = merged.keys.filter({ BundleID.isChild(id, of: $0) }).min(by: { $0.count < $1.count }), var p = merged[parent] {
                p.urls += c.urls; p.places.formUnion(c.places); p.hasShared = p.hasShared || c.hasShared; p.onlyGroups = p.onlyGroups && c.onlyGroups
                merged[parent] = p
            } else { merged[id] = c }
        }

        // Every identifier in a family is checked, so one living helper keeps the whole family off the list.
        let alive = Set(installed.flatMap(\.allIDs)).union(env.indexedIDs()).union(active)
        let aliveVendors = Set(installed.compactMap { $0.id.flatMap(BundleID.vendorPrefix) }).union(alive.compactMap(BundleID.vendorPrefix))
        func related(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + ".") || b.hasPrefix(a + ".") }
        var names: [String: [String]] = [:]
        for (id, c) in merged { names[id] = byID.keys.filter { $0 == c.id || BundleID.isChild($0, of: c.id) } }

        var out: [ScanItem] = []
        for c in merged.values.sorted(by: { $0.id < $1.id }) {
            if Task.isCancelled { return [] }
            let family = names[c.id] ?? [c.id]
            guard !family.contains(where: { f in alive.contains { related(f, $0) } }) else { continue }
            guard !family.contains(where: isRegistered) else { continue }

            var doubt: String?
            if let v = BundleID.vendorPrefix(c.id), aliveVendors.contains(v) {
                // "com.vendor.shared" is in use as long as any app of that vendor is.
                if AppInventory.vagueNames.contains(c.title.lowercased()) { continue }
                let names = installed.filter { $0.id.flatMap(BundleID.vendorPrefix) == v }.map(\.app.name).sorted()
                doubt = names.isEmpty ? "Other software from the same developer is still installed." : "From the same developer as \(names.prefix(3).joined(separator: ", ")), which is still installed."
            } else if packages.contains(where: { related($0, c.id) }) { doubt = "Installed by a package that may still be in use." }
            else if c.hasShared { doubt = "In the shared Library folder, so other software may use it." }
            else if c.onlyGroups { doubt = "Only a shared container was found, so the app is not known for certain." }
            else if c.places.count < 2 || !c.places.contains(where: \.provesApp) { doubt = "It is not certain that this came from an app." }
            else if c.urls.contains(where: { (Paths.modified($0.path) ?? now) > now.addingTimeInterval(-14 * 86400) }) { doubt = "Changed in the last two weeks, so something may still use it." }

            // Even the clear cases start unticked: an app on a disconnected disk can look deleted.
            let note = doubt ?? "No installed app uses this. Check first if you keep apps on a disk that is not connected.", policy = policy, env = env
            let paths = await parallelMap(c.urls, limit: 4) { u -> PathEntry in
                let bytes = ConnectedFinder.size(u, env: env)
                let n: String = [note, bytes == nil ? ConnectedFinder.noSize(u, env: env) : nil].compactMap { $0 }.joined(separator: " ")
                return ConnectedFinder.entry(u, bytes: bytes, selected: false, removable: true, note: n, policy: policy)
            }.filter { $0.identity != nil && $0.isRemovable }
            guard !paths.isEmpty else { continue }
            out.append(ScanItem(id: "leftover:" + c.id, title: AppInventory.vagueNames.contains(c.title.lowercased()) ? c.id : c.title, subtitle: c.id, symbol: "shippingbox", paths: paths.sorted { $0.url.path < $1.url.path }))
        }
        return out.sorted { $0.totalBytes > $1.totalBytes }
    }

    /// Launch Services check for the identifier and the shorter ones above it.
    private func isRegistered(_ id: String) -> Bool {
        var parts = id.split(separator: ".").map(String.init)
        while parts.count >= 3 {
            for u in env.locate(parts.joined(separator: ".")) {
                // An app on a disk that is not connected still counts as installed.
                if !Paths.isInTrash(u.path), Paths.exists(u.path) || u.path.hasPrefix("/Volumes/") { return true }
            }
            parts.removeLast()
        }
        return false
    }
}
