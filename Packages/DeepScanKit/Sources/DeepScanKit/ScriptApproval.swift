import CryptoKit
import Foundation

public enum ApprovalError: LocalizedError, Equatable {
    case unreadable, wrongKind, writableByOthers
    public var errorDescription: String? {
        switch self {
        case .unreadable: "This file cannot be read as a script."
        case .wrongKind: "This does not look like the malware script. It has to support --scan, --clean and --dry-run."
        case .writableByOthers: "Other users of this Mac can change this file, so Orbit will not run it. Change its permissions first."
        }
    }
}

/// The exact script the user agreed to run, with the Gradle guard file that a clean installs from its folder.
struct ScriptApproval: Codable, Equatable {
    static let key = "deep.script"
    static let maximumBytes = 5_000_000

    var path: String, hash: String
    /// Nil when there was no guard file at the time of approval.
    var guardHash: String?
    var date: Date
    var url: URL { URL(fileURLWithPath: path) }

    static func guardURL(for script: URL) -> URL { script.deletingLastPathComponent().appendingPathComponent("gradle/block-build-script-injection.gradle") }

    /// Reads the file and never runs it.
    init(approving file: URL, date: Date = Date()) throws {
        let u = file.resolvingSymlinksInPath()
        guard let data = Self.contents(u), let text = String(data: data, encoding: .utf8) else { throw ApprovalError.unreadable }
        guard ["--scan", "--clean", "--dry-run"].allSatisfy(text.contains) else { throw ApprovalError.wrongKind }
        guard let mode = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.posixPermissions] as? Int, mode & 0o022 == 0 else { throw ApprovalError.writableByOthers }
        path = u.path; hash = Self.hash(data); guardHash = Self.contents(Self.guardURL(for: u)).map(Self.hash); self.date = date
    }

    enum Match { case same, changed, missing }
    func check() -> Match {
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        guard let d = Self.contents(url), Self.hash(d) == hash else { return .changed }
        let g = Self.guardURL(for: url)
        if let guardHash { return Self.contents(g).map(Self.hash) == guardHash ? .same : .changed }
        return FileManager.default.fileExists(atPath: g.path) ? .changed : .same
    }

    static func load(_ d: UserDefaults) -> ScriptApproval? { d.data(forKey: key).flatMap { try? JSONDecoder().decode(ScriptApproval.self, from: $0) } }
    func save(_ d: UserDefaults) { d.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    private static func contents(_ u: URL) -> Data? {
        guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true, let n = v.fileSize, n > 0, n <= maximumBytes else { return nil }
        return try? Data(contentsOf: u)
    }
    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
}
