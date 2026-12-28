import Foundation
import Testing
@testable import AppsKit
import OrbitCore

@Suite struct ConnectedTests {
    @Test func exactIdentifierIsTickedEverywhere() async throws {
        let f = try Fixture(), id = "com.acme.Rocket"
        let a = try f.app("Rocket", id: id)
        let uuid = "0A7E0644-DCE8-4705-8BD1-74A637E4D0E5", L = "Home/Library/"
        let expected = [L + "Application Support/\(id)/d", L + "Caches/\(id)/d", L + "Preferences/\(id).plist", L + "Preferences/ByHost/\(id).\(uuid).plist",
            L + "Containers/\(id)/d", L + "Group Containers/group.\(id)/d", L + "Saved Application State/\(id).savedState/d", L + "HTTPStorages/\(id)/d",
            L + "HTTPStorages/\(id).binarycookies", L + "WebKit/\(id)/d", L + "Cookies/\(id).binarycookies", L + "Logs/\(id)/d", L + "Application Scripts/\(id)/d",
            L + "Caches/\(id).ShipIt/d", "Library/Application Support/\(id)/d", "Library/Caches/\(id)/d", "Library/Preferences/\(id).plist", "UserCache/\(id)/d"]
        for p in expected { try f.file(p) }
        let item = await f.engine.connectedItem(for: a)
        #expect(item.paths.first?.url == a.url.standardizedFileURL)
        #expect(item.paths.count == expected.count + 1)
        #expect(item.paths.allSatisfy { $0.isSelected && $0.isRemovable && ($0.note == nil) == !$0.url.path.contains("Containers/") && ($0.bytes ?? 0) > 0 })
        let reset = await f.engine.resetItem(for: a)
        #expect(reset.paths.count == expected.count)
        #expect(!reset.paths.contains { $0.url.path.hasSuffix(".app") })
    }

    @Test func numberedNeighbourIsNeverMatched() async throws {
        let f = try Fixture()
        let one = try f.app("Alpha", id: "com.a.app")
        // Not installed, so nothing else claims these. They must still not count as com.a.app.
        for n in ["com.a.app2", "com.a.apple", "com.a.app-beta", "com.a.ap", "com.b.app", "xcom.a.app"] { try f.file("Home/Library/Caches/\(n)/d") }
        try f.file("Home/Library/Caches/com.a.app/d")
        let item = await f.engine.connectedItem(for: one)
        #expect(item.ticked == ["Alpha.app", "com.a.app"])
        #expect(item.at("Caches/com.b.app") == nil && item.at("Caches/xcom.a.app") == nil)
        for n in ["com.a.app2", "com.a.apple", "com.a.app-beta", "com.a.ap"] {
            let e = try #require(item.at("Caches/" + n))
            #expect(!e.isSelected && e.note?.contains("developer") == true)
        }
    }

    @Test func installedNeighbourKeepsItsOwnData() async throws {
        let f = try Fixture()
        let one = try f.app("Alpha", id: "com.a.app"), two = try f.app("Alpha 2", id: "com.a.app2"), pro = try f.app("Alpha Pro", id: "com.a.app.pro")
        for n in ["com.a.app", "com.a.app2", "com.a.app.pro", "com.a.app.pro.helper", "com.a.app.old"] { try f.file("Home/Library/Caches/\(n)/d") }
        for n in ["Alpha", "Alpha 2", "Alpha Pro"] { try f.file("Home/Library/Application Support/\(n)/d") }
        let i1 = await f.engine.connectedItem(for: one)
        #expect(i1.ticked == ["Alpha.app", "com.a.app"])
        for n in ["Caches/com.a.app2", "Caches/com.a.app.pro", "Caches/com.a.app.pro.helper", "Application Support/Alpha 2", "Application Support/Alpha Pro"] { #expect(i1.at(n) == nil, "\(n)") }
        #expect(i1.at("Application Support/Alpha")?.isSelected == false)
        #expect(i1.at("Application Support/Alpha")?.note?.contains("name only") == true)
        #expect(i1.at("Caches/com.a.app.old")?.isSelected == false)
        let i2 = await f.engine.connectedItem(for: two)
        #expect(i2.ticked == ["Alpha 2.app", "com.a.app2"])
        #expect(i2.at("Caches/com.a.app") == nil)
        let i3 = await f.engine.connectedItem(for: pro)
        #expect(i3.ticked == ["Alpha Pro.app", "com.a.app.pro"])
        #expect(i3.at("Caches/com.a.app") == nil)
    }

    @Test func sharedVendorFolderNamesTheOtherAppAndCannotBeTicked() async throws {
        let f = try Fixture()
        let a = try f.app("Writer", id: "com.bigco.writer"), b = try f.app("Painter", id: "com.bigco.painter")
        try f.file("Home/Library/Application Support/BigCo/common.db")
        try f.file("Home/Library/Caches/com.bigco.shared/d")
        var item = await f.engine.connectedItem(for: a)
        item.setSelected(true)
        for p in ["Application Support/BigCo", "Caches/com.bigco.shared"] {
            let e = try #require(item.at(p))
            #expect(!e.isSelected && e.note?.contains("Painter") == true, "\(p)")
        }
        // Once the sibling is gone the folder can be chosen, but is still not ticked.
        try FileManager.default.removeItem(at: b.url)
        let alone = await f.engine.connectedItem(for: a)
        #expect(alone.at("Application Support/BigCo")?.isRemovable == true)
        #expect(alone.at("Application Support/BigCo")?.isSelected == false)
        // The app's own folder inside a vendor folder replaces the vendor folder.
        try f.file("Home/Library/Application Support/BigCo/Writer/d")
        let nested = await f.engine.connectedItem(for: a)
        #expect(nested.at("Application Support/BigCo") == nil)
        #expect(nested.at("BigCo/Writer")?.isSelected == false)
    }

    @Test func groupsNeedTheRightTeamAndNoOtherUser() async throws {
        let f = try Fixture(), T = "ABCDE12345"
        let a = try f.app("One", id: "com.g.one", team: T, groups: ["\(T).com.g.one", "\(T).shared", "ZZZZZ99999.com.other.stuff", "group.com.g.solo"])
        try f.app("Two", id: "com.g.two", team: T, groups: ["\(T).shared"])
        for g in ["\(T).com.g.one", "\(T).shared", "ZZZZZ99999.com.other.stuff", "group.com.g.solo", "\(T).com.g.two", "\(T).mystery", "QQQQQ11111.com.g.one", "group.com.g.one2"] {
            try f.file("Home/Library/Group Containers/\(g)/d")
        }
        let i = await f.engine.connectedItem(for: a)
        #expect(i.ticked == ["One.app", "\(T).com.g.one", "group.com.g.solo"])
        #expect(i.at("\(T).shared")?.isRemovable == false)
        #expect(i.at("\(T).shared")?.note?.contains("Two") == true)
        #expect(i.at("ZZZZZ99999.com.other.stuff")?.isSelected == false)
        #expect(i.at("\(T).com.g.two") == nil)
        #expect(i.at("QQQQQ11111.com.g.one") == nil)
        #expect(i.at("\(T).mystery")?.isSelected == false)
    }

    @Test func embeddedPartsAreTickedUnlessGenericOrForeign() async throws {
        let f = try Fixture(), T = "ABCDE12345"
        let a = try f.app("Clock", id: "com.time.clock", team: T)
        try f.part(a, "Contents/PlugIns/Widget.appex", id: "com.time.clock.widget", team: T)
        try f.part(a, "Contents/Library/LoginItems/Helper.app", id: "com.time.clockloginhelper", team: T)
        try f.part(a, "Contents/Frameworks/S.framework/Versions/B/Updater.app", id: "org.sparkle-project.Sparkle.Updater", team: T)
        try f.part(a, "Contents/XPCServices/Foreign.xpc", id: "net.else.tool", team: "ZZZZZ99999")
        for n in ["com.time.clock.widget", "com.time.clockloginhelper", "org.sparkle-project.Sparkle.Updater", "net.else.tool"] { try f.file("Home/Library/Caches/\(n)/d") }
        let i = await f.engine.connectedItem(for: a)
        #expect(i.ticked == ["Clock.app", "com.time.clock.widget", "com.time.clockloginhelper"])
        #expect(i.at("Caches/net.else.tool")?.isSelected == false)
        #expect(i.at("Caches/org.sparkle-project.Sparkle.Updater")?.note != nil)
        #expect(i.at("LoginItems/Helper.app")?.isRemovable == false)
        // A second app that ships the same part makes it shared.
        let b = try f.app("Timer", id: "org.b.timer", team: "ZZZZZ99999")
        try f.part(b, "Contents/XPCServices/Foreign.xpc", id: "net.else.tool", team: "ZZZZZ99999")
        #expect(await f.engine.connectedItem(for: a).at("Caches/net.else.tool")?.isRemovable == false)
    }

    @Test func launchJobsFollowTheirProgram() async throws {
        let f = try Fixture()
        let a = try f.app("Sync", id: "com.s.sync", extra: ["SMPrivilegedExecutables": ["com.s.sync.root": "x"]]), b = try f.app("Sync Plus", id: "com.s.plus")
        func job(_ p: String, _ label: String, _ args: [String], owners: [String] = []) throws {
            try f.plist(p, ["Label": label, "ProgramArguments": args, "AssociatedBundleIdentifiers": owners])
        }
        let LA = "Home/Library/LaunchAgents/", LD = "Library/LaunchDaemons/"
        try job(LA + "odd.name.plist", "odd.name", [a.url.path + "/Contents/MacOS/Sync", "--bg"])
        try job(LA + "com.s.sync.agent.plist", "com.s.sync.agent", [b.url.path + "/Contents/MacOS/Sync Plus"])
        try job(LA + "wrapper.plist", "wrapper", ["/bin/sh", a.url.path + "/Contents/x.sh"])
        try job(LA + "tricky.plist", "tricky", [a.url.path + "2/Contents/MacOS/x"])
        try job(LA + "assoc.plist", "assoc", ["/usr/local/bin/x"], owners: ["com.s.sync"])
        try job(LD + "com.s.sync.root.plist", "com.s.sync.root", [f.library.path + "/PrivilegedHelperTools/com.s.sync.root"])
        try job(LD + "com.zzz.other.plist", "com.zzz.other", ["/usr/local/bin/other"])
        try f.file("Library/PrivilegedHelperTools/com.s.sync.root")
        let i = await f.engine.connectedItem(for: a)
        #expect(i.ticked == ["Sync.app", "odd.name.plist", "assoc.plist", "com.s.sync.root.plist", "com.s.sync.root"])
        #expect(i.at("com.s.sync.agent.plist") == nil)
        #expect(i.at("wrapper.plist")?.isSelected == false)
        #expect(i.at("tricky.plist") == nil && i.at("com.zzz.other.plist") == nil)
        #expect(await f.engine.resetItem(for: a).paths.isEmpty)
    }

    @Test func impostorCannotClaimAppleData() async throws {
        let f = try Fixture()
        let a = try f.app("Findr", id: "com.apple.finder", kind: .none, extra: [:])
        try f.file("Home/Library/Preferences/com.apple.finder.plist"); try f.file("Home/Library/Caches/com.apple.finder/d")
        #expect(await f.engine.connectedItem(for: a).ticked == ["Findr.app"])
        for bad in ["com", "com.a", "../../x", "", "com..x", "*"] {
            let b = try f.app("Bad", id: bad)
            try f.file("Home/Library/Caches/com.a.other/d")
            #expect(await f.engine.connectedItem(for: b).ticked == ["Bad.app"], "\(bad)")
        }
    }

    @Test func secondCopySharesTheData() async throws {
        let f = try Fixture()
        let a = try f.app("Dup", id: "com.d.dup")
        try f.file("Home/Library/Caches/com.d.dup/d")
        let other = try f.app("Dup", id: "com.d.dup", in: "Elsewhere")
        f.env.locate = { $0.lowercased() == "com.d.dup" ? [a.url, other.url] : [] }
        let e = await f.engine.connectedItem(for: a).at("Caches/com.d.dup")
        #expect(e?.isRemovable == false && e?.note?.contains("Elsewhere") == true)
        // A copy in the Trash does not count.
        let t = try f.app("Dup", id: "com.d.dup", in: "Home/.Trash")
        f.env.locate = { _ in [t.url] }
        #expect(await f.engine.connectedItem(for: a).at("Caches/com.d.dup")?.isSelected == true)
    }

    @Test func appsThatShareANameDoNotShareTicks() async throws {
        let f = try Fixture()
        let a = try f.app("Notely", id: "com.one.notely")
        let b = try f.app("Notely Link", id: "org.two.link", extra: ["CFBundleName": "Notely"])
        try f.file("Home/Library/Application Support/Notely/d"); try f.file("Home/.notely/d")
        let mine = await f.engine.connectedItem(for: a), theirs = await f.engine.connectedItem(for: b)
        for p in ["Application Support/Notely", "Home/.notely"] {
            #expect(mine.at(p)?.isSelected == false && mine.at(p)?.note?.contains("Notely Link") == true)
            #expect(theirs.at(p)?.isRemovable == false && theirs.at(p)?.note?.contains("Notely") == true)
        }
        // Two apps with the same file name in different folders.
        let c = try f.app("Notely", id: "net.three.notely", in: "Applications/Old")
        #expect(await f.engine.connectedItem(for: c).at("Application Support/Notely")?.isRemovable == false)
    }

    @Test func crashReportsReceiptsAndPlugIns() async throws {
        let f = try Fixture()
        let a = try f.app("Crashy", id: "com.c.crashy")
        let D = "Home/Library/Logs/DiagnosticReports/"
        try f.file(D + "Crashy-2026-01-02-030405.ips", Data("{\"app_name\":\"Crashy\",\"bundleID\":\"com.c.crashy\"}\n{}".utf8))
        try f.file(D + "Crashy-2026-01-02-030406.ips", Data("{\"app_name\":\"Crashy\",\"bundleID\":\"org.else.crashy\"}\n{}".utf8))
        try f.file(D + "Crashy_2026-01-02-030407_Mac.diag")
        try f.file(D + "Crashy Two-2026-01-02-030408.crash")
        try f.file("Receipts/com.c.crashy.plist"); try f.file("Receipts/com.c.crashy2.bom")
        try f.plist("Home/Library/QuickLook/Crashy.qlgenerator/Contents/Info.plist", ["CFBundleIdentifier": "com.c.crashy"])
        let i = await f.engine.connectedItem(for: a)
        #expect(i.ticked == ["Crashy.app", "Crashy-2026-01-02-030405.ips", "Crashy.qlgenerator"])
        #expect(i.at("Crashy-2026-01-02-030406.ips") == nil && i.at("Crashy Two-2026-01-02-030408.crash") == nil)
        #expect(i.at("Crashy_2026-01-02-030407_Mac.diag")?.isSelected == false)
        #expect(i.at("Receipts/com.c.crashy.plist")?.isRemovable == false)
        #expect(i.at("Receipts/com.c.crashy2.bom") == nil)
    }

    @Test func containerSizesAreHiddenWithoutPermission() async throws {
        let f = try Fixture()
        let a = try f.app("Boxed", id: "com.x.boxed")
        try f.file("Home/Library/Containers/com.x.boxed/d")
        f.env.canReadContainers = { false }
        let e = await f.engine.connectedItem(for: a).at("Containers/com.x.boxed")
        #expect(e?.bytes == nil && e?.isSelected == true && e?.note?.contains("Full Disk Access") == true)
    }

    @Test func protectedAppsAndIgnoredPaths() async throws {
        let f = try Fixture()
        try f.app("Mail", id: "com.apple.mail", in: "SystemApplications")
        let a = try f.app("Keep", id: "com.k.keep")
        try f.file("Home/Library/Caches/com.k.keep/d")
        let policy = RemovalPolicy(home: f.home.path, extraAllowedRoots: [f.root.path], ignoredPaths: [f.home.path + "/Library/Caches/com.k.keep"])
        let e = AppsEngine(environment: f.env, policy: policy)
        #expect(await e.connectedItem(for: a).at("Caches/com.k.keep")?.isRemovable == false)
        var last: [InstalledApp] = []
        for await l in e.installedApps() { last = l }
        let mail = try #require(last.first { $0.name == "Mail" })
        #expect(mail.protectedReason != nil && mail.source == .apple)
        let item = await e.connectedItem(for: mail)
        #expect(item.protectedReason != nil && item.selection == .none && item.paths.allSatisfy { !$0.isRemovable })
        #expect(await e.resetItem(for: mail).protectedReason != nil)
    }
}
