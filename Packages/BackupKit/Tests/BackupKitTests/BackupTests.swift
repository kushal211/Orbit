import Foundation
import Testing
import OrbitCore
@testable import BackupKit

/// A pretend Home in a temporary folder. Nothing outside it is read or written.
final class Box: @unchecked Sendable {
    struct Mover: Trasher {
        let bin: String
        func trash(_ u: URL) throws -> URL { let to = URL(fileURLWithPath: bin + "/" + UUID().uuidString); try FileManager.default.moveItem(at: u, to: to); return to }
    }
    let root: String, home: String, save: String, bin: String
    var open: Set<String> = []
    init() {
        let t = FileWalk.real(FileManager.default.temporaryDirectory.path)!
        root = t + "/BackupKitTests-" + UUID().uuidString; home = root + "/Users/me"; save = root + "/drive"; bin = root + "/bin"
        for p in [home, save, bin] { try! FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true) }
    }
    deinit {
        _ = try? Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "u+rwx", root]).waitUntilExit()
        try? FileManager.default.removeItem(atPath: root)
    }
    func engine(dryRun: Bool = false, home h: String? = nil) -> BackupEngine {
        BackupEngine(home: h ?? home, remover: SafeRemover(policy: RemovalPolicy(home: h ?? home, extraAllowedRoots: [root]), trasher: Mover(bin: bin), dryRun: dryRun), dryRun: dryRun, keychain: root + "/none.keychain-db") { [unowned self] in open.contains($0) }
    }
    @discardableResult func file(_ p: String, _ text: String = "x") -> String {
        let f = p.hasPrefix("/") ? p : home + "/" + p
        try! FileManager.default.createDirectory(atPath: (f as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: URL(fileURLWithPath: f)); return f
    }
    func text(_ p: String) -> String? { FileManager.default.contents(atPath: p).map { String(decoding: $0, as: UTF8.self) } }
    func choose(_ paths: [String] = [], groups: Set<String> = [], untick: [String] = [], folder: String? = nil) -> BackupChoices {
        var c = BackupChoices()
        for p in paths + untick { c.toggle(home + "/" + p) }
        c.groups = groups; c.folder = folder ?? save; return c
    }
    func names(_ archive: URL) throws -> Set<String> {
        var s = Set<String>(); try TarTool(stopper: Stopper()).entries(archive) { s.insert("/" + $0.path) }
        return Set(s.map { $0.replacingOccurrences(of: home + "/", with: "") })
    }
}
func finish(_ s: AsyncStream<BackupEvent>) async -> BackupReport {
    var r = BackupReport(results: []); for await e in s { if case .finished(let x) = e { r = x } }; return r
}
func listing(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() }

@Suite struct BackupTests {
    let box = Box()

    @Test func oddNamesComeBackTheSame() async throws {
        let odd = ["data/-C", "data/a*[b]?.txt", "data/new\nline", "data/back\\slash #=1", "data/é日本🙂.txt", "data/ lead", "data/\(String(repeating: "n", count: 200))/deep"]
        for (n, o) in odd.enumerated() { box.file(o, "content \(n)") }
        box.file("data/empty", ""); try FileManager.default.createSymbolicLink(atPath: box.home + "/data/link", withDestinationPath: "nowhere")
        link(box.home + "/data/empty", box.home + "/data/second name")
        #expect(chmod(box.home + "/data/-C", 0o750) == 0)
        let e = box.engine(), r = await finish(e.run(try await e.prepare(box.choose(["data"])), password: nil))
        #expect(r.isComplete, "\(r.results)")
        let a = try #require(r.results.first?.output)
        #expect(a.lastPathComponent.range(of: #"^data-backup-\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.tar\.gz$"#, options: .regularExpression) != nil)
        #expect((try FileManager.default.attributesOfItem(atPath: a.path)[.posixPermissions] as? Int) == 0o600)
        // The user's own restore command.
        let out = box.root + "/out"; try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let t = try Process.run(URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-xzf", a.path, "-C", out]); t.waitUntilExit()
        #expect(t.terminationStatus == 0)
        for (n, o) in odd.enumerated() { #expect(box.text(out + box.home + "/" + o) == "content \(n)", "\(o)") }
        let g = try Process.run(URL(fileURLWithPath: "/usr/bin/gzip"), arguments: ["-t", a.path]); g.waitUntilExit(); #expect(g.terminationStatus == 0)
    }

    @Test func leavesOutWhatIsUnticked() async throws {
        box.file("data/keep/a"); box.file("data/drop/b"); box.file("data/drop2")
        let e = box.engine(), p = try await e.prepare(box.choose(["data"], untick: ["data/drop"]))
        #expect(p.items[0].excluded == [box.home + "/data/drop"] && p.items[0].files == 2)
        let r = await finish(e.run(p, password: nil))
        #expect(r.isComplete); #expect(try box.names(r.results[0].output!) == ["data", "data/keep", "data/keep/a", "data/drop2"])
    }

    /// Saving into a ticked folder must not drop the other files there, nor put a backup in itself.
    @Test func savesIntoTheFolderThatIsBackedUp() async throws {
        box.file("Desktop/note"); box.file("Desktop/old-backup-2026-12-26_15-23-51.tar.gz"); box.file("Desktop/sub/other-backup-2025.tar.gz", "12345")
        let e = box.engine(), p = try await e.prepare(box.choose(["Desktop"], folder: box.home + "/Desktop"))
        #expect(p.earlier.map(\.path) == [box.home + "/Desktop/sub/other-backup-2025.tar.gz"] && p.isSameDisk)
        #expect(p.items[0].item.title == "Desktop" && p.items[0].outputName.hasPrefix("Desktop-backup-"))
        var q = p; q.leftOut = [p.earlier[0].path]
        #expect(q.bytes == p.bytes - p.earlier[0].bytes)
        let r = await finish(e.run(q, password: nil))
        #expect(r.isComplete, "\(r.results)"); #expect(try box.names(r.results[0].output!) == ["Desktop", "Desktop/note", "Desktop/sub"])
    }

    @Test func groupsKeepTheirOwnArchive() async throws {
        box.file(".claude/a"); box.file(".claude.json"); box.file(".agents/b"); box.file("other")
        var c = box.choose(groups: ["claude"]); c.toggle(box.home); c.toggle(box.home + "/.claude/a"); c.toggle(box.home + "/.claude/a")
        let e = box.engine(), p = try await e.prepare(c)
        #expect(p.items.map(\.item.title) == ["Claude", "me"])
        let r = await finish(e.run(p, password: nil))
        #expect(r.isComplete)
        #expect(try box.names(r.results[0].output!) == [".claude", ".claude/a", ".claude.json"])
        let rest = try box.names(r.results[1].output!)
        #expect(rest.contains(".agents/b") && rest.contains("other") && !rest.contains(".claude/a") && !rest.contains(".claude.json"))
        // Without the group, its files belong to the folder.
        let q = try await e.prepare({ var c = BackupChoices(); c.toggle(box.home); c.folder = box.save; return c }())
        #expect(q.items.count == 1 && q.items[0].excluded.isEmpty)
    }

    @Test func aLinkBringsItsTarget() async throws {
        box.file("real/x"); try FileManager.default.createSymbolicLink(atPath: box.home + "/.agents", withDestinationPath: "real")
        let e = box.engine(), p = try await e.prepare(box.choose(groups: ["agents"]))
        #expect(p.items[0].links == [box.home + "/.agents": box.home + "/real"])
        let r = await finish(e.run(p, password: nil))
        #expect(r.isComplete); #expect(try box.names(r.results[0].output!) == [".agents", "real", "real/x"])
    }

    @Test func sameNamesDoNotClash() async throws {
        box.file("one/docs/a"); box.file("two/docs/b"); box.file(".ssh/c")
        let p = try await box.engine().prepare(box.choose(["one/docs", "two/docs", ".ssh"]))
        #expect(p.items.map { $0.outputName.components(separatedBy: "-backup-")[0] }.sorted() == ["one-docs", "ssh", "two-docs"])
        #expect(BackupNames.unique([("a", "/x/a"), ("A", "/y/x/A"), ("b", nil)]) == ["x-a", "x-A-2", "b"])
    }
    @Test func neverReplacesAFile() throws {
        let a = box.file(box.save + "/n-backup-1.tar.gz", "old"), b = box.file(box.save + "/p", "new")
        #expect(BackupEngine.rename(b, to: a) == box.save + "/n-backup-1-2.tar.gz")
        #expect(box.text(a) == "old" && box.text(box.save + "/n-backup-1-2.tar.gz") == "new")
    }

    @Test func saysWhatItMissed() async throws {
        box.file("data/a"); let locked = box.file("data/locked"), dir = box.home + "/data/dir"; box.file("data/dir/in"); let dots = box.file("data/._only")
        chmod(locked, 0); chmod(dir, 0)
        let s = socket(AF_UNIX, SOCK_STREAM, 0); defer { close(s) }
        mkfifo(box.home + "/data/pipe", 0o600)
        let e = box.engine(), p = try await e.prepare(box.choose(["data"]))
        #expect(Set(p.items[0].unreadable) == [locked, dir])
        let r = await finish(e.run(p, password: nil)); chmod(dir, 0o700)
        #expect(!r.isComplete && r.results[0].output != nil && r.results[0].failure == nil)
        // macOS tar leaves out "._" files without a word.
        #expect(Set(r.results[0].missed) == [locked, dir, dots] && r.results[0].skipped == [box.home + "/data/pipe"])
    }
    @Test func saysWhatChanged() async throws {
        let a = box.file("data/a", "one"); box.file("data/b"); let gone = box.file("data/gone")
        let e = box.engine(); e.afterWriting = { _ in try! Data("longer".utf8).write(to: URL(fileURLWithPath: a)); unlink(gone) }
        let r = await finish(e.run(try await e.prepare(box.choose(["data"])), password: nil))
        #expect(!r.isComplete && Set(r.results[0].changed) == [a, gone] && r.results[0].missed.isEmpty && r.results[0].output != nil)
    }
    @Test func aDamagedArchiveIsNotKept() async throws {
        box.file("data/a", String(repeating: "abc", count: 5000)); box.file("more/b")
        let e = box.engine(); e.afterWriting = { p in
            guard p.contains("/data-") else { return }
            var d = FileManager.default.contents(atPath: p)!; d[d.count - 6] ^= 1; try! d.write(to: URL(fileURLWithPath: p))
        }
        let r = await finish(e.run(try await e.prepare(box.choose(["data", "more"])), password: nil))
        #expect(r.results[0].failure != nil && r.results[0].output == nil && r.results[1].isComplete && !r.isComplete && r.leftovers.isEmpty)
        #expect(listing(box.save).count == 1 && listing(box.bin).count == 1)
    }
    @Test func stopKeepsWhatIsFinished() async throws {
        box.file("a/x"); box.file("b/y")
        let e = box.engine(); e.afterWriting = { [unowned e] p in if p.contains("/b-") { e.stop() } }
        let r = await finish(e.run(try await e.prepare(box.choose(["a", "b"])), password: nil))
        #expect(r.wasStopped && !r.isComplete && r.results[0].isComplete && r.results[1].failure != nil)
        #expect(listing(box.save) == [r.results[0].output!.lastPathComponent] && listing(box.bin).count == 1)
    }
    @Test func aDryRunWritesNothing() async throws {
        box.file("a/x")
        let e = box.engine(dryRun: true), r = await finish(e.run(try await e.prepare(box.choose(["a"])), password: nil))
        #expect(r.wasDryRun && !r.isComplete && listing(box.save).isEmpty)
    }
    @Test func explainsWhatStopsIt() async throws {
        let e = box.engine()
        var c = box.choose(["gone"]); await #expect(throws: BackupProblem.self) { try await e.prepare(c) }
        c = box.choose([]); await #expect(throws: BackupProblem("Tick something to back up first.")) { try await e.prepare(c) }
        box.file("a"); c = box.choose(["a"], folder: box.root + "/unplugged"); await #expect(throws: BackupProblem.self) { try await e.prepare(c) }
        c = box.choose(["a", "gone"]); #expect(try await e.prepare(c).gone == [box.home + "/gone"])
    }
    @Test func findsUnfinishedFiles() async {
        box.file(box.save + "/a-backup-2026-12-26_15-23-51.tar.gz.partial"); box.file(box.save + "/mine.partial"); box.file(box.save + "/a-backup-2026-12-26_15-23-51.tar.gz")
        #expect(await box.engine().leftovers(in: URL(fileURLWithPath: box.save)).map(\.lastPathComponent) == ["a-backup-2026-12-26_15-23-51.tar.gz.partial"])
    }
    @Test func suggestsOnlyWhatExists() async {
        box.file(".claude.json"); box.file("Desktop/x"); try? FileManager.default.createDirectory(atPath: box.home + "/Library/MobileDevice/Provisioning Profiles", withIntermediateDirectories: true)
        let s = await box.engine().suggestions()
        #expect(s.map(\.id) == ["claude", "desktop"] && s[0].paths == [box.home + "/.claude.json"])
    }
    @Test func browses() async {
        box.file("b/x"); box.file("a.txt"); box.file(".hid")
        let e = box.engine()
        #expect(await e.contents(of: box.home, showsHidden: false)?.map(\.name) == ["b", "a.txt"])
        #expect(await e.contents(of: box.home, showsHidden: true)?.count == 3)
        #expect(await e.contents(of: box.home + "/nope", showsHidden: true) == nil)
        #expect(await e.contents(of: "/", showsHidden: false)?.first { $0.path == "/Volumes" || $0.path == "/System" }?.lockedReason != nil)
    }
    @Test func leavesOutPartsOfAGroup() async throws {
        box.file(".claude/keep"); box.file(".claude/logs/a"); box.file(".claude/logs/b"); box.file(".claude.json"); box.file("Notes/a")
        var c = box.choose(groups: ["claude"]); c.togglePart(box.home + "/.claude/logs"); c.togglePart(box.home + "/.claude.json"); c.toggle(box.home)
        let e = box.engine(), p = try await e.prepare(c), r = await finish(e.run(p, password: nil)); #expect(r.isComplete && p.items.count == 2)
        let claude = try #require(p.items.first { $0.id == "claude" }); #expect(claude.files == 1 && claude.item.paths == [box.home + "/.claude"] && claude.excluded == [box.home + "/.claude.json", box.home + "/.claude/logs"])
        #expect(try box.names(try #require(r.results.first { $0.id == "claude" }?.output)) == [".claude", ".claude/keep"])
        // Left out means in no archive at all, also when the folder around it is ticked.
        let home = try box.names(try #require(r.results.first { $0.id != "claude" }?.output)); #expect(home.contains("Notes/a") && !home.contains { $0.hasPrefix(".claude") })
    }
    @Test func leavesOutPartsBehindALink() async throws {
        box.file("dotfiles/claude/keep", "12345"); box.file("dotfiles/claude/logs/a", String(repeating: "x", count: 9_000))
        try FileManager.default.createSymbolicLink(atPath: box.home + "/.claude", withDestinationPath: box.home + "/dotfiles/claude")
        let e = box.engine(), logs = box.home + "/.claude/logs"
        #expect(await e.isFolder(box.home + "/.claude")); #expect(await e.contents(of: box.home + "/.claude", showsHidden: true)?.map(\.path) == [logs, box.home + "/.claude/keep"])
        var c = box.choose(groups: ["claude"]); c.togglePart(logs)
        #expect(await e.measure([box.home + "/.claude"], excluding: [logs]) < 9_000)
        let r = await finish(e.run(try await e.prepare(c), password: nil)); #expect(r.isComplete)
        let n = try box.names(try #require(r.results.first?.output)); #expect(n.contains("dotfiles/claude/keep") && !n.contains { $0.contains("logs") })
    }
    @Test func choicesFromAnEarlierVersionAreKept() throws {
        let old = #"{"ticked":["/a"],"excluded":["/a/b"],"groups":["claude"],"folder":"/d","showsHidden":true}"#
        let c = try JSONDecoder().decode(BackupChoices.self, from: Data(old.utf8)); #expect(c.groups == ["claude"] && c.roots == ["/a"] && c.exclusions(under: "/a") == ["/a/b"] && c.folder == "/d" && c.showsHidden && c.leftOut.isEmpty)
        var n = c; n.togglePart("/x"); #expect(try JSONDecoder().decode(BackupChoices.self, from: JSONEncoder().encode(n)) == n)
    }
    @Test func theAgentListIsSound() {
        let all = Agent.known.flatMap(\.paths)
        #expect(Set(Agent.known.map(\.id)).count == Agent.known.count && Set(all.map { $0.lowercased() }).count == all.count)
        #expect(!all.contains { a in a.hasPrefix("/") || a.hasSuffix("/") || all.contains { $0.hasPrefix(a + "/") } })
    }
    @Test func findsEveryKnownAgent() async throws {
        for a in Agent.known { for p in a.paths { box.file(p + (a.id == "aider" || p.hasSuffix(".json") || p.hasSuffix(".sh") ? "" : "/settings")) } }
        let s = await box.engine().suggestions().filter(\.isAgent)
        #expect(s.map(\.id) == Agent.known.map(\.id) && zip(s, Agent.known).allSatisfy { $0.paths == $1.paths.map { box.home + "/" + $0 } })
        let e = box.engine(), r = await finish(e.run(try await e.prepare(box.choose(groups: Set(s.map(\.id)))), password: nil)); #expect(r.isComplete && r.results.count == Agent.known.count)
    }
    @Test func findsAnAgentItDoesNotKnow() async throws {
        box.file(".newtool/mcp.json"); box.file(".config/other/skills/a"); box.file(".config/other/sessions/b"); box.file(".ssh/config"); box.file(".plain/sessions/a"); box.file("Project/AGENTS.md")
        try FileManager.default.createDirectory(atPath: box.home + "/.grok", withIntermediateDirectories: true)
        let s = await box.engine().suggestions(); #expect(s.map(\.id) == ["found:.newtool", "found:.config/other"] && s.allSatisfy { $0.isAgent && $0.note != nil })
        let e = box.engine(), p = try await e.prepare(box.choose(groups: ["found:.newtool", "found:.old"])); #expect(p.items.map(\.outputName).first?.hasPrefix("newtool-backup-") == true && p.gone == [box.home + "/.old"])
        #expect(await finish(e.run(p, password: nil)).isComplete)
    }
    @Test func knowsToolsInTerminal() {
        #expect(Suggestions.isTool("/Users/me/.local/share/claude/versions/2.1.0", "claude") && Suggestions.isTool("/opt/homebrew/bin/codex", "codex"))
        #expect(!Suggestions.isTool("/Applications/Claude.app/Contents/MacOS/Claude", "claude") && !Suggestions.isTool("/usr/bin/claudette", "claude"))
    }
    @Test func warnsAboutOpenApps() async throws {
        box.file(".claude/a"); box.open = ["com.anthropic.claudefordesktop"]
        #expect(try await box.engine().prepare(box.choose(groups: ["claude"])).openApps == ["Claude"])
        box.file("z"); #expect(try await box.engine().prepare(box.choose(["z"])).openApps.isEmpty)
    }
}
