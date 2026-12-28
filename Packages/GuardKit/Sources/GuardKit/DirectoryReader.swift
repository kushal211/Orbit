import Foundation

/// One directory entry read with getattrlistbulk. `name` points into the read buffer and is only valid in the callback.
struct RawEntry {
    enum Kind { case directory, file, other }
    let name: UnsafeBufferPointer<UInt8>
    let kind: Kind
    let inode: UInt64
    let linkCount: UInt32
    /// Allocated bytes; zero for items that only exist in iCloud.
    let bytes: Int64
    let isDataless: Bool
    /// Another disk is mounted here, or would be mounted by opening it.
    let isMountPoint: Bool
}

/// Reads whole folders in few system calls. One instance per thread.
final class DirectoryReader {
    private static let capacity = 256 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
    deinit { buffer.deallocate() }

    static let datalessFlag: UInt32 = 0x4000_0000

    /// Reading a folder must never make iCloud download something.
    static func disableMaterialization() {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    /// Opens a folder without following a final link. Handles paths longer than PATH_MAX in steps.
    static func open(_ path: [UInt8]) -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        func direct(_ base: Int32, _ bytes: ArraySlice<UInt8>) -> Int32 {
            var c = bytes.map { CChar(bitPattern: $0) }; c.append(0)
            return openat(base, c, flags)
        }
        if path.count < Int(PATH_MAX) - 1 { return direct(AT_FDCWD, path[...]) }
        var base = AT_FDCWD, start = 0
        while start < path.count {
            var end = min(start + 900, path.count)
            if end < path.count {
                guard let slash = path[start..<end].lastIndex(of: 0x2F), slash > start else { errno = ENAMETOOLONG; if base >= 0 { close(base) }; return -1 }
                end = slash
            }
            let next = direct(base, path[start..<end])
            let saved = errno
            if base >= 0 { close(base) }
            guard next >= 0 else { errno = saved; return -1 }
            base = next; start = end
            while start < path.count, path[start] == 0x2F { start += 1 }
        }
        return base
    }

    /// Calls `body` for every entry. Returns 0, or the errno that stopped the listing.
    func read(_ fd: Int32, _ body: (RawEntry) -> Void) -> Int32 {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        let returned = UInt32(bitPattern: Int32(bitPattern: 0x8000_0000)), name: UInt32 = 0x1, type: UInt32 = 0x8
        let flags: UInt32 = 0x0004_0000, fileID: UInt32 = 0x0200_0000, error: UInt32 = 0x2000_0000
        let links: UInt32 = 0x1, alloc: UInt32 = 0x4, mountStatus: UInt32 = 0x4
        list.commonattr = returned | name | error | type | flags | fileID
        list.dirattr = mountStatus
        list.fileattr = links | alloc
        while true {
            let count = getattrlistbulk(fd, &list, buffer, Self.capacity, 0)
            if count == 0 { return 0 }
            if count < 0 { if errno == EINTR { continue }; return errno }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                var p = entry + 4
                let common = p.loadUnaligned(as: UInt32.self)
                let directory = (p + 8).loadUnaligned(as: UInt32.self)
                let file = (p + 12).loadUnaligned(as: UInt32.self)
                p += 20
                var failed = false
                if common & error != 0 { failed = p.loadUnaligned(as: UInt32.self) != 0; p += 4 }
                var nameBytes = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                if common & name != 0 {
                    let offset = Int(p.loadUnaligned(as: Int32.self)), size = Int((p + 4).loadUnaligned(as: UInt32.self))
                    nameBytes = UnsafeBufferPointer(start: (p + offset).assumingMemoryBound(to: UInt8.self), count: max(0, size - 1))
                    p += 8
                }
                var kind = RawEntry.Kind.other
                if common & type != 0 {
                    let t = p.loadUnaligned(as: UInt32.self); p += 4
                    kind = t == 2 ? .directory : t == 1 ? .file : .other   // VDIR, VREG
                }
                var fl: UInt32 = 0
                if common & flags != 0 { fl = p.loadUnaligned(as: UInt32.self); p += 4 }
                var inode: UInt64 = 0
                if common & fileID != 0 { inode = p.loadUnaligned(as: UInt64.self); p += 8 }
                var mount: UInt32 = 0
                if directory & mountStatus != 0 { mount = p.loadUnaligned(as: UInt32.self); p += 4 }
                var nlink: UInt32 = 1, size: Int64 = 0
                if file & links != 0 { nlink = p.loadUnaligned(as: UInt32.self); p += 4 }
                if file & alloc != 0 { size = p.loadUnaligned(as: Int64.self) }
                let dataless = fl & Self.datalessFlag != 0
                if !nameBytes.isEmpty {
                    body(RawEntry(name: nameBytes, kind: kind, inode: inode, linkCount: nlink, bytes: failed || dataless ? 0 : max(0, size), isDataless: dataless, isMountPoint: mount != 0))
                }
                entry += length
            }
        }
    }
}
