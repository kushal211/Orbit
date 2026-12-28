import Foundation
import Testing
@testable import AppsKit
import OrbitCore

/// A pretend Mac in a new temporary folder. It only ever deletes that folder.
final class Fixture: @unchecked Sendable {
    let root: URL
    var env: AppsEnvironment
    var signatures: [String: Signing] = [:]
    var home: URL { root.appending(path: "Home") }
    var library: URL { root.appending(path: "Library") }
    var policy: RemovalPolicy { RemovalPolicy(home: home.path, extraAllowedRoots: [root.path]) }
    var engine: AppsEngine { AppsEngine(environment: env, policy: policy) }

    init() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "AppsKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: Paths.real(base.path), isDirectory: true)
        env = .isolated(root: root)
        for d in ["Applications", "SystemApplications", "Home/Library/Application Support", "Library"] { try dir(d) }
        env.signing = { [unowned self] u in self.signatures[u.path] ?? Signing() }
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func dir(_ p: String) throws { try FileManager.default.createDirectory(at: root.appending(path: p), withIntermediateDirectories: true) }
    @discardableResult func file(_ p: String, _ data: Data = Data("x".utf8)) throws -> URL {
        let u = root.appending(path: p)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
        return u
    }
    @discardableResult func plist(_ p: String, _ d: [String: Any]) throws -> URL {
        try file(p, PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0))
    }
    func age(_ p: String, days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)], ofItemAtPath: root.appending(path: p).path)
    }
    @discardableResult func app(_ name: String, id: String?, in folder: String = "Applications", version: String = "1.0", team: String? = nil, groups: [String] = [],
                                kind: Signing.Kind = .developer, extra: [String: Any] = [:]) throws -> InstalledApp {
        let path = "\(folder)/\(name).app"
        var info: [String: Any] = ["CFBundleExecutable": name, "CFBundleName": name, "CFBundleShortVersionString": version, "CFBundleVersion": version]
        info["CFBundleIdentifier"] = id
        info.merge(extra) { $1 }
        try plist(path + "/Contents/Info.plist", info)
        try file(path + "/Contents/MacOS/\(name)")
        let u = root.appending(path: path)
        signatures[u.path] = Signing(kind: kind, team: team, groups: groups)
        return InstalledApp(name: name, bundleID: id, version: version, url: u, appBytes: 0, lastOpened: nil, source: .identifiedDeveloper, isRunning: false, protectedReason: nil)
    }
    func part(_ app: InstalledApp, _ path: String, id: String, team: String? = nil) throws {
        let u = app.url.appending(path: path), rel = String(u.path.dropFirst(root.path.count + 1))
        try plist(rel + "/Contents/Info.plist", ["CFBundleIdentifier": id, "CFBundleExecutable": "x"])
        signatures[u.path] = Signing(kind: .developer, team: team)
    }
}

extension ScanItem {
    func at(_ tail: String) -> PathEntry? { paths.first { $0.url.path.hasSuffix("/" + tail) } }
    var ticked: Set<String> { Set(paths.filter(\.isSelected).map(\.url.lastPathComponent)) }
}
