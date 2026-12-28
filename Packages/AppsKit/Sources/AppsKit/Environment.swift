import AppKit
import OrbitCore
import CoreServices

/// Every place and system service the engine touches, so tests can point it at a temporary folder.
public struct AppsEnvironment: Sendable {
    /// Folders with removable apps, searched with their subfolders.
    public var applicationFolders: [URL]
    /// Folders with apps that belong to macOS.
    public var protectedFolders: [URL]
    public var home: URL
    /// The shared Library folder.
    public var library: URL
    public var receipts: URL
    public var caskrooms: [URL]
    public var brew: URL?
    /// Per-user cache and temporary folders outside the home folder.
    public var userCacheFolders: [URL]
    /// Where command line tools are installed, besides ~/.local/bin.
    var toolFolders: [URL] = []

    var signing: @Sendable (URL) -> Signing
    /// Launch Services: every known location of an app with this bundle identifier.
    var locate: @Sendable (String) -> [URL]
    /// Spotlight: bundle identifiers of every indexed app outside the Trash.
    var indexedIDs: @Sendable () -> Set<String>
    var lastOpened: @Sendable (URL) -> Date?
    var dateAdded: @Sendable (URL) -> Date?
    /// False when looking inside another app's container would make macOS ask the user for permission.
    var canReadContainers: @Sendable () -> Bool
    var fetch: @Sendable (URL) async throws -> Data
    var open: @Sendable (URL) async -> Bool

    public static let live: AppsEnvironment = {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        func dir(_ p: String) -> URL { URL(fileURLWithPath: p, isDirectory: true) }
        let caches = [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR].compactMap { key -> URL? in
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard confstr(key, &buf, buf.count) > 0 else { return nil }
            return dir(Paths.real(String(cString: buf)))
        }
        var env = AppsEnvironment(
            applicationFolders: [dir("/Applications"), home.appending(path: "Applications")],
            protectedFolders: [dir("/System/Applications")], home: home, library: dir("/Library"),
            receipts: dir("/private/var/db/receipts"), caskrooms: [dir("/opt/homebrew/Caskroom"), dir("/usr/local/Caskroom")],
            brew: ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) },
            userCacheFolders: caches + (caches.first.map { [$0.deletingLastPathComponent().appending(path: "X")] } ?? []), signing: { Signing.read($0) },
            locate: { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) },
            indexedIDs: { Spotlight.applicationIDs() }, lastOpened: { Spotlight.date($0, kMDItemLastUsedDate) },
            dateAdded: { Spotlight.date($0, kMDItemDateAdded) },
            canReadContainers: { Permissions.hasFullDiskAccess }, fetch: { try await Web.shared.get($0) },
            open: { url in await MainActor.run { NSWorkspace.shared.open(url) } })
        env.toolFolders = [dir("/opt/homebrew/bin"), dir("/usr/local/bin")]
        return env
    }()

    /// Everything inside `root`: Applications, SystemApplications, Home, Library, Receipts and Caskroom.
    /// Uses no network, no Launch Services and no Spotlight.
    public static func isolated(root: URL) -> AppsEnvironment {
        AppsEnvironment(
            applicationFolders: [root.appending(path: "Applications"), root.appending(path: "Home/Applications")],
            protectedFolders: [root.appending(path: "SystemApplications")], home: root.appending(path: "Home"),
            library: root.appending(path: "Library"), receipts: root.appending(path: "Receipts"),
            caskrooms: [root.appending(path: "Caskroom")], brew: nil, userCacheFolders: [root.appending(path: "UserCache")],
            signing: { Signing.read($0) }, locate: { _ in [] }, indexedIDs: { [] }, lastOpened: { _ in nil }, dateAdded: { _ in nil },
            canReadContainers: { true }, fetch: { _ in throw URLError(.notConnectedToInternet) }, open: { _ in false })
    }
}

enum Spotlight {
    static func date(_ url: URL, _ key: CFString) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, key) as? Date
    }
    static func applicationIDs() -> Set<String> {
        guard let q = MDQueryCreate(nil, "kMDItemContentType == 'com.apple.application-bundle'" as CFString, nil, nil),
              MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var out = Set<String>()
        for i in 0..<MDQueryGetResultCount(q) {
            guard let raw = MDQueryGetResultAtIndex(q, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let id = MDItemCopyAttribute(item, kMDItemCFBundleIdentifier) as? String else { continue }
            if let p = MDItemCopyAttribute(item, kMDItemPath) as? String, Paths.isInTrash(p) { continue }
            out.insert(id.lowercased())
        }
        return out
    }
}
