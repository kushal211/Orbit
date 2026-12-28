import Foundation
import Testing
@testable import OrbitCore
@testable import CleanupKit

/// A throwaway home folder. Only this folder is ever changed by the tests.
final class TempHome: @unchecked Sendable {
    let root: URL, home: URL, trash: URL
    init() throws {
        root = URL(fileURLWithPath: realpathString(FileManager.default.temporaryDirectory.path)).appendingPathComponent("cleanupkit-\(UUID().uuidString)")
        home = root.appendingPathComponent("home"); trash = root.appendingPathComponent("removed")
        for u in [home, trash] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func file(_ path: String, _ data: Data) throws -> URL {
        let u = home.sub(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
        return u
    }
    @discardableResult
    func file(_ path: String, bytes: Int = 200_000, seed: UInt8 = 1) throws -> URL { try file(path, Self.data(bytes, seed)) }
    static func data(_ n: Int, _ seed: UInt8) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) ^ seed }) }

    func age(_ u: URL, days: Double) throws {
        let d = Date().addingTimeInterval(-days * 86_400)
        try FileManager.default.setAttributes([.creationDate: d, .modificationDate: d], ofItemAtPath: u.path)
        var times = [timeval(tv_sec: Int(d.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(d.timeIntervalSince1970), tv_usec: 0)]
        utimes(u.path, &times)
    }
    func exists(_ path: String) -> Bool { FS.exists(home.sub(path)) }
    var policy: RemovalPolicy { RemovalPolicy(home: home.path) }
    func remover(dryRun: Bool = false) -> SafeRemover { SafeRemover(policy: policy, trasher: FolderTrasher(folder: trash), dryRun: dryRun) }

    func cleanup(apps: [KnownApp] = [], running: [String] = [], ids: Set<String> = [], policy: RemovalPolicy? = nil, emptyTrash: @escaping @Sendable () async throws -> Void = {}) -> CleanupEngine {
        CleanupEngine(policy: policy ?? self.policy, home: home, appIndex: { AppIndex(apps: apps) }, runningPrograms: { RunningPrograms(paths: running, bundleIDs: ids) }, emptyTrash: emptyTrash)
    }
}
private func realpathString(_ p: String) -> String { FS.real(p) ?? p }

struct FolderTrasher: Trasher {
    let folder: URL
    func trash(_ url: URL) throws -> URL {
        let to = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: to)
        return to
    }
}

extension ScanReport {
    func group(_ id: String) -> ScanGroup? { groups.first { $0.id == id } }
    var allPaths: [PathEntry] { groups.flatMap(\.items).flatMap(\.paths) }
    func path(endingWith s: String) -> PathEntry? { allPaths.first { $0.url.path.hasSuffix(s) } }
}
func app(_ name: String, _ id: String) -> KnownApp { KnownApp(id: id, name: name, url: URL(fileURLWithPath: "/Applications/\(name).app")) }
