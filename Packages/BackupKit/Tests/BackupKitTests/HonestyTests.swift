import Foundation
import Testing
import OrbitCore
@testable import BackupKit

/// Cases where something is missing. The result has to say so.
@Suite(.serialized) struct HonestyTests {
    let box = Box()
    @discardableResult func sh(_ tool: String, _ a: [String]) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = a; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }; p.waitUntilExit(); return p.terminationStatus
    }
    func disk(_ size: String, at m: String, _ more: [String] = ["-fs", "APFS"]) -> String {
        let d = box.root + "/disk-\(UUID().uuidString.prefix(6)).dmg"; sh("/bin/mkdir", ["-p", m])
        #expect(sh("/usr/bin/hdiutil", ["create", "-size", size, "-volname", "OrbitTest", d] + more) == 0); #expect(attach(d, m) == 0); return d
    }
    func attach(_ d: String, _ m: String, _ more: [String] = []) -> Int32 { sh("/usr/bin/hdiutil", ["attach", "-nobrowse", "-owners", "on", "-mountpoint", m, d] + more) }
    func detach(_ m: String) { sh("/usr/bin/hdiutil", ["detach", "-force", m]) }
    func random(_ path: String, _ megabytes: Int) { var b = Data(count: megabytes << 20); b.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }; try! b.write(to: URL(fileURLWithPath: path)) }
    func backup(_ c: BackupChoices) async throws -> BackupReport { let e = box.engine(); return await finish(e.run(try await e.prepare(c), password: nil)) }
    func archive(_ from: String) throws -> URL { let u = box.save + "/\(UUID().uuidString).tar.gz"; try #require(sh("/usr/bin/tar", ["-czf", u, from]) == 0); return URL(fileURLWithPath: u) }
    func python(_ code: String) throws -> URL {
        let o = box.save + "/p.tar.gz"
        try #require(sh("/usr/bin/python3", ["-I", "-c", "import tarfile,io,sys\nt=tarfile.open(sys.argv[1],'w:gz')\nH=sys.argv[2][1:]\ndef f(n,d=b'x'):\n i=tarfile.TarInfo(n); i.size=len(d); t.addfile(i,io.BytesIO(d))\n\(code)\nt.close()", o, box.home]) == 0)
        return URL(fileURLWithPath: o)
    }

    @Test func namesASuggestionThatIsGone() async throws {
        box.file("d/a"); let p = try await box.engine().prepare(box.choose(["d"], groups: ["agents", "certificates"]))
        #expect(p.gone == ["Agents", "Keychain certificates"] && p.items.count == 1)
    }
    @Test func refusesAWholePlace() async throws {
        var c = box.choose(); c.toggle("/Volumes"); let all = c
        await #expect(throws: BackupProblem.self) { try await box.engine().prepare(all) }
    }
    @Test func showsOwnBackupsThatAreLeftOut() async throws {
        box.file("Desktop/note"); let old = box.file("Desktop/Projects-backup-2026-12-26_15-23-51.tar.gz", "only copy")
        let e = box.engine(), p = try await e.prepare(box.choose(["Desktop"], folder: box.home + "/Desktop"))
        #expect(p.items[0].ownBackups == [old]); let r = await finish(e.run(p, password: nil)); #expect(r.results[0].notIncluded == [old])
    }
    @Test func savesEveryLinkOfAChain() async throws {
        box.file("real/x"); symlink("mid", box.home + "/.agents"); symlink("real", box.home + "/mid")
        let r = try await backup(box.choose(groups: ["agents"])); #expect(r.isComplete); #expect(try box.names(r.results[0].output!) == [".agents", "mid", "real", "real/x"])
    }
    @Test func aLongNameIsShortenedAndTheRestGoesOn() async throws {
        let n = String(repeating: "é", count: 120); box.file(n); box.file("b")
        let r = try await backup(box.choose([n, "b"])); #expect(r.isComplete && r.results.count == 2, "\(r.results.map(\.failure))")
    }
    @Test func oneAtATimeAndStoppable() async throws {
        random(box.home + "/big", 300); box.file("d/a"); let u = try archive(box.home + "/d")
        let e = box.engine(), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        let s = e.run(try await e.prepare(box.choose(["big"])), password: nil)
        #expect(await finish(e.restore(p, replacesDifferent: true)).stoppedBecause == BackupEngine.busy)
        e.stop(); #expect(await finish(s).wasStopped)
        #expect(await finish(e.restore(p, replacesDifferent: true)).stoppedBecause == nil)
    }
    @Test func anotherDriveInsideIsReported() async throws {
        box.file("d/a"); let m = box.home + "/d/mnt"; _ = disk("12m", at: m); defer { detach(m) }; box.file("d/mnt/important")
        let e = box.engine(), p = try await e.prepare(box.choose(["d"])); #expect(p.items[0].otherDrives == [m])
        let r = await finish(e.run(p, password: nil)); #expect(r.results[0].notIncluded == [m])
    }
    @Test func aFullDriveEndsTheRunAndSaysSo() async throws {
        let m = box.root + "/small"; _ = disk("12m", at: m); defer { detach(m) }; random(box.home + "/a", 30); box.file("b")
        let r = try await backup(box.choose(["a", "b"], folder: m))
        #expect(r.results[0].failure?.hasPrefix("The drive is full") == true && r.results[1].failure?.hasPrefix("Not started") == true && r.results.allSatisfy { $0.output == nil }, "\(r.results)")
    }
    /// The disk ends early, so the file breaks off while it is read. Read-only, or macOS makes it whole again with zeros.
    @Test func aDamagedFileIsNamedAndTheRestIsSaved() async throws {
        let m = box.home + "/d", d = disk("60m", at: m, ["-layout", "NONE", "-fs", "HFS+"]); defer { detach(m) }
        random(m + "/movie", 40); box.file("d/zebra", "fine"); let f = open(m + "/movie", O_RDONLY); _ = fcntl(f, F_FULLFSYNC); close(f); #expect(sh("/usr/bin/hdiutil", ["detach", m]) == 0 && truncate(d, 25 << 20) == 0 && attach(d, m, ["-readonly"]) == 0 && FileRecord(path: m + "/movie")?.size == 40 << 20)
        let r = try await backup(box.choose(["d"])); let x = r.results[0]
        #expect(!r.isComplete && x.missed.contains(m + "/movie"), "\(x)")
        if let o = x.output { let n = try box.names(o); #expect(!n.contains("d/movie") && (n.contains("d/zebra") || x.missed.contains(m + "/zebra"))) } else { Issue.record("Nothing was saved: \(x)") }
    }
    /// macOS reports a size for this file, but gives no content. tar fills up with zeros.
    @Test func contentThatTarMadeUpIsMissed() async throws {
        let b = box.file("data/c.txt", ""); box.file("data/ok")
        var h: [UInt8] = [0x66, 0x70, 0x6d, 0x63, 3, 0, 0, 0]; withUnsafeBytes(of: UInt64(2400).littleEndian) { h += Array($0) }; h += [0x78, 0x5e, 0xAA, 0xAA, 0xAA, 0xAA, 1, 2, 3, 4]
        try #require(setxattr(b, "com.apple.decmpfs", h, h.count, 0, 0x20) == 0 && chflags(b, UInt32(UF_COMPRESSED)) == 0)
        let r = try await backup(box.choose(["data"])); #expect(!r.isComplete && r.results[0].missed == [b], "\(r.results)")
    }

    @Test func aWholeUsersFolderGoesToThisHomeOnly() async throws {
        box.file("d/a", "A"); let u = try archive(box.root + "/Users"), you = box.root + "/Users/you"
        try FileManager.default.createDirectory(atPath: you, withIntermediateDirectories: true); try FileManager.default.moveItem(atPath: box.home, toPath: box.bin + "/old")
        let e = box.engine(home: you), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        #expect(p.otherUser == "me" && p.changes.map(\.path) == [you + "/d"], "\(p.changes)")
        let r = await finish(e.restore(p, replacesDifferent: true)); #expect(r.isComplete && box.text(you + "/d/a") == "A" && listing(box.root + "/Users") == ["you"], "\(r)")
    }
    @Test func twoUsersAreNotMixed() async throws {
        box.file("d/a", "mine"); box.file(box.root + "/Users/you/d/a", "yours"); let u = try archive(box.root + "/Users"), e = box.engine(), i = try await e.inspect(u) { _ in }
        await #expect(throws: BackupProblem.self) { try await e.prepareRestore(i, to: .original) { _ in } }
        let r = await finish(e.restore(try await e.prepareRestore(i, to: .folder(URL(fileURLWithPath: box.bin))) { _ in }, replacesDifferent: false)), to = try #require(r.destination).path
        #expect(r.isComplete && box.text(to + box.home + "/d/a") == "mine" && box.text(to + box.root + "/Users/you/d/a") == "yours", "\(r)")
    }
    @Test func aLockedFileComesBackLocked() async throws {
        let a = box.file("d/a", "A"); chflags(a, UInt32(UF_IMMUTABLE)); let u = try archive(box.home + "/d"); chflags(a, 0)
        try FileManager.default.moveItem(atPath: a, toPath: box.bin + "/a")
        let e = box.engine(), r = await finish(e.restore(try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }, replacesDifferent: false))
        var s = stat(); lstat(a, &s); #expect(r.isComplete && box.text(a) == "A" && s.st_flags & UInt32(UF_IMMUTABLE) != 0, "\(r)"); chflags(a, 0)
    }
    /// A file the user locked stays, with its lock.
    @Test func aLockedCurrentFileIsKept() async throws {
        let a = box.file("d/a", "old"), u = try archive(box.home + "/d"); box.file("d/a", "mine"); chflags(a, UInt32(UF_IMMUTABLE)); defer { chflags(a, 0) }
        let e = box.engine(), r = await finish(e.restore(try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }, replacesDifferent: true))
        #expect(!r.isComplete && r.failures.count == 1 && box.text(a) == "mine")
    }
    @Test func namesThatClashAreRefused() async throws {
        let e = box.engine(), i = try await e.inspect(try python("f(H+'/c/Read',b'AA'); f(H+'/c/read',b'BB')")) { _ in }
        await #expect(throws: BackupProblem.self) { try await e.prepareRestore(i, to: .original) { _ in } }
    }
    @Test func cancellingEndsBothReaders() async throws {
        random(box.home + "/big", 400); let u = try archive(box.home + "/big"), e = box.engine(), t = Task { try await e.inspect(u) { _ in } }
        try await Task.sleep(for: .milliseconds(150)); let s = ContinuousClock.now; t.cancel(); _ = try? await t.value
        #expect(ContinuousClock.now - s < .seconds(1))
    }
    @Test func manyFailuresAreQuick() async throws {
        for k in 0..<6000 { box.file("d/file\(k)") }; let u = try archive(box.home + "/d")
        try FileManager.default.moveItem(atPath: box.home + "/d", toPath: box.bin + "/d"); try FileManager.default.createDirectory(atPath: box.home + "/d", withIntermediateDirectories: true); chmod(box.home + "/d", 0o555)
        let e = box.engine(), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        let s = ContinuousClock.now, r = await finish(e.restore(p, replacesDifferent: false)); #expect(r.failures.count == 6000 && ContinuousClock.now - s < .seconds(2.5), "\(ContinuousClock.now - s)")
    }
    @Test func findsAnUnpackedFolderFromACrash() async throws {
        box.file(".orbit-restore-2026-12-28_10-00-00-ABCD/x")
        #expect(await box.engine().leftovers(in: URL(fileURLWithPath: box.save)).map(\.lastPathComponent) == [".orbit-restore-2026-12-28_10-00-00-ABCD"])
    }
}
