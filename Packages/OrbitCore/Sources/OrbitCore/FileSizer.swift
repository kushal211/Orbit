import Foundation

public enum FileSizer {
    /// Disk space used by a file or folder. Does not follow links or cross disks; counts hard links once. Cancellable.
    public static func allocatedBytes(of url: URL) -> Int64 {
        guard let c = strdup(url.path) else { return 0 }
        defer { free(c) }
        var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
        guard let f = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return 0 }
        defer { fts_close(f) }
        var total: Int64 = 0, links = Set<UInt64>(), n = 0
        while let e = fts_read(f) {
            n += 1
            if n % 512 == 0, Task.isCancelled { return total }
            switch Int32(e.pointee.fts_info) {
            case FTS_F, FTS_D, FTS_SL, FTS_DEFAULT:
                guard let s = e.pointee.fts_statp else { continue }
                if s.pointee.st_nlink > 1, Int32(e.pointee.fts_info) == FTS_F, !links.insert(UInt64(s.pointee.st_ino)).inserted { continue }
                total += Int64(s.pointee.st_blocks) * 512
            default: continue
            }
        }
        return total
    }
}

public enum ByteText {
    /// For example "12.4 GB", decimal units like Finder.
    public static func string(_ b: Int64) -> String { ByteCountFormatStyle(style: .file).format(b) }
}

public enum Permissions {
    /// The system-wide file: the one in the home folder does not exist on every macOS version.
    static let accessProbePath = "/Library/Application Support/com.apple.TCC/TCC.db"
    /// True when Full Disk Access is on. Reads a file that only it unlocks; changes nothing.
    public static var hasFullDiskAccess: Bool {
        let fd = open(accessProbePath, O_RDONLY); if fd >= 0 { close(fd); return true }
        return false
    }
    public static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!
}
