import Foundation
import Testing
@testable import OrbitCore
@testable import CleanupKit

struct CleanupTests {
    @Test func appCachesJoinIntoOneItem() async throws {
        let t = try TempHome()
        try t.file("Library/Caches/com.maker.Chat/a.bin")
        try t.file("Library/Caches/com.maker.Chat.ShipIt/b.bin")
        try t.file("Library/Containers/com.maker.Chat/Data/Library/Caches/web/c.bin")
        try t.file("Library/Application Support/Chat/Cache/d.bin")
        try t.file("Library/Application Support/Chat/GPUCache/e.bin")
        try t.file("Library/Application Support/Chat/Local State", bytes: 10)
        try t.file("Library/Application Support/Chat/Preferences", bytes: 10)
        try t.file("Library/Application Support/Other/Cache/precious.bin")
        let r = try await t.cleanup(apps: [app("Chat", "com.maker.Chat")]).scan { _ in }
        let g = try #require(r.group("app-caches"))
        #expect(g.items.count == 1)
        let item = g.items[0]
        #expect(item.title == "Chat" && item.iconURL?.lastPathComponent == "Chat.app")
        #expect(item.paths.count == 5 && item.selection == .all)
        // A folder called Cache is not proof of a cache.
        #expect(r.path(endingWith: "Other/Cache") == nil && r.path(endingWith: "Chat/Local State") == nil)
    }

    @Test func runningAppsAreNotTicked() async throws {
        let t = try TempHome()
        try t.file("Library/Caches/com.maker.Chat/a.bin")
        try t.file("Library/Caches/com.maker.Draw/a.bin")
        let r = try await t.cleanup(apps: [app("Chat", "com.maker.Chat"), app("Draw", "com.maker.Draw")], running: ["/Applications/Chat.app/Contents/MacOS/Chat"], ids: ["com.maker.draw"]).scan { _ in }
        for id in ["com.maker.Chat", "com.maker.Draw"] {
            let p = try #require(r.path(endingWith: id))
            #expect(!p.isSelected && p.note?.contains("is open") == true)
        }
    }

    @Test func appOpenedAfterTheScanKeepsItsFiles() async throws {
        let t = try TempHome(), exe = "/Applications/Chat.app/Contents/MacOS/Chat"
        try t.file("Library/Caches/com.maker.Chat/a.bin"); try t.file("Library/Caches/com.maker.Draw/a.bin")
        let apps = [app("Chat", "com.maker.Chat"), app("Draw", "com.maker.Draw")]
        let items = try await t.cleanup(apps: apps).scan { _ in }.groups.flatMap(\.items)
        let out = await t.cleanup(apps: apps, running: [exe]).perform(items, remover: t.remover()) { _ in }
        #expect(out.failures.map(\.name) == ["Chat"] && t.exists("Library/Caches/com.maker.Chat/a.bin") && !t.exists("Library/Caches/com.maker.Draw"))
        // Ticked by hand although the row says that the app is open: that is the user's choice.
        var chosen = try #require(try await t.cleanup(apps: apps, running: [exe]).scan { _ in }.groups.flatMap(\.items).first { $0.title == "Chat" })
        chosen.setSelected(true)
        #expect(await t.cleanup(apps: apps, running: [exe]).perform([chosen], remover: t.remover()) { _ in }.failures.isEmpty && !t.exists("Library/Caches/com.maker.Chat"))
    }

    @Test func cachesThatToolsRunFromAreNotTicked() async throws {
        let t = try TempHome()
        try t.file(".cache/uv/archive-v0/x"); try t.file(".gradle/caches/x")
        let r = try await t.cleanup(running: ["/opt/jdk/bin/java"]).scan { _ in }
        #expect(r.path(endingWith: ".cache/uv")?.isSelected == false && r.path(endingWith: ".gradle/caches")?.isSelected == false)
    }

    @Test func riskySystemAndOwnCachesAreHandled() async throws {
        let t = try TempHome()
        for n in ["CloudKit", "com.apple.bird", "com.kushal.orbit.app", "Orbit", "JetBrains/IntelliJ", "mystery", "com.gone.app", "com.spotify.client"] { try t.file("Library/Caches/\(n)/a.bin") }
        let r = try await t.cleanup(apps: [app("Spotify", "com.spotify.client")]).scan { _ in }
        for n in ["CloudKit", "com.apple.bird", "com.kushal.orbit.app", "Orbit"] { #expect(r.path(endingWith: "Caches/" + n) == nil, "\(n)") }
        #expect(r.path(endingWith: "IntelliJ")?.isSelected == false)
        #expect(r.path(endingWith: "mystery")?.isSelected == false)
        #expect(r.path(endingWith: "com.spotify.client")?.isSelected == false)
        #expect(r.path(endingWith: "com.gone.app")?.isSelected == true)
    }

    @Test func ignoredPathsAndLinksAreSkipped() async throws {
        let t = try TempHome()
        try t.file("Library/Caches/com.maker.Chat/a.bin"); try t.file("Library/Caches/com.maker.Draw/a.bin"); try t.file("Documents/real/a.bin")
        try FileManager.default.createSymbolicLink(at: t.home.sub("Library/Caches/com.link.app"), withDestinationURL: t.home.sub("Documents/real"))
        let policy = RemovalPolicy(home: t.home.path, ignoredPaths: [t.home.sub("Library/Caches/com.maker.Chat").path])
        let r = try await t.cleanup(policy: policy).scan { _ in }
        #expect(r.path(endingWith: "com.maker.Chat") == nil && r.path(endingWith: "com.link.app") == nil)
        #expect(r.path(endingWith: "com.maker.Draw") != nil)
    }

    @Test func browsersListOnlyCaches() async throws {
        let t = try TempHome()
        try t.file("Library/Caches/Google/Chrome/Default/Cache/a.bin"); try t.file("Library/Caches/Google/Chrome/Default/Code Cache/a.bin")
        try t.file("Library/Caches/Google/AndroidStudio2026/LocalHistory/a.bin")
        for n in ["History", "Preferences", "Login Data", "GPUCache/a.bin", "Service Worker/CacheStorage/a.bin"] { try t.file("Library/Application Support/Google/Chrome/Default/\(n)") }
        let r = try await t.cleanup().scan { _ in }
        let b = try #require(r.group("browsers")?.items.first)
        #expect(Set(b.paths.map { $0.url.lastPathComponent }) == ["Cache", "Code Cache", "GPUCache"] && b.selection == .all)
        #expect(r.path(endingWith: "AndroidStudio2026")?.isSelected == false)
    }

    @Test func developerDataIsNotListedTwice() async throws {
        let t = try TempHome()
        for p in ["Library/Caches/Homebrew/x", "Library/Caches/pypoetry/cache/x", "Library/Caches/pypoetry/virtualenvs/env/x", ".npm/_cacache/x", ".npm/_npx/x", ".gradle/caches/x", ".cargo/registry/cache/x", ".cargo/credentials.toml", "Library/Caches/ms-playwright/x"] { try t.file(p) }
        let r = try await t.cleanup().scan { _ in }
        #expect(r.group("app-caches") == nil)
        #expect(r.path(endingWith: "Homebrew")?.isSelected == true && r.path(endingWith: "_npx")?.isSelected == false && r.path(endingWith: "ms-playwright")?.isSelected == false)
        #expect(!r.allPaths.contains { $0.url.path.contains("virtualenvs") || $0.url.path.contains("credentials") })
        #expect(Set(r.allPaths.map(\.id)).count == r.allPaths.count)
    }

    @Test func aiToolsKeepCurrentVersionAndHistory() async throws {
        let t = try TempHome()
        for v in ["2.1.9", "2.1.10", "2.1.8", "2.1.7"] { try t.file(".local/share/claude/versions/\(v)") }
        try FileManager.default.createDirectory(at: t.home.sub(".local/bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: t.home.sub(".local/bin/claude"), withDestinationURL: t.home.sub(".local/share/claude/versions/2.1.8"))
        for p in [".claude/settings.json", ".claude/projects/a/chat.jsonl", ".claude/history.jsonl", ".claude/cache/x", ".codex/auth.json", ".codex/sessions/x", ".codex/cache/x", ".gemini/tmp/chat", ".gemini/oauth_creds.json", ".cursor/mcp.json"] { try t.file(p) }
        let r = try await t.cleanup(running: [t.home.sub(".local/share/claude/versions/2.1.7").path]).scan { _ in }
        let names = Set(try #require(r.group("ai-tools")).items.flatMap(\.paths).map { String($0.url.path.components(separatedBy: "/home/").last ?? "") })
        #expect(names == [".local/share/claude/versions/2.1.9", ".claude/cache", ".codex/cache"])
        #expect(r.path(endingWith: "2.1.9")?.isSelected == false)
        // Claude Code is running, so its cache is not ticked.
        #expect(r.path(endingWith: ".claude/cache")?.isSelected == false && r.path(endingWith: ".codex/cache")?.isSelected == true)
    }

    @Test func ollamaKeepsSharedLayers() async throws {
        let t = try TempHome()
        func manifest(_ layers: [String]) -> Data { try! JSONSerialization.data(withJSONObject: ["layers": layers.map { ["digest": "sha256:" + $0] }]) }
        try t.file(".ollama/models/manifests/registry.ollama.ai/library/llama/8b", manifest(["aa", "cc"]))
        try t.file(".ollama/models/manifests/registry.ollama.ai/library/llama/tuned", manifest(["bb", "cc"]))
        for b in ["aa", "bb", "cc"] { try t.file(".ollama/models/blobs/sha256-\(b)") }
        try t.file(".cache/huggingface/hub/models--org--tiny/blobs/x"); try t.file(".cache/huggingface/token")
        let g = try #require(try await t.cleanup().scan { _ in }.group("ai-models"))
        #expect(Set(g.items.map(\.title)) == ["llama:8b", "llama:tuned", "org/tiny"] && g.selectedBytes == 0)
        var m = try #require(g.items.first { $0.title == "llama:8b" })
        m.setSelected(true)
        _ = await t.cleanup().perform([m], remover: t.remover()) { _ in }
        #expect(!t.exists(".ollama/models/blobs/sha256-aa") && t.exists(".ollama/models/blobs/sha256-cc") && t.exists(".ollama/models/manifests/registry.ollama.ai/library/llama/tuned"))
    }

    @Test func personalLeftoversStartUnticked() async throws {
        let t = try TempHome()
        try t.file("Downloads/App.dmg"); try t.file("Downloads/tools/Kit.pkg"); try t.file("Downloads/paper.pdf")
        try t.file("Library/Developer/Xcode/Archives/2026-01-01/App.xcarchive/data"); try t.file("Library/Developer/Xcode/DerivedData/App-abc/Build/x")
        try t.file("Library/Application Support/MobileSync/Backup/0001/Manifest.db")
        try t.file("Library/Application Support/MobileSync/Backup/0001/Info.plist", PropertyListSerialization.data(fromPropertyList: ["Device Name": "Test phone", "Last Backup Date": Date()], format: .xml, options: 0))
        let r = try await t.cleanup().scan { _ in }
        #expect(r.group("installers")?.items.count == 2)
        for id in ["installers", "backups"] { #expect(r.group(id)?.selectedBytes == 0) }
        #expect(r.group("backups")?.items.first?.title == "Test phone")
        #expect(r.path(endingWith: "App.xcarchive")?.isSelected == false && r.path(endingWith: "App-abc")?.isSelected == true)
    }

    @Test func findsBrokenSettings() async throws {
        let t = try TempHome()
        func plist(_ d: [String: Any]) throws -> Data { try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0) }
        let bad = try t.file("Library/Preferences/com.a.bad.plist", Data("not a plist {{{".utf8)); try t.age(bad, days: 2)
        try t.file("Library/Preferences/com.a.good.plist", plist(["a": 1]))
        try t.file("Library/LaunchAgents/gone.plist", plist(["Label": "gone", "ProgramArguments": ["/usr/local/bin/not-there-\(UUID())"]]))
        try t.file("Library/LaunchAgents/fine.plist", plist(["Label": "fine", "Program": "/bin/ls"]))
        try t.file("Library/LaunchAgents/disk.plist", plist(["Label": "disk", "Program": "/Volumes/Not Connected/tool"]))
        let g = try #require(try await t.cleanup().scan { _ in }.group("broken"))
        #expect(g.unit == .count && Set(g.items.flatMap(\.paths).map { $0.url.lastPathComponent }) == ["com.a.bad.plist", "gone.plist"] && g.selectedCount == 0)
    }

    @Test func readsSimulatorList() {
        let json = Data(#"{"devices":{"x":[{"udid":"5B1C6A3E-7C0D-4D39-9A53-0F3C3F5F2A11","isAvailable":false,"name":"Old"},{"udid":"5B1C6A3E-7C0D-4D39-9A53-0F3C3F5F2A12","isAvailable":true,"name":"New"},{"udid":"../..","isAvailable":false}]}}"#.utf8)
        #expect(CleanupScan.unavailableSimulatorIDs(json)?.map(\.name) == ["Old"])
        #expect(CleanupScan.unavailableSimulatorIDs(Data("no".utf8)) == nil)
    }

    final class Flag: @unchecked Sendable { var count = 0, filesThen = 0 }

    @Test func trashIsEmptiedFirstAndOnlyAsReviewed() async throws {
        let t = try TempHome(), flag = Flag(), removed = t.trash
        try t.file(".Trash/old.bin"); try t.file("Library/Caches/com.gone.app/a.bin")
        let engine = t.cleanup(emptyTrash: { flag.count += 1; flag.filesThen = FS.children(removed).count })
        let r = try await engine.scan { _ in }
        var trash = try #require(r.group("trash")?.items.first)
        #expect(!trash.isTaskSelected && trash.action == .task("empty-trash") && trash.totalBytes > 0)
        // Not selected: nothing happens.
        #expect(await engine.perform([trash], remover: t.remover()) { _ in }.completedTasks.isEmpty && flag.count == 0)
        trash.setSelected(true)
        // Dry run: reported, not done.
        let dry = await engine.perform([trash], remover: t.remover(dryRun: true)) { _ in }
        #expect(dry.wasDryRun && dry.completedTasks == ["empty-trash"] && flag.count == 0)
        let cache = try #require(r.group("app-caches")?.items.first)
        let out = await engine.perform([cache, trash], remover: t.remover()) { _ in }
        #expect(out.trashed.count == 1 && out.failures.isEmpty)
        if !Orbit.isDryRun { #expect(flag.count == 1 && flag.filesThen == 0) }
        // Something new in the Trash was never reviewed.
        try t.file(".Trash/new.bin")
        let again = await engine.perform([trash], remover: t.remover()) { _ in }
        #expect(again.failures.count == 1 && again.completedTasks.isEmpty && flag.count <= 1)
    }

    @Test func finderIsOnlyAskedForTheRealHome() throws {
        let t = try TempHome()
        #expect(!CleanupEngine.isRealHome(t.home) && CleanupEngine.isRealHome(URL(fileURLWithPath: NSHomeDirectory())))
    }

    @Test func toolsStopOnTimeoutAndDrainLargeOutput() async throws {
        let slow = try await Tool.run("/bin/sleep", ["30"], timeout: 0.3)
        #expect(slow.timedOut)
        let big = try await Tool.run("/usr/bin/seq", ["1", "60000"], timeout: 20)
        #expect(big.status == 0 && big.output.count > 300_000)
    }

    @Test func scanCanBeCancelled() async throws {
        let t = try TempHome()
        try t.file("Library/Caches/com.gone.app/a.bin")
        let engine = t.cleanup()
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await engine.scan { _ in } }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
