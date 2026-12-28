import Foundation
import OrbitCore
import Testing
@testable import AppsKit

/// Moves into a folder of the test instead of the real Trash.
private struct UpdateTrasher: Trasher {
    let folder: URL
    func trash(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let to = folder.appendingPathComponent(url.lastPathComponent); try FileManager.default.moveItem(at: url, to: to); return to
    }
}
private final class Steps: @unchecked Sendable { private let lock = NSLock(); private var all: [OrbitUpdateStep] = []; func add(_ s: OrbitUpdateStep) { lock.withLock { all.append(s) } }; var list: [OrbitUpdateStep] { lock.withLock { all } } }

@Suite struct AppUpdaterTests {
    let f: Fixture
    init() throws { f = try Fixture() }

    private func json(_ tag: String, asset: String? = nil, url: String? = nil, digest: String? = nil, size: Int64 = 10, pre: Bool = false) -> Data {
        let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, name = asset ?? "Orbit-\(v).zip"
        var a: [String: Any] = ["name": name, "size": size, "browser_download_url": url ?? AppUpdater.downloads + "\(tag)/\(name)"]; a["digest"] = digest
        return try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "body": "## What is new\n- One", "draft": false, "prerelease": pre, "assets": [a]])
    }
    /// An installed 1.2.0, and a zip with the version to offer.
    private func updater(answer: Data = Data()) throws -> AppUpdater {
        try f.app("Orbit", id: AppUpdater.bundleID, version: "1.2.0")
        var u = AppUpdater(app: f.root.appending(path: "Applications/Orbit.app"))
        u.isDryRun = false; u.trasher = UpdateTrasher(folder: f.root.appending(path: "Trash")); u.fetch = { _ in answer }; u.team = { _ in "ABCDE12345" }; u.isSigned = { _, t in t == "ABCDE12345" }
        return u
    }
    private func offer(_ u: inout AppUpdater, version: String = "1.3.0", inside: String? = nil, id: String = AppUpdater.bundleID, extra: [String: Any] = [:]) async throws -> OrbitUpdate {
        try f.app("Orbit", id: id, in: "Made", version: inside ?? version, extra: extra)
        let zip = f.root.appending(path: "offer.zip"), p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-c", "-k", "--keepParent", f.root.appending(path: "Made/Orbit.app").path, zip.path]; try p.run(); p.waitUntilExit()
        u.load = { _, to, progress in progress(0.5); try FileManager.default.copyItem(at: zip, to: to) }
        let size = try #require(try FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? Int64)
        return OrbitUpdate(version: version, notes: "", page: URL(string: "https://example.invalid")!, download: URL(string: "https://example.invalid/a.zip"), bytes: size, sha256: try AppUpdater.sum(zip))
    }
    private func installed() -> String? { AppUpdater.info(f.root.appending(path: "Applications/Orbit.app"))["CFBundleShortVersionString"] as? String }
    private func trashed() -> Bool { FileManager.default.fileExists(atPath: f.root.appending(path: "Trash/Orbit.app").path) }

    @Test func offersOnlyNewerVersions() async throws {
        let sum = String(repeating: "ab", count: 32), new = try #require(try await updater(answer: json("v1.10.0", digest: "sha256:" + sum)).latest())
        #expect(new.version == "1.10.0" && new.sha256 == sum && new.bytes == 10 && new.download?.lastPathComponent == "Orbit-1.10.0.zip" && new.page.absoluteString.hasSuffix("/tag/v1.10.0"))
        for old in ["v1.2.0", "v1.1.9", "v1.0.0"] { #expect(try await updater(answer: json(old)).latest() == nil) }
        #expect(try await updater(answer: json("v2.0.0", pre: true)).latest() == nil)
    }
    @Test func doesNotTrustOddAnswers() async throws {
        // A link to another place or another file is shown as a release without a download.
        #expect(try await updater(answer: json("v2.0.0", url: "https://example.invalid/Orbit-2.0.0.zip")).latest()?.download == nil)
        #expect(try await updater(answer: json("v2.0.0", asset: "Other.zip")).latest()?.download == nil)
        for bad in [Data("no".utf8), json("v2/../x"), json("latest")] { await #expect(throws: OrbitUpdateError.self) { try await updater(answer: bad).latest() } }
        var u = try updater(); u.fetch = { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: OrbitUpdateError("This Mac is not connected to the internet.")) { try await u.latest() }
    }
    @Test func replacesTheAppAndKeepsTheOldOne() async throws {
        var u = try updater(); let o = try await offer(&u), steps = Steps()
        try await u.install(o, mayReplace: { nil }) { steps.add($0) }
        #expect(installed() == "1.3.0" && trashed() && steps.list == [.downloading(0), .downloading(0.5), .checking, .installing])
    }
    @Test func changesNothingWhenACheckFails() async throws {
        func fails(_ change: (inout AppUpdater, inout OrbitUpdate) -> Void, inside: String? = nil, id: String = AppUpdater.bundleID, extra: [String: Any] = [:], wait: String? = nil) async throws {
            var u = try updater(), o = try await offer(&u, inside: inside, id: id, extra: extra); change(&u, &o)
            await #expect(throws: OrbitUpdateError.self) { try await u.install(o, mayReplace: { wait }) { _ in } }
            #expect(installed() == "1.2.0" && !trashed())
            try FileManager.default.removeItem(at: f.root.appending(path: "offer.zip"))
        }
        func with(_ o: OrbitUpdate, bytes: Int64? = nil, sum: String? = nil) -> OrbitUpdate { OrbitUpdate(version: o.version, notes: "", page: o.page, download: o.download, bytes: bytes ?? o.bytes, sha256: sum ?? o.sha256) }
        try await fails { $1 = with($1, bytes: 3) }
        try await fails { $1 = with($1, sum: "00") }
        try await fails { u, _ in u.isSigned = { _, _ in false } }
        try await fails { u, _ in u.team = { _ in nil } }
        try await fails { u, _ in u.isDryRun = true }
        try await fails { u, _ in u.load = { _, _, _ in throw URLError(.networkConnectionLost) } }
        try await fails({ _, _ in }, inside: "1.1.0")
        try await fails({ _, _ in }, id: "com.example.other")
        try await fails({ _, _ in }, extra: ["LSMinimumSystemVersion": "99.0"])
        try await fails({ _, _ in }, wait: "A backup is running.")
    }
    @Test func putsTheOldOneBack() async throws {
        // Something takes the place of the app right after it went to the Trash.
        struct Blocking: Trasher { let inner: UpdateTrasher; func trash(_ u: URL) throws -> URL { let t = try inner.trash(u); try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: u.deletingLastPathComponent().path); return t } }
        var u = try updater(); let o = try await offer(&u), folder = f.root.appending(path: "Applications")
        u.trasher = Blocking(inner: UpdateTrasher(folder: f.root.appending(path: "Trash")))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        // Neither can be placed here, so the message has to say where the old one is.
        do { try await u.install(o, mayReplace: { nil }) { _ in }; Issue.record("installed") } catch let e as OrbitUpdateError { #expect(e.message.contains("Trash") && trashed()) }
    }
    @Test func anUnsignedAppIsRefused() throws {
        try f.app("Orbit", id: AppUpdater.bundleID)
        #expect(!AppUpdater.isSigned(f.root.appending(path: "Applications/Orbit.app"), team: "ABCDE12345") && !AppUpdater.isSigned(URL(fileURLWithPath: "/System/Applications/Calculator.app"), team: "x\" or true"))
    }

    /// The real releases page and a real download, only when asked with ORBIT_UPDATE_NET=1. Nothing is installed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ORBIT_UPDATE_NET"] == "1")) func realRelease() async throws {
        try f.app("Orbit", id: AppUpdater.bundleID, version: "0.1")
        let u = AppUpdater(app: f.root.appending(path: "Applications/Orbit.app")), new = try #require(try await u.latest()), to = f.root.appending(path: "net.zip"), steps = Steps()
        try await u.load(try #require(new.download), to) { steps.add(.downloading($0)) }
        #expect(try AppUpdater.sum(to) == new.sha256 && steps.list.last == .downloading(1))
    }

    /// Real signed builds, only when their paths are given. Works on copies: ORBIT_UPDATE_ZIP, ORBIT_UPDATE_OLD (an app) and ORBIT_UPDATE_VERSION.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ORBIT_UPDATE_ZIP"] != nil)) func realBuilds() async throws {
        let env = ProcessInfo.processInfo.environment, zip = URL(fileURLWithPath: env["ORBIT_UPDATE_ZIP"]!), app = f.root.appending(path: "Real/Orbit.app"); try f.dir("Real")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: env["ORBIT_UPDATE_OLD"]!), to: app)
        var u = AppUpdater(app: app); u.isDryRun = false; u.trasher = UpdateTrasher(folder: f.root.appending(path: "Trash")); u.load = { _, to, _ in try FileManager.default.copyItem(at: zip, to: to) }
        let size = try #require(try FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? Int64), team = try #require(u.team(app))
        try await u.install(OrbitUpdate(version: env["ORBIT_UPDATE_VERSION"]!, notes: "", page: zip, download: zip, bytes: size, sha256: try AppUpdater.sum(zip)), mayReplace: { nil }) { _ in }
        #expect(AppUpdater.info(app)["CFBundleShortVersionString"] as? String == env["ORBIT_UPDATE_VERSION"] && AppUpdater.isSigned(app, team: team) && !AppUpdater.isSigned(app, team: "ABCDE12345") && trashed())
        // One changed file breaks the signature.
        try Data("x".utf8).write(to: app.appendingPathComponent("Contents/Resources/extra.txt")); #expect(!AppUpdater.isSigned(app, team: team))
    }
}
