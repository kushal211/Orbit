import Foundation
import Testing
import OrbitCore
@testable import BackupKit

@Suite struct TerminalCommandTests {
    let box = Box()

    private func run(_ command: String, shell: String = "/bin/zsh") throws -> (status: Int32, text: String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: shell); p.arguments = [shell.hasSuffix("zsh") ? "-f" : "--norc", "-c", command]
        p.environment = ["HOME": box.home, "PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
        p.standardOutput = out; p.standardError = out; try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
    private func archives(_ folder: String? = nil) -> [URL] { listing(folder ?? box.save).filter { $0.hasSuffix(".tar.gz") }.map { URL(fileURLWithPath: (folder ?? box.save) + "/" + $0) } }

    @Test(arguments: ["/bin/zsh", "/bin/bash"]) func savesTheSameAsOrbit(shell: String) async throws {
        for o in ["it's $HOME `id` !x/a", "it's $HOME `id` !x/drop[1]/b", "it's $HOME `id` !x/drop1/c", "it's $HOME `id` !x/é*/d", "it's $HOME `id` !x/én/e", "it's $HOME `id` !x/sub/drop[1]/f", "it's $HOME `id` !x/new\nline"] { box.file(o) }
        let top = "it's $HOME `id` !x", e = box.engine()
        let plan = try await e.prepare(box.choose([top], untick: [top + "/drop[1]", top + "/é*"])), command = try #require(await e.commands(plan).first).text
        let r = try run(command, shell: shell); #expect(r.status == 0, "\(r.text)")
        let mine = try #require(archives().first)
        #expect(mine.lastPathComponent.range(of: #"^it's \$HOME `id` !x-backup-\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.tar\.gz$"#, options: .regularExpression) != nil)
        let orbit = await finish(e.run(plan, password: nil)); #expect(orbit.isComplete)
        let a = try box.names(mine), b = try box.names(try #require(orbit.results[0].output))
        #expect(a == b && a.contains(top + "/sub/drop[1]/f") && a.contains(top + "/drop1/c") && !a.contains(top + "/drop[1]") && !a.contains(top + "/é*/d"))
    }
    @Test func aLinkBringsItsTarget() async throws {
        box.file("real/x"); try FileManager.default.createSymbolicLink(atPath: box.home + "/link", withDestinationPath: "real")
        let e = box.engine(), command = try #require(await e.commands(try await e.prepare(box.choose(["link"]))).first).text, r = try run(command); #expect(r.status == 0, "\(r.text)")
        #expect(try box.names(archives()[0]) == ["link", "real", "real/x"])
    }
    @Test func aSecondRunLeavesOutTheFirst() async throws {
        box.file("data/x"); let save = box.home + "/data/save"; box.file("data/save/other-backup-notes.txt")
        let e = box.engine(), command = try #require(await e.commands(try await e.prepare(box.choose(["data"], folder: save))).first).text
        #expect(try run(command).status == 0); try await Task.sleep(for: .milliseconds(1_100)); #expect(try run(command).status == 0)
        let all = archives(save); #expect(all.count == 2)
        for a in all { #expect(try box.names(a) == ["data", "data/x", "data/save", "data/save/other-backup-notes.txt"]) }
    }
    @Test func looksLikeATypedCommand() async throws {
        box.file("Library/App Support/x"); box.file("data/keep/x"); box.file("data/old files/x")
        let e = box.engine(), c = await e.commands(try await e.prepare(box.choose(["Library/App Support", "data"], untick: ["data/old files"], folder: box.home)))
        #expect(c.map(\.title) == ["App Support", "data"])
        #expect(c[0].text == "tar -czvf ~/App\\ Support-backup-$(date +%Y-%m-%d_%H-%M-%S).tar.gz \\\n  ~/Library/App\\ Support")
        #expect(c[1].text == "tar -czvf ~/data-backup-$(date +%Y-%m-%d_%H-%M-%S).tar.gz \\\n  --exclude ~/data/old\\ files \\\n  ~/data")
        // Pasted together, as with Copy all.
        #expect(try run(c.map(\.text).joined(separator: "\n\n") + "\n").status == 0); #expect(archives(box.home).count == 2)
    }
    @Test func certificatesAreNotPartOfIt() async throws {
        let c = BackupPlanItem(item: Suggestions.certificates("/k"), outputName: "Keychain-2026-12-28_12-00-00")
        #expect(await box.engine().commands(BackupPlan(items: [c], folder: URL(fileURLWithPath: box.save))).isEmpty)
    }
}
