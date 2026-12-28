import Foundation

/// A compact record of every folder below a root. Files are not stored one by one: their sizes are summed into
/// the folder and they are listed again from disk when the user opens it.
struct FolderTree {
    struct Flags: OptionSet {
        let rawValue: UInt8
        static let unreadable = Flags(rawValue: 1), package = Flags(rawValue: 2), dataless = Flags(rawValue: 4)
        static let otherVolume = Flags(rawValue: 8), removed = Flags(rawValue: 16)
    }
    struct Node {
        var ownBytes: Int64 = 0
        var totalBytes: Int64 = 0
        var nameOffset: Int
        var parent: Int32
        var firstChild: Int32 = -1
        var nextSibling: Int32 = -1
        /// Files directly inside.
        var ownItems: Int32 = 0
        /// Everything inside, with a package counted as one item.
        var totalItems: Int32 = 0
        var nameLength: UInt16
        var flags: Flags = []
    }

    let rootPath: String
    var nodes: [Node] = []
    private(set) var names: [UInt8] = []
    /// For a file with several hard links, the one folder that its size was counted in.
    var linkOwner: [LinkKey: Int32] = [:]
    struct LinkKey: Hashable { let device: Int32, inode: UInt64 }

    init(rootPath: String) {
        self.rootPath = rootPath
        nodes.append(Node(nameOffset: 0, parent: -1, nameLength: 0))
    }

    mutating func append(parent: Int32, name: UnsafeBufferPointer<UInt8>, flags: Flags) -> Int32 {
        let i = Int32(nodes.count)
        var n = Node(nameOffset: names.count, parent: parent, nameLength: UInt16(clamping: name.count))
        n.flags = flags; n.nextSibling = nodes[Int(parent)].firstChild
        names.append(contentsOf: name)
        nodes.append(n)
        nodes[Int(parent)].firstChild = i
        return i
    }

    func nameBytes(_ i: Int32) -> ArraySlice<UInt8> {
        let n = nodes[Int(i)]
        return names[n.nameOffset..<n.nameOffset + Int(n.nameLength)]
    }
    func name(_ i: Int32) -> String { String(decoding: nameBytes(i), as: UTF8.self) }

    func pathBytes(_ i: Int32) -> [UInt8] {
        var chain: [Int32] = [], c = i
        while c > 0 { chain.append(c); c = nodes[Int(c)].parent }
        var out = Array(rootPath.utf8)
        for n in chain.reversed() { if out.last != 0x2F { out.append(0x2F) }; out.append(contentsOf: nameBytes(n)) }
        return out
    }

    func children(_ i: Int32) -> [Int32] {
        var out: [Int32] = [], c = nodes[Int(i)].firstChild
        while c >= 0 { if !nodes[Int(c)].flags.contains(.removed) { out.append(c) }; c = nodes[Int(c)].nextSibling }
        return out
    }

    /// Children always come after their parent, so one backward pass sums the tree.
    mutating func sumUp() {
        for i in nodes.indices { nodes[i].totalBytes = nodes[i].ownBytes; nodes[i].totalItems = nodes[i].ownItems }
        for i in nodes.indices.reversed() where i > 0 && !nodes[i].flags.contains(.removed) {
            let p = Int(nodes[i].parent)
            nodes[p].totalBytes += nodes[i].totalBytes
            let inside = nodes[i].flags.contains(.package) ? 0 : nodes[i].totalItems
            nodes[p].totalItems = Int32(clamping: Int64(nodes[p].totalItems) + Int64(inside) + 1)
        }
    }

    /// Path relative to the root, or nil when it is somewhere else.
    func relativeParts(_ path: String) -> [Substring]? {
        if path == rootPath { return [] }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return path.dropFirst(prefix.count).split(separator: "/")
    }

    func find(_ path: String) -> Int32? {
        guard let parts = relativeParts(path) else { return nil }
        var at: Int32 = 0
        for part in parts {
            let want = Array(part.utf8), options = children(at)
            // Exact bytes first; then canonical equality, because accents can be stored in two forms.
            guard let next = options.first(where: { nameBytes($0).elementsEqual(want) }) ?? options.first(where: { name($0) == part }) else { return nil }
            at = next
        }
        return at
    }

    mutating func addToAncestors(of i: Int32, bytes: Int64, items: Int) {
        var c = nodes[Int(i)].parent, countItems = !nodes[Int(i)].flags.contains(.package)
        while c >= 0 {
            nodes[Int(c)].totalBytes = max(0, nodes[Int(c)].totalBytes + bytes)
            if countItems { nodes[Int(c)].totalItems = Int32(clamping: max(0, Int64(nodes[Int(c)].totalItems) + Int64(items))) }
            if nodes[Int(c)].flags.contains(.package) { countItems = false }
            c = nodes[Int(c)].parent
        }
    }

    mutating func removeFolder(_ i: Int32) {
        guard i > 0, !nodes[Int(i)].flags.contains(.removed) else { return }
        let n = nodes[Int(i)], inside = n.flags.contains(.package) ? 0 : Int(n.totalItems)
        nodes[Int(i)].flags.insert(.removed)
        // The folder itself always counts as one item in its parent, also when it is a package.
        nodes[Int(i)].flags.remove(.package)
        addToAncestors(of: i, bytes: -n.totalBytes, items: -(inside + 1))
    }
}
