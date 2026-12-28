import Foundation
import Testing
@testable import OrbitCore

struct FolderTrasher: Trasher {
    let bin: URL
    func trash(_ url: URL) throws -> URL {
        let to = bin.appendingPathComponent(UUID().uuidString); try FileManager.default.moveItem(at: url, to: to); return to
    }
}
final class Box {
    let root: URL, home: URL, bin: URL, fm = FileManager.default
    init() throws {
        let t = RemovalPolicy.real(NSTemporaryDirectory())!
        root = URL(fileURLWithPath: t).appendingPathComponent("orbit-\(UUID().uuidString)")
        home = root.appendingPathComponent("home"); bin = root.appendingPathComponent("bin")
        for d in [home, bin] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
    }
    deinit { try? fm.removeItem(at: root) }
    func make(_ p: String, _ n: Int = 5000) throws -> URL {
        let u = home.appendingPathComponent(p); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: n).write(to: u); return u
    }
    var policy: RemovalPolicy { RemovalPolicy(home: home.path) }
    var remover: SafeRemover { SafeRemover(policy: policy, trasher: FolderTrasher(bin: bin), dryRun: false) }
    func item(_ u: [URL], on: Bool = true) -> ScanItem { ScanItem(id: "x", title: "x", paths: u.map { PathEntry(url: $0, bytes: 10, isSelected: on) }) }
    func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
}

@Test func trashesAndRestores() async throws {
    let b = try Box(), f = try b.make("Library/Caches/app/a")
    let o = await b.remover.trash([b.item([f])])
    #expect(o.trashed.count == 1 && o.failures.isEmpty && o.bytes == 10 && !b.exists(f))
    #expect(await b.remover.restore(o.trashed).isEmpty); #expect(b.exists(f))
}
@Test func leavesUnselectedProtectedAndTaskItems() async throws {
    let b = try Box(), f = try b.make("Library/Caches/app/a")
    var p = b.item([f]); p.protectedReason = "no"; var t = b.item([f]); t.action = .task("x")
    let o = await b.remover.trash([b.item([f], on: false), p, t])
    #expect(o.trashed.isEmpty && b.exists(f))
}
@Test func dryRunChangesNothing() async throws {
    let b = try Box(), f = try b.make("Library/Caches/app/a")
    let o = await SafeRemover(policy: b.policy, trasher: FolderTrasher(bin: b.bin), dryRun: true).trash([b.item([f])])
    #expect(o.wasDryRun && b.exists(f) && o.trashed.isEmpty)
}
@Test(arguments: ["", "Library", "Documents", "Library/Caches", "Library/Preferences", "library/KEYCHAINS/login.db", "Library/Keychains", ".ssh/id", "Library/Mail/V10/x",
                  "Library/Application Support/MobileSync", "Library/Application Support/MobileSync/Backup", "Pictures/Photos Library.photoslibrary", "Pictures/A.photoslibrary/db/x", ".Trash/x",
                  "Library/Application Support", "Library/Containers/com.apple.Notes/Data/x"])
func refusesProtected(_ p: String) async throws {
    let b = try Box(); let u = p.isEmpty ? b.home : try b.make(p)
    #expect(throws: RemovalRefusal.protected) { try b.policy.check(u) }
}
@Test func allowsOneBackup() throws { let b = try Box(); let u = try b.make("Library/Application Support/MobileSync/Backup/abc"); try b.policy.check(u) }
@Test(arguments: ["/", "/System/Library/x", "/usr/bin/true", "/bin/ls", "/private/etc/hosts", "/etc/hosts", "/Applications", "/Library", "/Library/Caches", "/Users"])
func refusesSystem(_ p: String) { #expect(!RemovalPolicy().allows(URL(fileURLWithPath: p))) }
@Test func refusesDotDot() throws { let b = try Box(); #expect(throws: RemovalRefusal.notAbsolute) { try b.policy.check(URL(string: "file://\(b.home.path)/a/../Library")!) } }
@Test func refusesSymlinkedParentButTrashesLinkItself() async throws {
    let b = try Box(), f = try b.make("Documents/real/keep"), link = b.home.appendingPathComponent("Library/Caches/link")
    try b.fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try b.fm.createSymbolicLink(at: link, withDestinationURL: f.deletingLastPathComponent())
    #expect(throws: RemovalRefusal.symlinkedParent) { try b.policy.check(link.appendingPathComponent("keep")) }
    let o = await b.remover.trash([b.item([link])])
    #expect(o.trashed.count == 1 && b.exists(f))
}
@Test func refusesSwappedFile() async throws {
    let b = try Box(), f = try b.make("Library/Caches/app/a"), i = b.item([f])
    try b.fm.moveItem(at: f, to: b.home.appendingPathComponent("old")); _ = try b.make("Library/Caches/app/a")
    let o = await b.remover.trash([i])
    #expect(o.failures.count == 1 && b.exists(f))
}
@Test func refusesIgnoredAndItsParents() throws {
    let b = try Box(), f = try b.make("Library/Caches/app/sub/a")
    let p = RemovalPolicy(home: b.home.path, ignoredPaths: [f.deletingLastPathComponent().path])
    #expect(!p.allows(f)); #expect(!p.allows(b.home.appendingPathComponent("Library/Caches/app")))
}
@Test func nestedSelectionTrashedOnce() async throws {
    let b = try Box(), f = try b.make("Library/Caches/app/a")
    let o = await b.remover.trash([b.item([f, f.deletingLastPathComponent()])])
    #expect(o.trashed.count == 1 && o.failures.isEmpty && o.bytes == 10)
}
@Test func restoreNeverOverwrites() async throws {
    let b = try Box(), f = try b.make("Library/Caches/app/a"), o = await b.remover.trash([b.item([f])])
    _ = try b.make("Library/Caches/app/a", 1)
    #expect(await b.remover.restore(o.trashed).count == 1); #expect(try Data(contentsOf: f).count == 1)
}
@Test func sizesAndSelection() throws {
    let b = try Box(), f = try b.make("Library/Caches/app/a", 100_000)
    #expect(FileSizer.allocatedBytes(of: f.deletingLastPathComponent()) >= 100_000)
    var i = b.item([f, f.deletingLastPathComponent()]); i.paths[0].isSelected = false
    #expect(i.selection == .some && i.selectedBytes == 10); i.setSelected(true); #expect(i.selection == .all)
}

@Test func ignoredListIsReadAtEveryCheck() throws {
    final class List: @unchecked Sendable { var paths: [String] = [] }
    let b = try Box(), f = try b.make("Library/Caches/app/a"), list = List()
    let policy = RemovalPolicy(home: b.home.path, currentIgnoredPaths: { list.paths })
    #expect(policy.allows(f))
    list.paths = [f.deletingLastPathComponent().path]
    #expect(throws: RemovalRefusal.protected) { try policy.check(f) }
    list.paths = []
    #expect(policy.allows(f))
}

@Test func folderStaysWhenSomethingInsideIsUnticked() async throws {
    let b = try Box(), keep = try b.make("Library/Caches/app/sub/keep"), go = try b.make("Library/Caches/app/go"), top = b.home.appendingPathComponent("Library/Caches/app")
    let on = b.item([top, go]), off = b.item([keep], on: false)
    let o = await b.remover.trash([on, off])
    #expect(b.exists(keep) && !b.exists(go))
    #expect(o.trashed.count == 1 && o.failures.map(\.reason) == [RemovalRefusal.containsUnticked.message])
}
/// AppleScript resolves a link to its target, so Finder must never be asked to remove a link.
@Test func finderIsNeverAskedToRemoveALink() throws {
    let b = try Box(), f = try b.make("Documents/real/keep"), link = b.home.appendingPathComponent("link")
    try b.fm.createSymbolicLink(at: link, withDestinationURL: f.deletingLastPathComponent())
    #expect(!SystemTrasher.mayAskFinder(link)); #expect(SystemTrasher.mayAskFinder(f)); #expect(!SystemTrasher.mayAskFinder(b.home.appendingPathComponent("none")))
}
