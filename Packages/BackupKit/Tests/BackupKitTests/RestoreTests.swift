import Foundation
import Testing
import OrbitCore
@testable import BackupKit

func finish(_ s: AsyncStream<RestoreEvent>) async -> RestoreReport { var r = RestoreReport(); r.stoppedBecause = "never finished"; for await e in s { if case .finished(let x) = e { r = x } }; return r }

@Suite struct RestoreTests {
    let box = Box()
    var tar: TarTool { TarTool(stopper: Stopper()) }
    /// Made with the command from the user's guide.
    func archive(_ paths: [String], name: String = "t-backup-2026-12-26_15-23-51.tar.gz") throws -> URL {
        let u = URL(fileURLWithPath: box.save + "/" + name)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/tar"); p.arguments = ["-czf", u.path] + paths.map { box.home + "/" + $0 }; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit(); #expect(p.terminationStatus == 0); return u
    }
    func python(_ code: String, _ out: String) throws -> URL {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", "-c", "import tarfile,io,sys\nt=tarfile.open(sys.argv[1],'w:gz')\ndef f(n,d=b'x',**k):\n i=tarfile.TarInfo(n); i.size=len(d)\n for a,b in k.items(): setattr(i,a,b)\n t.addfile(i,io.BytesIO(d))\n" + code + "\nt.close()", box.save + "/" + out]
        try p.run(); p.waitUntilExit(); #expect(p.terminationStatus == 0); return URL(fileURLWithPath: box.save + "/" + out)
    }
    func gone(_ p: String) { try! FileManager.default.moveItem(atPath: box.home + "/" + p, toPath: box.bin + "/" + UUID().uuidString) }
    var staging: [String] { listing(box.home).filter { $0.hasPrefix(".orbit-restore") } }

    @Test func putsBackWhatIsGone() async throws {
        box.file("DATA/Projects/a", "A"); box.file("DATA/Projects/sub/é b", "B"); box.file("DATA/stays")
        try FileManager.default.createSymbolicLink(atPath: box.home + "/DATA/Projects/l", withDestinationPath: "a")
        let u = try archive(["DATA/Projects"]); gone("DATA")
        let e = box.engine(), i = try await e.inspect(u) { _ in }
        #expect(i.roots.count == 1 && i.items == 3)
        let p = try await e.prepareRestore(i, to: .original) { _ in }
        #expect(p.changes == [RestoreChange(path: box.home + "/DATA/Projects", state: .new, bytes: 2, files: 3)] && p.canStart)
        let r = await finish(e.restore(p, replacesDifferent: false))
        #expect(r.isComplete && r.restored == 3 && r.replacedFolder == nil, "\(r)")
        #expect(box.text(box.home + "/DATA/Projects/sub/é b") == "B" && box.text(box.home + "/DATA/Projects/l") == "A" && staging.isEmpty)
    }

    /// Same size and date but other content must not pass as the same.
    @Test(arguments: [true, false]) func keepsBothVersions(_ replaces: Bool) async throws {
        let a = box.file("d/a", "old!"), same = box.file("d/same", "s"); box.file("d/new", "n")
        let day = Date(timeIntervalSince1970: 1_700_000_000); try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: a)
        let u = try archive(["d"]); gone("d/new"); box.file("d/a", "mine"); box.file("d/extra", "e")
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: a)
        let e = box.engine(), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        #expect(p.count(.different) == 1 && p.count(.same) == 1 && p.count(.new) == 1)
        let r = await finish(e.restore(p, replacesDifferent: replaces))
        #expect(r.isComplete && r.same == 1 && box.text(same) == "s" && box.text(box.home + "/d/new") == "n" && box.text(box.home + "/d/extra") == "e")
        #expect(box.text(a) == (replaces ? "old!" : "mine") && r.kept == (replaces ? 0 : 1) && r.setAside == (replaces ? 1 : 0))
        if replaces { #expect(box.text(try #require(r.replacedFolder).path + "/d/a") == "mine" && r.replacedFolder!.path.hasPrefix(box.home + "/Orbit replaced files/")) } else { #expect(r.replacedFolder == nil && !listing(box.home).contains("Orbit replaced files")) }
    }

    @Test func toAnotherPlaceMakesANewFolder() async throws {
        box.file(".claude/a", "A"); box.file(".claude.json", "J")
        let u = try archive([".claude", ".claude.json"]), to = box.root + "/other"; box.file(to + "/t-backup-2026-12-26_15-23-51/mine", "keep")
        box.open = ["com.anthropic.claudefordesktop"]
        let e = box.engine(), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .folder(URL(fileURLWithPath: to))) { _ in }
        #expect(p.canStart && p.openApps.isEmpty && p.count(.new) == 2)
        let r = await finish(e.restore(p, replacesDifferent: true)), d = to + "/t-backup-2026-12-26_15-23-51-2"
        #expect(r.isComplete && r.destination?.path == d, "\(r)")
        #expect(box.text(d + "/.claude/a") == "A" && box.text(d + "/.claude.json") == "J" && box.text(to + "/t-backup-2026-12-26_15-23-51/mine") == "keep")
        #expect(listing(to).count == 2)
    }

    @Test func anotherUserNameGoesToThisHome() async throws {
        box.file("d/a", "A"); let u = try archive(["d"]), new = box.root + "/Users/you"
        try FileManager.default.createDirectory(atPath: new, withIntermediateDirectories: true)
        let e = box.engine(home: new), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        #expect(p.otherUser == "me" && p.changes.map(\.path) == [new + "/d"])
        #expect(await finish(e.restore(p, replacesDifferent: false)).isComplete && box.text(new + "/d/a") == "A")
    }

    @Test func refusesDamagedArchives() async throws {
        box.file("d/a", String(repeating: "hello ", count: 9_000)); let u = try archive(["d"]), d = try Data(contentsOf: u), e = box.engine()
        var flipped = d; flipped[d.count - 6] ^= 1
        for bad in [flipped, d.prefix(d.count / 2), d.prefix(d.count - 9), Data("hello".utf8), Data()] {
            try bad.write(to: u); await #expect(throws: BackupProblem.self) { try await e.inspect(u) { _ in } }
        }
        await #expect(throws: BackupProblem.self) { try await e.inspect(URL(fileURLWithPath: box.save + "/none.tar.gz")) { _ in } }
    }
    @Test(arguments: ["f('../up')", "f('ok/a'); f('ok/../../b')", "f('/abs')", "f('l',b'',type=tarfile.SYMTYPE,linkname='/private/tmp'); f('l/through')"]) func refusesUnsafeArchives(_ code: String) async throws {
        let u = try python(code, "evil.tar.gz")
        await #expect(throws: BackupProblem.self) { try await box.engine().inspect(u) { _ in } }
    }

    @Test func aFolderIsNeverGivenUpForAFile() async throws {
        box.file("d/x", "file"); box.file("d/y/in", "inside"); let u = try archive(["d"]); gone("d/x"); gone("d/y"); box.file("d/x/precious", "p"); box.file("d/y", "now a file")
        let e = box.engine(), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        #expect(p.blocked == 2 && !p.canStart)
        let r = await finish(e.restore(p, replacesDifferent: true))
        #expect(!r.isComplete && r.failures.count == 2 && box.text(box.home + "/d/x/precious") == "p" && box.text(box.home + "/d/y") == "now a file")
    }

    @Test func readOnlyFoldersComeBack() async throws {
        box.file("d/ro/a", "A"); box.file("d/ro2/b", "B"); for f in ["ro", "ro2"] { chmod(box.home + "/d/" + f, 0o555) }
        let u = try archive(["d"]); for f in ["ro", "ro2"] { chmod(box.home + "/d/" + f, 0o755) }
        gone("d/ro"); gone("d/ro2/b")
        let e = box.engine(), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        let r = await finish(e.restore(p, replacesDifferent: false))
        #expect(r.isComplete, "\(r)"); #expect(box.text(box.home + "/d/ro/a") == "A" && box.text(box.home + "/d/ro2/b") == "B")
        #expect(try FileManager.default.attributesOfItem(atPath: box.home + "/d/ro")[.posixPermissions] as? Int == 0o555)
    }
    /// macOS puts "deny delete" on Desktop, Documents and Downloads.
    @Test func protectedFoldersComeBack() async throws {
        box.file("Documents/a", "A"); let doc = box.home + "/Documents"
        try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["+a", "group:everyone deny delete", doc]).waitUntilExit()
        let u = try archive(["Documents"])
        try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-N", doc]).waitUntilExit(); gone("Documents")
        let e = box.engine(), r = await finish(e.restore(try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }, replacesDifferent: false))
        #expect(r.isComplete && box.text(doc + "/a") == "A", "\(r)")
        try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-N", doc]).waitUntilExit()
    }
    @Test func aFileThatCannotBeSetAsideStays() async throws {
        let a = box.file("d/a", "old"); let u = try archive(["d"]); box.file("d/a", "mine"); chflags(a, UInt32(UF_IMMUTABLE)); defer { chflags(a, 0) }
        let e = box.engine(), r = await finish(e.restore(try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }, replacesDifferent: true))
        #expect(!r.isComplete && r.failures.map(\.name) == [a] && box.text(a) == "mine" && r.restored == 0)
    }
    @Test func secondNamesOfAFileComeBack() async throws {
        let a = box.file("d/a", "one"); link(a, box.home + "/d/b"); let u = try archive(["d"]); gone("d")
        let e = box.engine(), r = await finish(e.restore(try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }, replacesDifferent: false))
        #expect(r.isComplete && box.text(a) == "one" && box.text(box.home + "/d/b") == "one", "\(r)")
    }
    @Test func waitsForOpenApps() async throws {
        box.file(".claude/a", "1"); let u = try archive([".claude"]); box.file(".claude/a", "2"); box.open = ["com.anthropic.claudefordesktop"]
        let e = box.engine(), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        #expect(p.openApps == ["Claude"] && !p.canStart)
        let r = await finish(e.restore(p, replacesDifferent: true)); #expect(r.stoppedBecause != nil && box.text(box.home + "/.claude/a") == "2")
    }
    @Test func needsRoomAndAnUnchangedArchive() async throws {
        box.file("d/a", "1"); let u = try archive(["d"]); gone("d")
        let e = box.engine(); var p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        p.neededBytes = .max; #expect(!p.canStart); #expect(await finish(e.restore(p, replacesDifferent: true)).stoppedBecause != nil)
        p.neededBytes = 1; try Data("other".utf8).write(to: u); #expect(await finish(e.restore(p, replacesDifferent: true)).stoppedBecause != nil)
        #expect(!listing(box.home).contains("d") && staging.isEmpty)
    }
    @Test func showsWhereALinkLeads() async throws {
        box.file("d/sub/a", "1"); let u = try archive(["d"]); gone("d/sub"); box.file("elsewhere/z"); try FileManager.default.createSymbolicLink(atPath: box.home + "/d/sub", withDestinationPath: box.home + "/elsewhere")
        let e = box.engine(), p = try await e.prepareRestore(try await e.inspect(u) { _ in }, to: .original) { _ in }
        #expect(p.realPlaces == [box.home + "/d/sub": box.home + "/elsewhere"])
        #expect(await finish(e.restore(p, replacesDifferent: true)).isComplete && box.text(box.home + "/elsewhere/a") == "1")
    }
    @Test func dryRunAndStopChangeNothing() async throws {
        box.file("d/a", "1"); let u = try archive(["d"]); gone("d")
        let dry = box.engine(dryRun: true), p = try await dry.prepareRestore(try await dry.inspect(u) { _ in }, to: .original) { _ in }
        #expect(await finish(dry.restore(p, replacesDifferent: true)).wasDryRun && !listing(box.home).contains("d"))
        let e = box.engine(), s = e.restore(p, replacesDifferent: true); e.stop()
        let r = await finish(s); #expect(r.wasStopped && !r.isComplete && !listing(box.home).contains("d") && staging.isEmpty)
    }
    @Test func roundTripThroughOrbit() async throws {
        for n in 0..<300 { box.file("d/\(n % 7)/f\(n)", String(repeating: "\(n)", count: n)) }
        let e = box.engine(), b = await finish(e.run(try await e.prepare(box.choose(["d"])), password: nil)); #expect(b.isComplete)
        gone("d/3"); box.file("d/4/f4", "changed")
        let p = try await e.prepareRestore(try await e.inspect(b.results[0].output!) { _ in }, to: .original) { _ in }
        #expect(p.count(.different) == 1)
        let r = await finish(e.restore(p, replacesDifferent: true)); #expect(r.isComplete, "\(r)")
        for n in 0..<300 { #expect(box.text(box.home + "/d/\(n % 7)/f\(n)") == String(repeating: "\(n)", count: n)) }
    }
}
