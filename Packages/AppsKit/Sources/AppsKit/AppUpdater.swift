import CryptoKit
import Foundation
import OrbitCore
import Security

/// Updates Orbit from its releases on GitHub. A download is used only if its signature comes from the same developer as the installed app.
public struct AppUpdater: OrbitUpdating {
    public static let bundleID = "com.kushal.orbit.app"
    static let feed = URL(string: "https://api.github.com/repos/kushal211/Orbit/releases/latest")!
    static let downloads = "https://github.com/kushal211/Orbit/releases/download/"
    static let limit: Int64 = 300_000_000

    let app: URL
    public let current: String
    var isDryRun = Orbit.isDryRun
    var trasher: Trasher = SystemTrasher()
    var fetch: @Sendable (URL) async throws -> Data = { try await Web.shared.get($0) }
    var load: @Sendable (URL, URL, @escaping @Sendable (Double) -> Void) async throws -> Void = { try await FileLoader.load($0, to: $1, limit: AppUpdater.limit, progress: $2) }
    var team: @Sendable (URL) -> String? = { let s = Signing.read($0); return s.kind == .developer ? s.team : nil }
    var isSigned: @Sendable (URL, String) -> Bool = { AppUpdater.isSigned($0, team: $1) }

    /// `app` is the installed copy that gets replaced.
    public init(app: URL = Bundle.main.bundleURL) {
        self.app = app.standardizedFileURL
        current = Self.info(app)["CFBundleShortVersionString"] as? String ?? ""
    }
    /// Read from disk, because Bundle keeps what it read first.
    static func info(_ app: URL) -> [String: Any] {
        (try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
    }

    // MARK: Looking

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String, size: Int64, browser_download_url: String, digest: String? }
        let tag_name: String, body: String?, draft: Bool?, prerelease: Bool?, assets: [Asset]
    }
    public func latest() async throws -> OrbitUpdate? {
        let r: Release
        do { r = try JSONDecoder().decode(Release.self, from: try await fetch(Self.feed)) }
        catch let e as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dataNotAllowed].contains(e.code) { throw OrbitUpdateError("This Mac is not connected to the internet.") }
        catch is CancellationError { throw CancellationError() }
        catch { throw OrbitUpdateError("GitHub did not give a usable answer. Try again later.") }
        guard r.draft != true, r.prerelease != true else { return nil }
        let v = r.tag_name.hasPrefix("v") ? String(r.tag_name.dropFirst()) : r.tag_name
        // The version becomes part of a link and of texts, so only plain ones are taken.
        guard v.range(of: #"^\d+(\.\d+){1,3}$"#, options: .regularExpression) != nil else { throw OrbitUpdateError("The newest release has a version that Orbit cannot read.") }
        guard !current.isEmpty, Version.isNewer(v, than: current) else { return nil }
        let a = r.assets.first { $0.name == "Orbit-\(v).zip" && $0.browser_download_url.hasPrefix(Self.downloads) && $0.size > 0 && $0.size <= Self.limit }
        let sum = a?.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)).lowercased() : nil }
        return OrbitUpdate(version: v, notes: r.body ?? "", page: URL(string: "https://github.com/kushal211/Orbit/releases/tag/v\(v)")!, download: a.flatMap { URL(string: $0.browser_download_url) }, bytes: a?.size ?? 0, sha256: sum)
    }

    // MARK: Installing

    public func obstacle() async -> String? {
        if isDryRun { return "This is a test run, so nothing is installed." }
        if app.pathExtension != "app" { return "This copy of Orbit is not an app, so it cannot update itself." }
        if app.path.contains("/AppTranslocation/") { return "Move Orbit to the Applications folder first. Then it can update itself." }
        if team(app) == nil { return "This copy is not signed with a developer certificate, so Orbit cannot check that an update comes from the same developer." }
        if access(app.deletingLastPathComponent().path, W_OK) != 0 || access(app.path, W_OK) != 0 { return "Your account may not change the folder that Orbit is in." }
        return nil
    }

    public func install(_ u: OrbitUpdate, mayReplace: @escaping @Sendable () async -> String?, progress: @escaping @Sendable (OrbitUpdateStep) -> Void) async throws {
        if let why = await obstacle() { throw OrbitUpdateError(why) }
        guard let from = u.download, let team = team(app) else { throw OrbitUpdateError("This release has no download that Orbit can install.") }
        let fm = FileManager.default
        // On the same disk as the app, so the last step is a plain move.
        let work: URL
        do { work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) } catch { throw OrbitUpdateError("There is no room to unpack the update. \(error.localizedDescription)") }
        defer { try? fm.removeItem(at: work) }

        let zip = work.appendingPathComponent("Orbit.zip"), out = work.appendingPathComponent("new")
        progress(.downloading(0))
        do { try await load(from, zip) { progress(.downloading($0)) } }
        catch { try Task.checkCancellation(); throw OrbitUpdateError("The download stopped before it was complete. Nothing was changed.") }
        try Task.checkCancellation()

        progress(.checking)
        let size = (try? fm.attributesOfItem(atPath: zip.path)[.size] as? Int64) ?? -1
        guard size == u.bytes, try u.sha256 == nil || u.sha256 == Self.sum(zip) else { throw OrbitUpdateError("The download does not match the file on GitHub. Nothing was changed.") }
        guard await Self.unpack(zip, to: out) else { throw OrbitUpdateError("The download could not be unpacked. Nothing was changed.") }
        let new = out.appendingPathComponent("Orbit.app")
        var s = stat()
        guard lstat(new.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, isSigned(new, team) else { throw OrbitUpdateError("The download is not signed by the developer of this copy. Nothing was changed.") }
        let info = Self.info(new)
        guard info["CFBundleIdentifier"] as? String == Self.bundleID, info["CFBundleShortVersionString"] as? String == u.version else { throw OrbitUpdateError("The download holds a different version than the release says. Nothing was changed.") }
        if let min = info["LSMinimumSystemVersion"] as? String {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            if Version.isNewer(min, than: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)") { throw OrbitUpdateError("Version \(u.version) needs macOS \(min) or later. Nothing was changed.") }
        }
        try Task.checkCancellation()
        if let why = await mayReplace() { throw OrbitUpdateError(why) }
        try Task.checkCancellation()

        progress(.installing)
        let old: URL
        do { old = try trasher.trash(app) } catch { throw OrbitUpdateError("The current version could not be moved to the Trash. Nothing was changed. \(error.localizedDescription)") }
        do { try fm.moveItem(at: new, to: app) } catch {
            do { try fm.moveItem(at: old, to: app) } catch { throw OrbitUpdateError("The new version could not be put in place, and the current one is now in the Trash. Drag it back to \(app.deletingLastPathComponent().path).") }
            throw OrbitUpdateError("The new version could not be put in place. The current one is back. \(error.localizedDescription)")
        }
    }

    static func sum(_ file: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
        var sha = SHA256()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { sha.update(data: d) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func unpack(_ zip: URL, to folder: URL) async -> Bool {
        await withCheckedContinuation { c in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-x", "-k", zip.path, folder.path]
            p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            p.terminationHandler = { c.resume(returning: $0.terminationStatus == 0) }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(returning: false) }
        }
    }
    /// Reads every file of the app and of the app inside it, and asks for a Developer ID certificate of this team.
    static func isSigned(_ app: URL, team: String) -> Bool {
        guard team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return false }
        let text = "anchor apple generic and identifier \"\(bundleID)\" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(team)\""
        var code: SecStaticCode?, rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code, SecRequirementCreateWithString(text as CFString, [], &rule) == errSecSuccess, let rule else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate), rule) == errSecSuccess
    }
}

/// One larger download over https, straight to a file, with progress and a size limit.
final class FileLoader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let target: URL, limit: Int64, progress: @Sendable (Double) -> Void
    private var done: CheckedContinuation<Void, Error>?, problem: Error?
    private init(_ target: URL, _ limit: Int64, _ progress: @escaping @Sendable (Double) -> Void) { self.target = target; self.limit = limit; self.progress = progress }

    static func load(_ url: URL, to target: URL, limit: Int64, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard url.scheme?.lowercased() == "https" else { throw URLError(.appTransportSecurityRequiresSecureConnection) }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = 1800; c.httpShouldSetCookies = false; c.httpCookieAcceptPolicy = .never
        c.httpAdditionalHeaders = ["User-Agent": "Orbit"]
        let me = FileLoader(target, limit, progress), session = URLSession(configuration: c, delegate: me, delegateQueue: nil), task = session.downloadTask(with: url)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in me.done = k; task.resume() }
        } onCancel: { task.cancel() }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest) async -> URLRequest? { q.url?.scheme?.lowercased() == "https" ? q : nil }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData n: Int64, totalBytesWritten sum: Int64, totalBytesExpectedToWrite all: Int64) {
        if sum > limit || all > limit { problem = URLError(.dataLengthExceedsMaximum); t.cancel() } else if all > 0 { progress(min(Double(sum) / Double(all), 1)) }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo file: URL) {
        guard (t.response as? HTTPURLResponse)?.statusCode == 200 else { problem = URLError(.badServerResponse); return }
        do { try FileManager.default.moveItem(at: file, to: target) } catch { problem = error }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        if let e = problem ?? e { done?.resume(throwing: e) } else { done?.resume() }
        done = nil
    }
}
