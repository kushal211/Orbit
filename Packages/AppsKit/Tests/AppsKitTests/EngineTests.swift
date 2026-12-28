import Foundation
import Testing
@testable import AppsKit
import OrbitCore

struct FolderTrasher: Trasher {
    let to: URL
    func trash(_ url: URL) throws -> URL {
        let d = to.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: d)
        return d
    }
}

@Suite struct EngineTests {
    @Test func listsSubfoldersAndFillsSizes() async throws {
        let f = try Fixture()
        try f.app("Top", id: "com.l.top"); try f.app("Deep", id: "com.l.deep", in: "Applications/Suite/Tools"); try f.app("Mine", id: nil, in: "Home/Applications")
        try f.file("Applications/readme.txt")
        try FileManager.default.createSymbolicLink(at: f.root.appending(path: "Applications/Link.app"), withDestinationURL: f.root.appending(path: "Applications/Top.app"))
        var lists: [[InstalledApp]] = []
        for await l in f.engine.installedApps() { lists.append(l) }
        #expect(lists.first?.map(\.name) == ["Deep", "Mine", "Top"])
        #expect(lists.last?.allSatisfy { $0.appBytes > 0 } == true)
        #expect(lists.count >= 2)
    }

    @Test func caskRecords() throws {
        #expect(AppInventory.appNames(json: Data(#"{"artifacts":[{"zap":[]},{"app":["A.app"]},{"app":["B.app",{"target":"C.app"}]}]}"#.utf8)) == ["A.app", "C.app"])
        #expect(AppInventory.appNames(ruby: "cask \"x\" do\n  app \"Sub/A.app\"\n  app \"B.app\", target: \"C.app\"\nend") == ["A.app", "C.app"])
    }

    @Test func uninstallAndRestoreInTempFolder() async throws {
        let f = try Fixture()
        let a = try f.app("Gone", id: "com.r.gone"), other = try f.app("Stay", id: "com.r.stay")
        let data = try f.file("Home/Library/Caches/com.r.gone/d"), keep = try f.file("Home/Library/Caches/com.r.stay/d")
        try f.dir("Bin")
        let item = await f.engine.connectedItem(for: a)
        let dry = await f.engine.perform([item], remover: SafeRemover(policy: f.policy, trasher: FolderTrasher(to: f.root.appending(path: "Bin")), dryRun: true)) { _ in }
        #expect(dry.failures.isEmpty && Paths.exists(a.url.path) && Paths.exists(data.path))
        let remover = SafeRemover(policy: f.policy, trasher: FolderTrasher(to: f.root.appending(path: "Bin")), dryRun: false)
        let r = await f.engine.perform([item], remover: remover) { _ in }
        #expect(r.failures.isEmpty && r.trashed.count == 2)
        #expect(!Paths.exists(a.url.path) && !Paths.exists(data.path) && Paths.exists(other.url.path) && Paths.exists(keep.path))
        #expect(await remover.restore(r.trashed).isEmpty)
        #expect(Paths.exists(a.url.path) && Paths.exists(data.path))
    }

    /// For example when the password is not given, or an update replaced the app after the review.
    @Test func dataStaysWhenTheAppCannotBeRemoved() async throws {
        struct Refuses: Trasher { let next: FolderTrasher; func trash(_ u: URL) throws -> URL { if u.pathExtension == "app" { throw CocoaError(.fileWriteNoPermission) }; return try next.trash(u) } }
        let f = try Fixture(), a = try f.app("Stuck", id: "com.r.stuck"), b = try f.app("Fine", id: "com.r.fine")
        let data = try f.file("Home/Library/Caches/com.r.stuck/d"), other = try f.file("Home/Library/Caches/com.r.fine/d")
        try f.dir("Bin")
        let bin = FolderTrasher(to: f.root.appending(path: "Bin")), stuck = await f.engine.connectedItem(for: a)
        let r = await f.engine.perform([stuck], remover: SafeRemover(policy: f.policy, trasher: Refuses(next: bin), dryRun: false)) { _ in }
        #expect(r.trashed.isEmpty && r.failures.count == 1 && Paths.exists(a.url.path) && Paths.exists(data.path))
        // Swapped after the review: only that app and its data stay.
        try FileManager.default.moveItem(at: a.url, to: f.root.appending(path: "old")); try f.app("Stuck", id: "com.r.stuck", version: "2.0")
        let s = await f.engine.perform([stuck, await f.engine.connectedItem(for: b)], remover: SafeRemover(policy: f.policy, trasher: bin, dryRun: false)) { _ in }
        #expect(s.failures.count == 1 && Paths.exists(data.path) && !Paths.exists(b.url.path) && !Paths.exists(other.path))
    }

    @Test func launcherIsNotOpenBecauseItsToolRuns() async throws {
        let f = try Fixture(), a = try f.app("Handler", id: "com.o.handler"), exe = a.url.appending(path: "Contents/MacOS/Handler")
        try FileManager.default.removeItem(at: exe)
        try FileManager.default.createSymbolicLink(at: exe, withDestinationURL: URL(fileURLWithPath: "/bin/sleep"))
        #expect(!AppInventory.isRunning(a.url, processes: [1: "/bin/sleep"]))
    }

    @Test func openAppIsNotRemoved() async throws {
        let f = try Fixture()
        let a = try f.app("Runner", id: "com.o.runner"), exe = a.url.appending(path: "Contents/MacOS/Runner")
        try FileManager.default.removeItem(at: exe)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: exe)
        let p = Process(); p.executableURL = exe; p.arguments = ["30"]
        try p.run()
        defer { p.terminate(); p.waitUntilExit() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(p.isRunning)
        #expect(AppInventory.isRunning(a.url))
        let out = await f.engine.perform([await f.engine.connectedItem(for: a)], remover: SafeRemover(policy: f.policy, dryRun: true)) { _ in }
        #expect(out.failures.count == 1 && out.bytes == 0)
    }

    @Test func sizesIncludeConnectedFilesButNotACommandLineToolsData() async throws {
        let f = try Fixture()
        let a = try f.app("Claudia", id: "com.x.claudia")
        try f.file("Home/Library/Application Support/Claudia/vm.img", Data(count: 3_000_000))
        try f.file("Home/.claudia/history", Data(count: 5_000_000))
        try f.file("Home/.local/bin/claudia")
        var last: [InstalledApp] = []
        for await l in f.engine.installedApps() { last = l }
        let got = try #require(last.first { $0.id == a.id }), data = try #require(got.dataBytes)
        #expect(data >= 3_000_000 && data < 4_000_000 && got.totalBytes == got.appBytes + data)
        let item = await f.engine.connectedItem(for: a)
        #expect(item.at("Claudia")?.isRemovable == true && item.at("Claudia")?.isSelected == false)
        #expect(item.at(".claudia")?.isRemovable == false)
    }

    @Test func findsDataUnderTheIdentifierNameAndXcodesDeveloperFolder() async throws {
        let f = try Fixture()
        let chat = try f.app("ChatThing", id: "com.maker.codexa"), x = try f.app("Xcode", id: "com.apple.dt.Xcode", kind: .apple)
        try f.file("Home/Library/Application Support/Codexa/d"); try f.file("Home/.codexa/d")
        try f.file("Home/Library/Developer/Xcode/DerivedData/d"); try f.file("Home/Library/Developer/Toolchains/d")
        let c = await f.engine.connectedItem(for: chat), i = await f.engine.connectedItem(for: x)
        #expect(c.at("Codexa")?.isRemovable == true && c.at("Codexa")?.isSelected == false && c.at(".codexa") == nil)
        #expect(i.at("Developer/Xcode")?.isRemovable == true && i.at("Developer/Xcode")?.isSelected == false && i.at("Toolchains") == nil)
    }

    @Test func leftoversAreConservative() async throws {
        let f = try Fixture()
        try f.app("Here", id: "com.here.app")
        func gone(_ id: String) throws {
            for p in ["Home/Library/Caches/\(id)", "Home/Library/HTTPStorages/\(id)"] { try f.file(p + "/d"); try f.age(p, days: 60) }
        }
        try gone("com.lost.Tool"); try gone("com.here.old"); try gone("com.here.app.helper"); try gone("com.apple.Something"); try gone("com.moved.App"); try gone("com.spot.App"); try gone("org.swift.swiftpm"); try gone("com.trashed.App")
        try f.file("Home/Library/Caches/com.only.cache/d"); try f.file("Home/Library/Group Containers/group.is.workflow.my.app/d")
        try f.file("Home/Library/Caches/com.lost.tool.helper/d"); try f.age("Home/Library/Caches/com.lost.tool.helper", days: 60)
        try gone("com.svc.Agent"); try f.plist("Library/LaunchDaemons/com.svc.agent.plist", ["Label": "com.svc.agent", "Program": "/bin/sh"])
        try f.file("Home/Library/Application Support/Notes and things/d"); try f.file("Home/Library/Application Support/com/d")
        let home = f.home
        f.env.locate = { id in
            switch id { case "com.moved.app": [URL(fileURLWithPath: "/bin")]; case "com.trashed.app": [home.appending(path: ".Trash/T.app")]; default: [] }
        }
        f.env.indexedIDs = { ["com.spot.app"] }
        let items = await f.engine.leftovers(), ids = Set(items.map(\.subtitle))
        #expect(ids == ["com.lost.tool", "com.here.old", "com.only.cache", "com.trashed.app"])
        let lost = try #require(items.first { $0.subtitle == "com.lost.tool" })
        #expect(lost.paths.count == 3 && lost.selection == .none)
        #expect(lost.paths.allSatisfy { $0.note?.contains("not connected") == true })
        let old = try #require(items.first { $0.subtitle == "com.here.old" })
        #expect(old.selection == .none && old.paths.allSatisfy { $0.note?.contains("Here") == true })
        #expect(items.first { $0.subtitle == "com.only.cache" }?.selection == ScanItem.Selection.none)
    }

    @Test func noLeftoversWithoutAFullAppList() async throws {
        let f = try Fixture()
        try f.file("Home/Library/Caches/com.lost.tool/d"); try f.file("Home/Library/WebKit/com.lost.tool/d")
        #expect(await f.engine.leftovers().isEmpty)
        try f.app("Here", id: "com.here.app"); try f.dir("Applications/Locked")
        #expect(await f.engine.leftovers().count == 1)
        let locked = f.root.appending(path: "Applications/Locked").path
        chmod(locked, 0); defer { chmod(locked, 0o755) }
        #expect(await f.engine.leftovers().isEmpty)
    }

    @Test func scanGroupsNeverTickWholeApps() async throws {
        let f = try Fixture()
        let a = try f.app("Dusty", id: "com.u.dusty"), b = try f.app("Fresh", id: "com.f.fresh")
        try f.file("Home/Library/Caches/com.u.dusty/d"); try f.file("Home/Library/Application Support/Dusty/d")
        f.env.lastOpened = { $0.path == a.url.path ? Date().addingTimeInterval(-300 * 86400) : $0.path == b.url.path ? Date() : nil }
        let r = try await f.engine.scan { _ in }
        #expect(r.groups.map(\.id) == ["unused", "large", "leftovers", "updates"])
        var item = try #require(r.groups[0].items.first)
        #expect(r.groups[0].items.count == 1 && item.title == "Dusty" && item.selection == .none)
        // Uncertain matches are not part of this item, so ticking all of it stays safe.
        item.setSelected(true)
        #expect(item.ticked == ["Dusty.app", "com.u.dusty"])
    }

    @Test func scanStopsWhenCancelled() async throws {
        let f = try Fixture()
        try f.app("A", id: "com.a.aaa")
        let e = f.engine
        let t = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await e.scan { _ in } }
        await #expect(throws: CancellationError.self) { _ = try await t.value }
    }
}

@Suite struct UpdateTests {
    @Test(arguments: [("1.10", "1.9", 1), ("1.0", "1.0.0", 0), ("2.0", "2.0b1", 1), ("2.0b2", "2.0b1", 1), ("2.0b10", "2.0b9", 1), ("v1.2", "1.2", 0), ("Build 4215", "4216", -1),
                      ("495336630131", "95336630131", 1), ("1.2 (345)", "1.2", 0), ("1.2+9", "1.2", 0), ("1.0-rc1", "1.0", -1), ("01.2", "1.2", 0), ("26.12.1", "26.2.9", 1), ("1.0.1", "1.0b1", 1), ("99999999999999999999999.1", "99999999999999999999999.0", 1)])
    func versions(a: String, b: String, r: Int) {
        #expect(Version.compare(a, b).rawValue == r)
        #expect(Version.compare(b, a).rawValue == -r)
    }

    static let feed = """
    <?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel>
    <link>https://x.test</link>
    <item><title>9</title><sparkle:channel>beta</sparkle:channel><sparkle:version>900</sparkle:version><enclosure url="https://x.test/9.zip"/></item>
    <item><sparkle:version>800</sparkle:version><sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion><enclosure url="https://x.test/8.zip"/></item>
    <item><sparkle:version>750</sparkle:version><enclosure sparkle:os="windows" url="https://x.test/8.exe"/></item>
    <item><enclosure url="https://x.test/2.zip" sparkle:version="200" sparkle:shortVersionString="2.0"/></item>
    <item><sparkle:releaseNotesLink>https://x.test/n.html</sparkle:releaseNotesLink><enclosure url="files/3.zip" sparkle:version="300" sparkle:shortVersionString="3.0"/>
    <sparkle:deltas><enclosure url="https://x.test/d.delta" sparkle:version="300"/></sparkle:deltas></item>
    </channel></rss>
    """
    @Test func appcast() async throws {
        let f = try Fixture()
        let a = try f.app("S", id: "com.s.s", version: "150", extra: ["SUFeedURL": "https://x.test/feed.xml"])
        try f.app("New", id: "com.s.new", version: "300", extra: ["SUFeedURL": "https://x.test/feed.xml"])
        try f.app("Plain", id: "com.s.plain", extra: ["SUFeedURL": "http://x.test/feed.xml"])
        let asked = Asked()
        f.env.fetch = { asked.add($0); return Data(Self.feed.utf8) }
        let up = await f.engine.updates()
        #expect(up.map(\.app.name) == ["S"] && up.first?.newVersion == "3.0" && up.first?.app.id == a.id)
        #expect(up.first?.downloadURL?.absoluteString == "https://x.test/files/3.zip")
        #expect(up.first?.releaseNotes?.absoluteString == "https://x.test/n.html")
        #expect(asked.all.allSatisfy { $0.scheme == "https" })
        f.env.fetch = { _ in Data("not xml".utf8) }
        #expect(await UpdateChecker(env: f.env).sparkle(a, feed: URL(string: "https://x.test/feed.xml")!).failed == ["S"])
    }

    final class Asked: @unchecked Sendable {
        private let lock = NSLock(); private var urls: [URL] = []
        func add(_ u: URL) { lock.withLock { urls.append(u) } }
        var all: [URL] { lock.withLock { urls } }
    }

    @Test func appStoreTrustsOnlyMacListings() async throws {
        let f = try Fixture()
        for (n, v) in [("Mac", "1.0"), ("Phone", "1.0"), ("Same", "2.0")] { try f.app(n, id: "com.m." + n, version: v, kind: .appStore) }
        f.env.fetch = { _ in Data(#"{"resultCount":3,"results":[{"bundleId":"com.m.Mac","version":"2.0","kind":"mac-software","minimumOsVersion":"12.0","trackViewUrl":"https://apps.apple.com/us/app/id1"},{"bundleId":"com.m.Phone","version":"2.0","kind":"software"},{"bundleId":"com.m.Same","version":"2.0","kind":"software"}]}"#.utf8) }
        let r = await UpdateChecker(env: f.env).check(await AppInventory(env: f.env).list(policy: f.policy).apps)
        #expect(r.found.map(\.update.app.name) == ["Mac"] && r.unclear == ["Phone"])
        #expect(r.found.first?.update.downloadURL?.absoluteString == "macappstore://apps.apple.com/us/app/id1")
    }

    @Test func homebrewUsesTheRealAppVersion() async throws {
        let f = try Fixture()
        try f.app("Old", id: "com.h.old", version: "1.0"); try f.app("Self", id: "com.h.self", version: "3.0")
        for t in ["old", "self"] { try f.file("Caskroom/\(t)/.metadata/1.0/2026/Casks/\(t).json", Data(#"{"artifacts":[{"app":["\#(t.capitalized).app"]}]}"#.utf8)) }
        let tool = try f.file("bin/brew", Data("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$(dirname \"$0\")/args\"\necho '{\"casks\":[{\"name\":\"old\",\"current_version\":\"2.0,abc\"},{\"name\":\"self\",\"current_version\":\"2.5\"}]}'\nexit 1\n".utf8))
        chmod(tool.path, 0o755); f.env.brew = tool
        let apps = await AppInventory(env: f.env).list(policy: f.policy).apps
        #expect(apps.allSatisfy { $0.source == .homebrew })
        let r = await UpdateChecker(env: f.env).check(apps)
        #expect(r.found.map(\.update.newVersion) == ["2.0"] && r.found.first?.origin == .homebrew("old"))
        #expect(try String(contentsOf: f.root.appending(path: "bin/args"), encoding: .utf8) == "outdated\n--cask\n--greedy\n--json=v2\n")
    }

    @Test func commandTimesOutAndDrainsBigOutput() async throws {
        let big = await Command.run(URL(fileURLWithPath: "/usr/bin/head"), ["-c", "3000000", "/dev/zero"], environment: [:], timeout: 20)
        #expect(big?.output.count == 3_000_000 && big?.status == 0)
        let slow = await Command.run(URL(fileURLWithPath: "/bin/sleep"), ["20"], environment: [:], timeout: 0.5)
        #expect(slow?.timedOut == true)
        #expect(await Command.run(URL(fileURLWithPath: "/nope"), [], environment: [:], timeout: 1) == nil)
    }
    @Test func namesTheDeveloper() async throws {
        #expect(Signing.name("Developer ID Application: Sample (West), Inc. (ABCDE12345)") == "Sample (West), Inc." && Signing.name("Sample") == "Sample")
        let f = try Fixture(), u = try f.app("Good", id: "a.good", extra: ["NSHumanReadableCopyright": "Copyright\n 2026  Good"]).url, bad = try f.app("Bad", id: "a.bad", kind: .none).url
        var g = Signing(kind: .developer, team: "ABCDE12345"); g.state = .confirmed; g.developer = "Good Ltd"; f.signatures[u.path] = g
        var b = Signing(); b.state = .unconfirmed("Someone"); f.signatures[bad.path] = b
        let apps = await AppInventory(env: f.env).list(policy: f.policy).apps
        let good = try #require(apps.first { $0.name == "Good" }); #expect(good.signature == AppSignature(state: .confirmed, developer: "Good Ltd", team: "ABCDE12345") && good.copyright == "Copyright 2026 Good" && !good.isSystem)
        // A name that Apple does not confirm is never shown as the developer.
        #expect(apps.first { $0.name == "Bad" }?.signature == AppSignature(state: .unconfirmed("Someone")))
    }
    @Test func readsRealSignatures() throws {
        #expect(Signing.read(URL(fileURLWithPath: "/System/Applications/Calculator.app")).kind == .apple)
        #expect(Signing.read(try Fixture().root).state == .unsigned)
    }
}
extension CommandResult: Equatable { public static func == (a: Self, b: Self) -> Bool { a.status == b.status && a.output == b.output }}
