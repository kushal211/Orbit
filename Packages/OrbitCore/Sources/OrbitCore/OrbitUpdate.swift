import Foundation

/// A newer version of Orbit that was published.
public struct OrbitUpdate: Sendable, Equatable {
    public let version: String, notes: String, page: URL
    /// The zip with the app. Nil when the release has none.
    public let download: URL?
    public let bytes: Int64
    /// The checksum that GitHub lists for the zip.
    public let sha256: String?
    public init(version: String, notes: String, page: URL, download: URL?, bytes: Int64, sha256: String?) {
        self.version = version; self.notes = notes; self.page = page; self.download = download; self.bytes = bytes; self.sha256 = sha256
    }
}
public enum OrbitUpdateStep: Sendable, Equatable { case downloading(Double), checking, installing }
public struct OrbitUpdateError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Finds and installs newer versions of Orbit itself.
public protocol OrbitUpdating: Sendable {
    /// The installed version, such as "1.3.0".
    var current: String { get }
    /// Nil when nothing newer is published.
    func latest() async throws -> OrbitUpdate?
    /// Why this copy cannot replace itself. Nil when it can.
    func obstacle() async -> String?
    /// Downloads, checks and puts the new version in place. `mayReplace` is asked right before the change and returns a reason to wait.
    /// The running app stays the old one until it is opened again.
    func install(_ u: OrbitUpdate, mayReplace: @escaping @Sendable () async -> String?, progress: @escaping @Sendable (OrbitUpdateStep) -> Void) async throws
}
