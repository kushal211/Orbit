import Foundation
import OrbitCore

/// Space Lens engine. Maps a folder or disk once, keeps a compact tree and answers drill-down requests from it.
///
/// Mapping a root that is already mapped returns at once. To measure it again, call `forget([root])` first.
public actor SpaceMapper: SpaceMapping {
    public enum MapError: LocalizedError, Equatable {
        case notAFolder(String), unreadable(String)
        public var errorDescription: String? {
            switch self {
            case .notAFolder(let p): "\(p) is not a folder on this Mac."
            case .unreadable(let p): "Orbit is not allowed to read \(p). Turn on Full Disk Access and try again."
            }
        }
    }

    private let policy: RemovalPolicy
    private let hasFullDiskAccess: @Sendable () -> Bool
    private var trees: [FolderTree] = []
    /// Each tree can use tens of megabytes, so only the most recent ones are kept.
    private static let maxTrees = 3

    /// Without Full Disk Access, macOS stops the scan with a permission question for every kind of private app data.
    /// Those folders are then marked unreadable instead, and the app can offer the Full Disk Access guide.
    public init(policy: RemovalPolicy = RemovalPolicy(), hasFullDiskAccess: @escaping @Sendable () -> Bool = { Permissions.hasFullDiskAccess }) {
        self.policy = policy; self.hasFullDiskAccess = hasFullDiskAccess
    }

    // MARK: Volumes

    public nonisolated func volumes() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                      .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.volumeIsBrowsable != false, let total = v.volumeTotalCapacity, total > 0 else { return nil }
            // The "important usage" figure includes purgeable space like Finder does; some file systems report 0.
            let important = v.volumeAvailableCapacityForImportantUsage ?? 0
            let free = important > 0 ? important : Int64(v.volumeAvailableCapacity ?? 0)
            return VolumeInfo(url: url, name: v.volumeName ?? url.lastPathComponent, totalBytes: Int64(total), freeBytes: free,
                              isInternal: v.volumeIsInternal ?? false, isEjectable: v.volumeIsEjectable == true || v.volumeIsRemovable == true)
        }.sorted { ($0.url.path == "/" ? 0 : 1, $0.name) < ($1.url.path == "/" ? 0 : 1, $1.name) }
    }

    // MARK: Mapping

    public func map(_ root: URL, progress: @escaping ProgressHandler) async throws {
        let path = Self.canonical(root)
        if trees.contains(where: { $0.find(path) != nil }) {
            progress(ScanProgress(fraction: 1, step: "Done", currentPath: Self.display(path), bytesFound: bytes(of: path) ?? 0))
            return
        }
        // For a whole disk the used space is known, so progress can be a real fraction.
        var expected: Int64?
        if let v = volumes().first(where: { Self.canonical($0.url) == path }) { expected = max(1, v.totalBytes - v.freeBytes) }
        let scan = DiskScan(rootPath: path, expectedBytes: expected, privateFolders: hasFullDiskAccess() ? [] : Self.privateFolders, progress: progress)
        let tree = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<FolderTree, Error>) in
                DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result { try scan.run() }) }
            }
        } onCancel: { scan.cancel() }
        try Task.checkCancellation()
        trees.removeAll { $0.rootPath == path || tree.relativeParts($0.rootPath) != nil }
        trees.append(tree)
        if trees.count > Self.maxTrees { trees.removeFirst() }
    }

    /// Total allocated bytes of a folder in a mapped root.
    public func bytes(of folder: URL) async -> Int64? { bytes(of: Self.canonical(folder)) }
    private func bytes(of path: String) -> Int64? {
        for t in trees { if let i = t.find(path) { return t.nodes[Int(i)].totalBytes } }
        return nil
    }

    public func children(of folder: URL) async -> [FolderNode] {
        let path = Self.canonical(folder)
        guard let t = trees.lastIndex(where: { $0.find(path) != nil }), let at = trees[t].find(path) else { return [] }
        let tree = trees[t], policy = policy
        // Listing a folder with very many files takes a moment, so it does not hold the actor or the caller's thread.
        return await Task.detached(priority: .userInitiated) { Self.list(tree, at, policy) }.value
    }

    private static func list(_ tree: FolderTree, _ at: Int32, _ policy: RemovalPolicy) -> [FolderNode] {
        let base = tree.pathBytes(at)
        let folder = String(decoding: base, as: UTF8.self)
        func url(_ name: String, _ isDirectory: Bool) -> URL { URL(fileURLWithPath: join(folder, name), isDirectory: isDirectory) }
        var nodes: [FolderNode] = tree.children(at).map { i in
            let n = tree.nodes[Int(i)], name = tree.name(i)
            var node = FolderNode(url: url(name, true), name: name, bytes: n.totalBytes, isDirectory: true,
                                  itemCount: n.flags.contains(.package) ? 1 : Int(n.totalItems), isUnreadable: n.flags.contains(.unreadable))
            if n.flags.contains(.otherVolume) { node.protectedReason = "This is another disk. Map it separately." }
            else if n.flags.contains(.dataless) { node.protectedReason = "This folder is only in iCloud and uses no space on this Mac." }
            return node
        }
        for f in filesOnDisk(tree, at, base) {
            let u = url(f.name, false)
            nodes.append(FolderNode(url: u, name: f.name, bytes: f.bytes, isDirectory: false, itemCount: 1,
                                    protectedReason: f.isDataless ? "This file is only in iCloud and uses no space on this Mac." : nil))
        }
        // The policy looks at the disk for each path, so check in parallel.
        var refusals = [RemovalRefusal?](repeating: nil, count: nodes.count)
        refusals.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            let nodes = nodes
            DispatchQueue.concurrentPerform(iterations: (nodes.count + 63) / 64) { chunk in
                for i in chunk * 64..<min(nodes.count, (chunk + 1) * 64) where nodes[i].protectedReason == nil {
                    do { try policy.check(nodes[i].url) } catch { out[i] = error as? RemovalRefusal ?? .protected }
                }
            }
        }
        var result: [FolderNode] = []
        for (i, var n) in nodes.enumerated() {
            if refusals[i] == .missing { continue }
            if let r = refusals[i] { n.protectedReason = r.message }
            result.append(n)
        }
        return result.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private struct ListedFile { let name: String, bytes: Int64, isDataless: Bool }

    private static func filesOnDisk(_ tree: FolderTree, _ at: Int32, _ path: [UInt8]) -> [ListedFile] {
        DirectoryReader.disableMaterialization()
        guard !tree.nodes[Int(at)].flags.contains(.dataless) else { return [] }
        let fd = DirectoryReader.open(path)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var s = stat(); fstat(fd, &s)
        var out: [ListedFile] = [], seen = Set<UInt64>()
        _ = DirectoryReader().read(fd) { e in
            guard e.kind != .directory else { return }
            var bytes = e.bytes
            if e.linkCount > 1 {
                // Counted in another folder, or already listed here: its space is shown only once.
                if let owner = tree.linkOwner[.init(device: s.st_dev, inode: e.inode)], owner != at { bytes = 0 }
                if !seen.insert(e.inode).inserted { bytes = 0 }
            }
            out.append(ListedFile(name: String(decoding: e.name, as: UTF8.self), bytes: bytes, isDataless: e.isDataless))
        }
        return out
    }

    // MARK: Forgetting

    /// Call after removing files. Passing a mapped root drops its map. Anything that still exists is kept, so a dry run changes nothing.
    public func forget(_ urls: [URL]) async {
        for url in urls {
            // The item is usually gone already, so resolve its folder and add the name.
            let path = Self.canonical(url)
            trees.removeAll { $0.rootPath == path }
            guard FileIdentity(path: path) == nil else { continue }
            for t in trees.indices {
                if let i = trees[t].find(path) { trees[t].removeFolder(i); continue }
                guard let parent = trees[t].find((path as NSString).deletingLastPathComponent) else { continue }
                let files = Self.filesOnDisk(trees[t], parent, trees[t].pathBytes(parent))
                let newBytes = files.reduce(Int64(0)) { $0 + $1.bytes }, old = trees[t].nodes[Int(parent)]
                let byteChange = newBytes - old.ownBytes, itemChange = files.count - Int(old.ownItems)
                trees[t].nodes[Int(parent)].ownBytes = newBytes
                trees[t].nodes[Int(parent)].ownItems = Int32(clamping: files.count)
                trees[t].nodes[Int(parent)].totalBytes += byteChange
                trees[t].nodes[Int(parent)].totalItems += Int32(clamping: itemChange)
                trees[t].addToAncestors(of: parent, bytes: byteChange, items: itemChange)
            }
        }
    }

    // MARK: Paths

    /// Folders that make macOS ask for permission when an app without Full Disk Access opens them.
    static let privateFolders: Set<String> = {
        let h = canonical(URL(fileURLWithPath: NSHomeDirectory()))
        return Set(["Library/Containers", "Library/Group Containers", "Library/Daemon Containers", "Library/Mobile Documents", "Library/CloudStorage", "Library/Calendars",
                    "Library/Reminders", "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB", "Library/Photos", "Library/HomeKit",
                    "Library/Application Support/MobileSync", "Library/Messages", "Library/Mail", "Library/Safari", "Pictures/Photos Library.photoslibrary",
                    "Music/Music", "Movies/TV"].map { h + "/" + $0 })
    }()

    static func join(_ folder: String, _ name: String) -> String { folder.hasSuffix("/") ? folder + name : folder + "/" + name }
    static func display(_ path: String) -> String {
        let h = NSHomeDirectory()
        return path == h ? "~" : path.hasPrefix(h + "/") ? "~" + path.dropFirst(h.count) : path
    }
    /// Resolves links in the folder part only, so a link itself is never followed.
    static func canonical(_ url: URL) -> String {
        let path = url.path
        if path == "/" { return path }
        var s = stat()
        if lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, let r = realpath(path, nil) { defer { free(r) }; return String(cString: r) }
        let parent = (path as NSString).deletingLastPathComponent
        guard let r = realpath(parent, nil) else { return path }
        defer { free(r) }
        return join(String(cString: r), (path as NSString).lastPathComponent)
    }
}

/// One mapping run. Worker threads share a stack of folders; the tree is guarded by a lock taken once per folder.
final class DiskScan: @unchecked Sendable {
    private let rootPath: String, expected: Int64?, privateFolders: Set<String>, progress: ProgressHandler
    private let lock = NSCondition()
    // Guarded by `lock`.
    private var tree: FolderTree
    private var stack: [(node: Int32, top: Int32, device: Int32)] = []
    private var active = 0, foldersDone = 0, workersLeft = 0
    /// What each worker is reading now.
    private var reading: [Int: Int32] = [:]
    private var cancelled = false
    private var bytesFound: Int64 = 0
    private var topBytes: [Int64] = [], topKeys: [String] = []
    private var lastReport = DispatchTime.now(), reporting = false
    // Fixed after start().
    private var devices = Set<Int32>()
    private var skipped = Set<String>()

    init(rootPath: String, expectedBytes: Int64?, privateFolders: Set<String> = [], progress: @escaping ProgressHandler) {
        self.rootPath = rootPath; expected = expectedBytes; self.privateFolders = privateFolders; self.progress = progress
        tree = FolderTree(rootPath: rootPath)
    }

    func cancel() { lock.lock(); cancelled = true; lock.broadcast(); lock.unlock() }

    func run() throws -> FolderTree {
        var s = stat()
        guard lstat(rootPath, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { throw SpaceMapper.MapError.notAFolder(rootPath) }
        devices = [s.st_dev]
        if rootPath == "/" {
            // The startup disk is a read-only system volume joined to a data volume through firmlinks. Walk both,
            // but enter each firmlinked folder only once, through its normal path.
            var d = stat()
            if lstat("/System/Volumes/Data", &d) == 0 { devices.insert(d.st_dev) }
            let table = (try? String(contentsOfFile: "/usr/share/firmlinks", encoding: .utf8)) ?? ""
            for line in table.split(separator: "\n") {
                if let target = line.split(separator: "\t").last { skipped.insert("/System/Volumes/Data/" + target) }
            }
        }
        progress(ScanProgress(fraction: expected == nil ? nil : 0, step: "Measuring folders", currentPath: SpaceMapper.display(rootPath)))
        stack = [(0, -1, s.st_dev)]
        let workers = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
        workersLeft = workers
        for id in 0..<workers {
            let t = Thread { self.work(id) }
            t.qualityOfService = .userInitiated; t.stackSize = 1 << 20
            t.start()
        }
        // Opening a folder can block for a long time, for example while macOS asks for permission or a disk wakes up.
        // Say so, and let a cancelled scan return at once: a blocked worker ends by itself later.
        lock.lock()
        var doneBefore = -1
        while workersLeft > 0, !cancelled {
            if lock.wait(until: Date(timeIntervalSinceNow: 1.5)) { continue }
            if foldersDone == doneBefore, let node = reading.values.first {
                let p = ScanProgress(fraction: expected.map { min(0.98, Double(bytesFound) / Double($0)) }, step: "Waiting for macOS to open a folder",
                                     currentPath: SpaceMapper.display(String(decoding: tree.pathBytes(node), as: UTF8.self)), bytesFound: bytesFound, groupBytes: groupBytes())
                lock.unlock(); progress(p); lock.lock()
            }
            doneBefore = foldersDone
        }
        let stopped = cancelled
        if stopped { lock.unlock(); throw CancellationError() }
        lock.unlock()
        if tree.nodes[0].flags.contains(.unreadable) { throw SpaceMapper.MapError.unreadable(SpaceMapper.display(rootPath)) }
        tree.sumUp()
        progress(ScanProgress(fraction: 1, step: "Done", currentPath: SpaceMapper.display(rootPath), bytesFound: bytesFound, groupBytes: groupBytes()))
        return tree
    }

    private struct Folder { let start: Int, length: Int, flags: FolderTree.Flags }

    private func work(_ id: Int) {
        DirectoryReader.disableMaterialization()
        let reader = DirectoryReader()
        var names: [UInt8] = [], folders: [Folder] = [], links: [(UInt64, Int64)] = [], rootFiles: [(String, Int64)] = []
        lock.lock()
        while true {
            while stack.isEmpty, active > 0, !cancelled { lock.wait() }
            guard !cancelled, let job = stack.popLast() else { workersLeft -= 1; lock.broadcast(); lock.unlock(); return }
            active += 1; reading[id] = job.node
            let path = tree.pathBytes(job.node)
            lock.unlock()

            names.removeAll(keepingCapacity: true); folders.removeAll(keepingCapacity: true)
            links.removeAll(keepingCapacity: true); rootFiles.removeAll(keepingCapacity: true)
            var own: Int64 = 0, items: Int32 = 0, flags: FolderTree.Flags = [], device = job.device
            let isRoot = job.node == 0
            if !skipped.isEmpty, skipped.contains(String(decoding: path, as: UTF8.self)) {
                flags = .removed
            } else if !isRoot, !privateFolders.isEmpty, privateFolders.contains(String(decoding: path, as: UTF8.self)) {
                flags = .unreadable
            } else {
                let fd = DirectoryReader.open(path)
                if fd < 0 {
                    if errno == EACCES || errno == EPERM { flags.insert(.unreadable) }
                    else if errno == ENOENT || errno == ENOTDIR { flags.insert(.removed) }
                    else if errno == EDEADLK { flags.insert(.dataless) }
                    else { flags.insert(.unreadable) }
                } else {
                    var s = stat()
                    if fstat(fd, &s) == 0, !devices.contains(s.st_dev) { flags.insert(.otherVolume) }
                    else {
                        device = s.st_dev
                        let err = reader.read(fd) { e in
                            if e.kind == .directory {
                                var f: FolderTree.Flags = e.isDataless ? .dataless : []
                                if Self.isPackage(e.name) { f.insert(.package) }
                                // Decided without opening it: that could wake a disk or wait for a network mount.
                                if e.isMountPoint, !entersDataVolume(from: path, e.name) { f.insert(.otherVolume) }
                                folders.append(Folder(start: names.count, length: e.name.count, flags: f))
                                names.append(contentsOf: e.name)
                            } else {
                                items += 1
                                if e.linkCount > 1 { links.append((e.inode, e.bytes)) } else { own += e.bytes }
                                if isRoot, e.bytes > 0 { rootFiles.append((String(decoding: e.name, as: UTF8.self), e.bytes)) }
                            }
                        }
                        if err != 0 { flags.insert(.unreadable) }
                    }
                    close(fd)
                }
            }

            lock.lock()
            for (inode, bytes) in links where tree.linkOwner.updateIfAbsent(.init(device: device, inode: inode), job.node) { own += bytes }
            tree.nodes[Int(job.node)].ownBytes = own
            tree.nodes[Int(job.node)].ownItems = items
            tree.nodes[Int(job.node)].flags.formUnion(flags)
            bytesFound += own
            if isRoot {
                // Files directly in the root are shown on their own; only the largest matter for the ring.
                for f in rootFiles.sorted(by: { $0.1 > $1.1 }).prefix(500) { topKeys.append(SpaceMapper.join(rootPath, f.0)); topBytes.append(f.1) }
            } else { topBytes[Int(job.top)] += own }
            names.withUnsafeBufferPointer { all in
                for f in folders {
                    let name = UnsafeBufferPointer(rebasing: all[f.start..<f.start + f.length])
                    let i = tree.append(parent: job.node, name: name, flags: f.flags)
                    var top = job.top
                    if isRoot { top = Int32(topKeys.count); topKeys.append(SpaceMapper.join(rootPath, String(decoding: name, as: UTF8.self))); topBytes.append(0) }
                    if f.flags.isDisjoint(with: [.dataless, .otherVolume]) { stack.append((i, top, device)) }
                }
            }
            active -= 1; foldersDone += 1; reading[id] = nil
            if stack.isEmpty ? active == 0 : folders.count > 0 { lock.broadcast() }

            let now = DispatchTime.now()
            if !reporting, !cancelled, now.uptimeNanoseconds - lastReport.uptimeNanoseconds > 80_000_000 {
                reporting = true; lastReport = now
                // Hard to know the exact end in advance, so the fraction stops short of 1 until the scan is done.
                let fraction = expected.map { min(0.98, Double(bytesFound) / Double($0)) }
                let p = ScanProgress(fraction: fraction, step: "Measuring folders", currentPath: SpaceMapper.display(String(decoding: path, as: UTF8.self)),
                                     bytesFound: bytesFound, groupBytes: groupBytes())
                lock.unlock()
                progress(p)
                lock.lock()
                reporting = false
            }
        }
    }

    /// The data volume belongs to the startup disk although it is mounted separately.
    private func entersDataVolume(from path: [UInt8], _ name: UnsafeBufferPointer<UInt8>) -> Bool {
        rootPath == "/" && path.elementsEqual("/System/Volumes".utf8) && name.elementsEqual("Data".utf8)
    }

    private func groupBytes() -> [String: Int64] {
        var out: [String: Int64] = [:]
        for (k, b) in zip(topKeys, topBytes) where b > 0 { out[k] = b }
        return out
    }

    private static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "band", "xcodeproj",
        "xcworkspace", "xcarchive", "playground", "pages", "numbers", "key", "rtfd", "plugin", "kext", "appex", "xpc", "prefpane", "qlgenerator", "saver",
        "component", "vst", "vst3", "pkg", "mpkg", "sparsebundle", "dsym", "docset", "scptd", "workflow", "sketch", "download", "utm", "pvm", "vmwarevm",
    ]
    /// By extension only: asking Launch Services about every folder would be far too slow.
    static func isPackage(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let dot = name.lastIndex(of: 0x2E), dot > 0, name.count - dot <= 15 else { return false }
        return packageExtensions.contains(String(decoding: name[(dot + 1)...], as: UTF8.self).lowercased())
    }
}

private extension Dictionary {
    mutating func updateIfAbsent(_ key: Key, _ value: Value) -> Bool {
        if self[key] != nil { return false }
        self[key] = value; return true
    }
}
