import Foundation
@testable import GuardKit
import OrbitCore

/// A temporary folder that is removed when the test ends.
final class Sandbox {
    let url: URL
    init() throws {
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent("guardkit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        url = URL(fileURLWithPath: SpaceMapper.canonical(raw), isDirectory: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    var path: String { url.path }
    @discardableResult func folder(_ p: String) throws -> URL {
        let u = url.appendingPathComponent(p, isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
    }
    @discardableResult func file(_ p: String, _ data: Data) throws -> URL {
        let u = url.appendingPathComponent(p)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u); return u
    }
    @discardableResult func file(_ p: String, _ text: String) throws -> URL { try file(p, Data(text.utf8)) }
    @discardableResult func file(_ p: String, bytes: Int) throws -> URL { try file(p, Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31) })) }
    @discardableResult func plist(_ p: String, _ d: [String: Any]) throws -> URL {
        try file(p, PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0))
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.withLock { v } }
    func update(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}

@discardableResult func run(_ tool: String, _ args: [String]) throws -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardOutput = out; p.standardError = FileHandle.nullDevice
    try p.run()
    let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: d, as: UTF8.self)
}
func du(_ path: String) throws -> Int64 {
    Int64(try run("/usr/bin/du", ["-xskP", path]).split(separator: "\t").first.map(String.init) ?? "") ?? -1
}
let isLive = ProcessInfo.processInfo.environment["GUARDKIT_LIVE"] == "1"
