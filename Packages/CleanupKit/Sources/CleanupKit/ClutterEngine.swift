import OrbitCore
import CoreServices
import Foundation

/// Finds exact duplicates, similar photos, and large or old files in the personal folders.
public struct ClutterEngine: SectionEngine {
    struct Limits: Sendable {
        var duplicateSize: Int64 = 16_384, largeSize: Int64 = 200_000_000, oldSize: Int64 = 25_000_000, oldAge: TimeInterval = 365 * 86_400
        var photos = 6_000, photoSize: Int64 = 30_000, largeItems = 500
    }
    public let section = SectionID.clutter
    private let policy: RemovalPolicy, home: URL, limits: Limits

    public init(policy: RemovalPolicy = RemovalPolicy(), home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(policy: policy, home: home, limits: Limits())
    }
    init(policy: RemovalPolicy, home: URL, limits: Limits) { self.policy = policy; self.home = home.standardizedFileURL; self.limits = limits }

    static let duplicates = "duplicates", similar = "similar-photos", large = "large-old"

    public func scan(progress: @escaping ProgressHandler) async throws -> ScanReport {
        let meter = ProgressMeter(progress)
        let walk = try FileWalker.walk(FileWalker.personalFolders(home: home)) { u, n in meter.report("Finding files", fraction: nil, path: u) }
        var notices: [String] = []
        func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
        if walk.unreadable > 0 { notices.append("\(count(walk.unreadable, "folder", "folders")) could not be read.") }
        if walk.cloudOnly > 0 { notices.append("\(count(walk.cloudOnly, "item that is", "items that are")) only in iCloud or another online drive were skipped.") }
        if walk.projects > 0 { notices.append("Duplicates inside \(count(walk.projects, "code project", "code projects")) are not listed, because projects need their own copies.") }

        // Exact duplicates
        let sets = try await DuplicateFinder.find(walk.files, minimumSize: limits.duplicateSize, meter: meter, from: 0.1, to: 0.6)
        var taken = Set<URL>(), items: [ScanItem] = []
        for s in sets {
            let files = DuplicateFinder.order(s.files, home: home, policy: policy)
            taken.formUnion(files.map(\.url))
            let entries = files.enumerated().map { n, f -> PathEntry in
                if n == 0 { return PathEntry(url: f.url, bytes: f.allocated, isSelected: false, isRemovable: false, note: "Kept. One copy always stays.") }
                let ok = policy.allows(f.url)
                let spare = ok && DuplicateFinder.isSpare(f.url, keeper: files[0].url, home: home)
                return PathEntry(url: f.url, bytes: f.allocated, isSelected: spare, isRemovable: ok,
                                 note: !ok ? "This location is protected." : spare ? nil : "Its folder may need its own copy, so check before you tick it.")
            }
            guard entries.contains(where: \.isRemovable) else { continue }
            let item = ScanItem(id: "duplicate:\(s.size):\(s.digest)", title: files[0].url.lastPathComponent, subtitle: "\(files.count) identical copies", iconURL: files[0].url, symbol: "doc.on.doc", paths: entries)
            meter.report("Duplicates", fraction: 0.6, group: Self.duplicates, adding: item.selectedBytes)
            items.append(item)
        }
        var groups = [ScanGroup(id: Self.duplicates, title: "Duplicates", subtitle: "Files with exactly the same content. One copy always stays. Copies made in Finder can share space, so less may be freed than shown.", symbol: "doc.on.doc", items: items)]

        // Similar photos
        let places = ["Pictures", "Downloads", "Desktop"].map { home.sub($0).path + "/" }
        var photos = walk.files.filter { f in
            f.size >= limits.photoSize && !f.isInProject && f.links == 1 && !taken.contains(f.url) && SimilarPhotos.isPhoto(f.url) && places.contains { f.url.path.hasPrefix($0) } && policy.allows(f.url)
        }.sorted { $0.modified > $1.modified }
        if photos.count > limits.photos { photos = Array(photos.prefix(limits.photos)); notices.append("Only the newest \(limits.photos) photos were compared.") }
        let photoCount = Double(max(1, photos.count))
        let prints = try await parallelMap(photos) { n, f -> PhotoPrint? in
            meter.report("Similar photos", fraction: 0.6 + 0.35 * Double(n) / photoCount, path: f.url)
            return SimilarPhotos.read(f)
        }.compactMap { $0 }
        if prints.isEmpty, photos.count > 20 { notices.append("Photos could not be compared on this Mac.") }
        items = try SimilarPhotos.group(prints).map { set in
            taken.formUnion(set.map(\.file.url))
            let entries = set.enumerated().map { n, p in
                PathEntry(url: p.file.url, bytes: p.file.allocated, isSelected: false, isRemovable: n > 0, note: n == 0 ? "Kept. Highest resolution, \(p.width) x \(p.height)." : "\(p.width) x \(p.height)")
            }
            let item = ScanItem(id: "similar:" + set[0].file.url.path, title: set[0].file.url.lastPathComponent, subtitle: "\(set.count) similar photos", iconURL: set[0].file.url, symbol: "photo.on.rectangle", paths: entries)
            meter.report("Similar photos", fraction: 0.95, group: Self.similar, adding: item.totalBytes)
            return item
        }
        groups.append(ScanGroup(id: Self.similar, title: "Similar photos", subtitle: "Compare each set before you choose", symbol: "photo.on.rectangle", items: items))

        // Large and old files. Files listed above are left out, so the kept copy cannot be removed from here.
        let now = Date()
        var big: [ScanItem] = []
        for f in walk.files where f.allocated >= min(limits.largeSize, limits.oldSize) && !taken.contains(f.url) && policy.allows(f.url) {
            try Task.checkCancellation()
            meter.report("Large and old files", fraction: 0.95, path: f.url)
            let used = Self.lastUsed(f), isOld = now.timeIntervalSince(used) > limits.oldAge
            guard f.allocated >= limits.largeSize || isOld else { continue }
            let entry = PathEntry(url: f.url, bytes: f.allocated, isSelected: false, note: f.isInProject ? "Part of a code project." : f.links > 1 ? "This file has other names, so removing it may free no space." : nil)
            big.append(ScanItem(id: "file:" + f.url.path, title: f.url.lastPathComponent, subtitle: "Last used \(Ages.text(since: used, now: now))", iconURL: f.url, symbol: "doc", paths: [entry], lastUsed: used))
            meter.report("Large and old files", fraction: 0.95, group: Self.large, adding: f.allocated)
        }
        big.sort { $0.totalBytes > $1.totalBytes }
        if big.count > limits.largeItems { notices.append("The \(limits.largeItems) largest of \(big.count) large or old files are shown."); big = Array(big.prefix(limits.largeItems)) }
        groups.append(ScanGroup(id: Self.large, title: "Large and old files", subtitle: "Big files, and files you have not used for a year", symbol: "archivebox", items: big))

        try Task.checkCancellation()
        for i in groups.indices { groups[i].items.sort { $0.totalBytes > $1.totalBytes } }
        meter.report("Done", fraction: 1, force: true)
        return ScanReport(section: .clutter, groups: groups.filter { !$0.items.isEmpty }, notices: notices)
    }

    /// The latest sign of use: opened (as Spotlight records it), added or changed.
    static func lastUsed(_ f: FileRecord) -> Date {
        let opened = MDItemCreateWithURL(nil, f.url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
        // The access time also changes when backup or search tools read a file, so it is only used without a better record.
        return max(opened ?? f.accessed, f.modified, f.created)
    }

    // MARK: Actions

    public func perform(_ items: [ScanItem], remover: SafeRemover, progress: @escaping ProgressHandler) async -> ActionOutcome {
        var out = ActionOutcome(wasDryRun: await remover.trash([]).wasDryRun)
        let chosen = Set(items.filter { $0.protectedReason == nil && $0.action == .trashPaths }.flatMap(\.paths).filter { $0.isSelected && $0.isRemovable }.map { $0.url.path.lowercased() })
        let work = items.filter { $0.selection != .none }
        for (n, item) in work.enumerated() {
            if Task.isCancelled { out.failures.append(ActionFailure(name: "Remaining items", reason: "Stopped before they were removed.")); break }
            let base = Double(n) / Double(work.count), done = out.bytes
            var ready = item
            if item.id.hasPrefix("duplicate:") || item.id.hasPrefix("similar:") {
                progress(ScanProgress(fraction: base, step: "Checking the copy that stays", currentPath: item.paths.first?.displayPath, bytesFound: done))
                let checked = Self.verify(item, chosen: chosen)
                out.failures += checked.failures
                guard let safe = checked.item else { continue }
                ready = safe
            }
            out.merge(await remover.trash([ready]) { p in
                progress(ScanProgress(fraction: base + (p.fraction ?? 0) / Double(work.count), step: "Moving to Trash", currentPath: p.currentPath, bytesFound: done + p.bytesFound))
            })
        }
        progress(ScanProgress(fraction: 1, step: "Done", bytesFound: out.bytes))
        return out
    }

    /// Checks right before removal that a file which stays still exists, and for duplicates that its content is still the same.
    static func verify(_ item: ScanItem, chosen: Set<String>) -> (item: ScanItem?, failures: [ActionFailure]) {
        func willGo(_ e: PathEntry) -> Bool {
            var p = e.url.path.lowercased()
            while p.count > 1 { if chosen.contains(p) { return true }; p = (p as NSString).deletingLastPathComponent }
            return false
        }
        /// Same file as at scan time, readable and stored on this Mac.
        func isIntact(_ e: PathEntry) -> Bool {
            guard let id = e.identity, id == FileIdentity(path: e.url.path), let s = FS.info(e.url.path) else { return false }
            return FS.isFile(s) && !FS.isDataless(s) && s.st_size > 0
        }
        var matches = isIntact
        if item.id.hasPrefix("duplicate:") {
            let parts = item.id.split(separator: ":")
            guard parts.count == 3, let size = Int64(parts[1]) else { return (nil, [ActionFailure(name: item.title, reason: "Scan again to review it.")]) }
            matches = { e in isIntact(e) && FileHash.full(e.url.path, size: size) == String(parts[2]) }
        }
        let staying = item.paths.filter { !($0.isSelected && $0.isRemovable) && !willGo($0) }
        guard let keeper = staying.first(where: matches), let kept = keeper.identity else {
            return (nil, [ActionFailure(name: item.title, reason: "The copy that should stay is missing, changed or also selected, so nothing was removed. Scan again to review it.")])
        }
        var safe = item, failures: [ActionFailure] = []
        for i in safe.paths.indices where safe.paths[i].isSelected {
            // Two names for one file are not two copies.
            if safe.paths[i].identity == kept || !matches(safe.paths[i]) {
                failures.append(ActionFailure(name: safe.paths[i].displayPath, reason: "It changed after the scan. Scan again to review it."))
                safe.paths[i].isSelected = false
            }
        }
        return (safe.selection == .none ? nil : safe, failures)
    }
}
