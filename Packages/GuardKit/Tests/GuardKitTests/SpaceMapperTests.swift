import Foundation
import Testing
@testable import GuardKit
import OrbitCore

@Suite struct SpaceMapperTests {
    @Test func totalsMatchDuAndHardLinksCountOnce() async throws {
        let s = try Sandbox()
        try s.file("a/one.bin", bytes: 300_000); try s.file("a/deep/er/two.bin", bytes: 1_000_000)
        try s.file("b/three.bin", bytes: 50_000); try s.file("root.bin", bytes: 20_000)
        try FileManager.default.linkItem(at: s.url.appendingPathComponent("a/one.bin"), to: s.url.appendingPathComponent("b/link.bin"))
        try FileManager.default.linkItem(at: s.url.appendingPathComponent("a/one.bin"), to: s.url.appendingPathComponent("a/link2.bin"))
        try FileManager.default.createSymbolicLink(at: s.url.appendingPathComponent("loop"), withDestinationURL: s.url)
        let last = Box<ScanProgress?>(nil), m = SpaceMapper()
        try await m.map(s.url) { p in last.update { $0 = p } }
        let kids = await m.children(of: s.url)
        #expect(kids.reduce(0) { $0 + $1.bytes } == (try du(s.path)) * 1024)
        #expect(kids.map(\.bytes) == kids.map(\.bytes).sorted(by: >))
        #expect(Set(kids.map(\.name)) == ["a", "b", "root.bin", "loop"])
        for k in kids where k.isDirectory {
            let inner = await m.children(of: k.url)
            #expect(inner.reduce(0) { $0 + $1.bytes } == k.bytes)
        }
        let p = try #require(last.value)
        #expect(p.fraction == 1)
        for k in kids where k.bytes > 0 { #expect(p.groupBytes[k.id] == k.bytes) }
        #expect(kids.first { $0.name == "a" }?.itemCount == 5)   // one, link2, deep, er, two
    }

    @Test func packagesAreOneItemButOpen() async throws {
        let s = try Sandbox()
        try s.file("x/Demo.app/Contents/MacOS/Demo", bytes: 10_000); try s.file("x/Demo.app/Contents/Info.plist", "x")
        let m = SpaceMapper(); try await m.map(s.url) { _ in }
        #expect(await m.children(of: s.url).first?.itemCount == 1)
        let app = try #require(await m.children(of: s.url.appendingPathComponent("x")).first)
        #expect(app.isDirectory && app.itemCount == 1)
        #expect(await m.children(of: app.url).map(\.name) == ["Contents"])
    }

    @Test func unreadableFoldersAreMarked() async throws {
        let s = try Sandbox()
        let f = try s.folder("locked"); try s.file("locked/x", "x")
        chmod(f.path, 0); defer { chmod(f.path, 0o755) }
        let m = SpaceMapper(); try await m.map(s.url) { _ in }
        #expect(await m.children(of: s.url).first?.isUnreadable == true)
        await #expect(throws: SpaceMapper.MapError.self) { try await SpaceMapper().map(f) { _ in } }
        await #expect(throws: SpaceMapper.MapError.self) { try await SpaceMapper().map(s.url.appendingPathComponent("none")) { _ in } }
    }

    @Test func forgetUpdatesTotalsOnlyWhenGone() async throws {
        let s = try Sandbox()
        let a = try s.file("p/a.bin", bytes: 100_000), d = try s.folder("p/dir")
        try s.file("p/dir/b.bin", bytes: 200_000); try s.file("p/c.bin", bytes: 40_000)
        let m = SpaceMapper(); try await m.map(s.url) { _ in }
        let before = try #require(await m.bytes(of: s.url))
        await m.forget([a, d])
        #expect(await m.bytes(of: s.url) == before)
        try FileManager.default.removeItem(at: a); try FileManager.default.removeItem(at: d)
        await m.forget([a, d])
        #expect(await m.bytes(of: s.url) == (try du(s.path)) * 1024)
        let p = s.url.appendingPathComponent("p")
        #expect(await m.children(of: p).map(\.name) == ["c.bin"])
        #expect(await m.children(of: s.url).first?.itemCount == 1)
        await m.forget([s.url])
        #expect(await m.children(of: s.url).isEmpty)
    }

    @Test func protectionReasonsComeFromThePolicy() async throws {
        let s = try Sandbox()
        try s.file("Library/Keychains/k", "k"); try s.file("Documents/d.txt", "d"); try s.file("Stuff/s.txt", "s")
        let m = SpaceMapper(policy: RemovalPolicy(home: s.path)); try await m.map(s.url) { _ in }
        let kids = await m.children(of: s.url)
        #expect(kids.first { $0.name == "Documents" }?.protectedReason != nil)
        #expect(kids.first { $0.name == "Stuff" }?.protectedReason == nil)
        #expect(await m.children(of: s.url.appendingPathComponent("Library")).first?.protectedReason != nil)
    }

    @Test func cancellationStops() async throws {
        let m = SpaceMapper()
        let t = Task { try await m.map(URL(fileURLWithPath: "/usr")) { _ in } }
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(await m.children(of: URL(fileURLWithPath: "/usr")).isEmpty)
    }

    @Test func veryLongPathsAndAccents() async throws {
        let s = try Sandbox()
        let part = String(repeating: "n", count: 200)
        // Build a path longer than PATH_MAX step by step.
        var fd = open(s.path, O_RDONLY)
        for _ in 0..<8 { mkdirat(fd, part, 0o755); let n = openat(fd, part, O_RDONLY); close(fd); fd = n }
        let f = openat(fd, "x.bin", O_CREAT | O_WRONLY, 0o644); let d = [UInt8](repeating: 7, count: 70_000); write(f, d, d.count); fsync(f); close(f); close(fd)
        try s.file("caf\u{e9}/y.bin", bytes: 9000)
        let m = SpaceMapper(); try await m.map(s.url) { _ in }
        let total = try #require(await m.bytes(of: s.url)); #expect(total >= 79_000)
        #expect(await m.children(of: s.url.appendingPathComponent("cafe\u{301}")).count == 1)
        try run("/bin/rm", ["-rf", s.path + "/" + part])
    }

    @Test func volumesIncludeStartupDisk() {
        let v = SpaceMapper().volumes()
        #expect(v.first?.url.path == "/"); #expect(v.allSatisfy { $0.totalBytes >= $0.freeBytes && $0.freeBytes >= 0 })
    }

    @Test(.enabled(if: isLive)) func liveHomeAndDisk() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let home = URL(fileURLWithPath: NSHomeDirectory())
        func footprint() -> Int { var i = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &i) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; return Int(i.ri_phys_footprint) }
        let m = SpaceMapper(), clock = ContinuousClock(), mem = footprint(), reports = Box(0)
        let job = Task { try await m.map(home) { p in
            reports.update { $0 += 1 }
            if p.step.hasPrefix("Waiting") { print("LIVE waiting at", p.currentPath ?? "") }
        } }
        let guardTask = Task { try await Task.sleep(for: .seconds(40)); job.cancel() }
        let t = try await clock.measure { try await job.value }
        guardTask.cancel()
        let kids = await m.children(of: home)
        print("LIVE home \(t) bytes \(kids.reduce(0) { $0 + $1.bytes }) items \(kids.reduce(0) { $0 + $1.itemCount }) reports \(reports.value) memory +\((footprint() - mem) / 1_000_000) MB")
        print("LIVE unreadable first level \(kids.filter(\.isUnreadable).count)")
        for sub in ["Library/Caches", "Library/Developer", "Library/Application Support/Google", "Desktop", ".npm"] {
            let u = home.appendingPathComponent(sub); guard FileManager.default.fileExists(atPath: u.path) else { continue }
            let c = await clock.measure { _ = await m.children(of: u) }
            var ref: Int64 = 0; let dt = try clock.measure { ref = try du(u.path) * 1024 }
            let mine = await m.bytes(of: u) ?? -1
            print("LIVE \(sub) orbit \(mine) du \(ref) diff \(String(format: "%.3f%%", Double(mine - ref) / Double(max(ref, 1)) * 100)) children \(c) du-time \(dt)")
        }
        if ProcessInfo.processInfo.environment["GUARDKIT_DISK"] == "1" {
            let r = URL(fileURLWithPath: "/"), v = try #require(m.volumes().first)
            let job = Task { try await m.map(r) { p in if p.step.hasPrefix("Waiting") { print("LIVE waiting at", p.currentPath ?? "") } } }
            let guardTask = Task { try await Task.sleep(for: .seconds(45)); job.cancel() }
            let t = try await clock.measure { try await job.value }
            guardTask.cancel()
            let top = await m.children(of: r)
            print("LIVE disk \(t) bytes \(top.reduce(0) { $0 + $1.bytes }) volume used \(v.totalBytes - v.freeBytes) items \(top.reduce(0) { $0 + $1.itemCount }) memory +\((footprint() - mem) / 1_000_000) MB")
            for k in top.prefix(5) { print("LIVE   \(k.name) \(k.bytes)") }
        }
    }
}
