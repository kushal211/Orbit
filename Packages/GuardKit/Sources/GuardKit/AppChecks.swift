import Foundation
import OrbitCore

/// Looks at installed apps for a missing signature and for signs that the app was changed by someone else.
struct AppCheck: Sendable {
    let locations: GuardLocations, entries: EntryBuilder

    struct Finding: Sendable { let path: String, severity: Severity, reasons: [String] }
    struct Result: Sendable { var findings: [Finding] = [], checked = 0, unreadable = 0 }

    func run(progress: @escaping @Sendable (String) -> Void) async throws -> Result {
        let apps = await offload { self.apps() }
        let all = try await inParallel(apps) { path in
            await offload { progress(path); return Self.assess(path) }
        }
        return Result(findings: all.compactMap(\.finding), checked: apps.count, unreadable: all.filter(\.unreadable).count)
    }

    func apps() -> [String] {
        var out: [String] = []
        func walk(_ folder: String, _ depth: Int) {
            for n in Disk.names(folder) ?? [] where !n.hasPrefix(".") {
                let p = folder + "/" + n
                var s = stat()
                guard lstat(p, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, s.st_flags & DirectoryReader.datalessFlag == 0 else { continue }
                if n.lowercased().hasSuffix(".app") { out.append(p) } else if depth < 2, !n.contains(".") || n.hasSuffix(".localized") { walk(p, depth + 1) }
            }
        }
        for f in locations.appFolders { walk(f, 0) }
        return out
    }

    struct Assessment: Sendable { var finding: Finding?, unreadable = false }

    static func assess(_ path: String) -> Assessment {
        var bundle = path
        // iPhone and iPad apps sit inside a wrapper folder.
        if let inner = Disk.names(path + "/Wrapper")?.first(where: { $0.hasSuffix(".app") }) { bundle = path + "/Wrapper/" + inner }
        let info = Disk.plist(bundle + "/Contents/Info.plist") ?? Disk.plist(bundle + "/Info.plist") ?? [:]
        // Small launchers that Chrome and similar browsers create for web apps.
        if info["CrAppModeShortcutID"] != nil { return Assessment() }
        func finding(_ v: Severity, _ r: [String]) -> Assessment { Assessment(finding: Finding(path: path, severity: v, reasons: r)) }
        let executable = (info["CFBundleExecutable"] as? String).map { bundle + "/Contents/MacOS/" + $0 }
        // A launcher whose program is a link to a tool elsewhere. The tool's own signature is the one that counts.
        if let executable, let real = realPath(executable), let base = realPath(bundle), !real.hasPrefix(base + "/") {
            guard let t = CodeSignature.read(real) else { return Assessment(unreadable: true) }
            return t.isIdentified ? Assessment() : finding(.check, ["It only starts another program, which has no confirmed developer: \(real)."])
        }
        guard let s = CodeSignature.read(bundle) else { return Assessment(unreadable: true) }
        if s.kind == .apple || s.kind == .appStore, s.problem == nil { return Assessment() }
        if s.problem == .revoked { return finding(.check, ["Apple withdrew the certificate that signed this app."]) }

        let id = info["CFBundleIdentifier"] as? String
        let libraries = executable.flatMap { e in MachO(path: e)?.resolvedLibraries(executable: e) } ?? []

        if s.kind == .developerID, s.problem == nil {
            // A valid signature covers the list of libraries, but a library file could still have been swapped.
            let foreign = libraries.filter { $0.hasPrefix(bundle + "/") }.filter { lib in
                guard let l = CodeSignature.read(lib) else { return false }
                return l.kind != .apple && l.team != s.team
            }
            // Some honest apps ship such libraries. Only a broken seal shows that the file came later.
            guard !foreign.isEmpty, CodeSignature.contentsWereChanged(bundle) else { return Assessment() }
            return finding(.modified, ["It loads code that its developer did not sign: \(names(foreign)). The app was changed after its release."])
        }

        var evidence: [String] = []
        if let v = Vendor.of(id) { evidence.append("It says it is made by \(v.name), but it does not carry \(v.name)'s signature. Someone changed the app after its release.") }
        else if let team = originalTeam(bundle, id: id) {
            evidence.append("Parts of it are still signed by its developer (\(team)), but the app itself is not. Someone changed the app after its release.")
        }
        let odd = libraries.filter { lib in
            let n = (lib as NSString).lastPathComponent.lowercased()
            return injectorNames.contains { n.contains($0) } || Disk.isTemporary(lib) || lib.hasPrefix("/Users/Shared/")
                || !lib.hasPrefix(bundle + "/") && Disk.isInHiddenFolder(lib)
        }
        if !odd.isEmpty { evidence.append("It loads added code: \(names(odd)).") }
        else if !evidence.isEmpty {
            let added = libraries.filter { $0.hasPrefix(bundle + "/") && !$0.contains(".framework/") && !$0.contains("/libswift") }.filter { !(CodeSignature.read($0)?.isIdentified ?? true) }
            if !added.isEmpty { evidence.append("It loads libraries without a developer signature: \(names(added)).") }
        }
        if !evidence.isEmpty { return finding(.modified, evidence + ["Pirated copies are often made this way, and they can carry hidden code. If you did not expect this, reinstall it from its developer."]) }
        if s.problem == .changed { return finding(.check, ["The app was changed after it was signed. A failed update can cause this too."]) }
        if Vendor.isMadeLocally(id) { return Assessment() }
        return finding(.check, [s.kind == .other ? "It is signed by \(s.signer.map { "\u{201C}\($0)\u{201D}" } ?? "someone"), which is not a developer that Apple has confirmed." : "It has no developer signature, so its maker cannot be confirmed. This is normal for apps you built yourself and some free apps."])
    }

    private static func realPath(_ p: String) -> String? {
        guard let r = realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
    private static let injectorNames = ["cydiasubstrate", "libsubstrate", "ellekit", "libdobby", "insert_dylib", "insertdylib", "injectlib", "91qiuchenly"]
    private static func names(_ paths: [String]) -> String { Array(Set(paths.map { ($0 as NSString).lastPathComponent })).sorted().prefix(3).joined(separator: ", ") }

    /// The developer that signed helpers belonging to this same app, when the app itself lost its signature.
    private static func originalTeam(_ bundle: String, id: String?) -> String? {
        guard let id = id?.lowercased(), id.split(separator: ".").count >= 3 else { return nil }
        for folder in ["Frameworks", "XPCServices", "PlugIns", "Helpers", "Library/LoginItems", "Library/LaunchServices"] {
            let base = bundle + "/Contents/" + folder
            for n in (Disk.names(base) ?? []).prefix(60) {
                let p = base + "/" + n
                let inner = (Disk.plist(p + "/Contents/Info.plist") ?? Disk.plist(p + "/Resources/Info.plist"))?["CFBundleIdentifier"] as? String ?? n
                guard inner.lowercased().hasPrefix(id), let s = CodeSignature.read(p), s.kind == .developerID, let team = s.team else { continue }
                return s.signer.map { $0.replacingOccurrences(of: "Developer ID Application: ", with: "") } ?? team
            }
        }
        return nil
    }
}

/// Checks apps, installers, disk images, programs and scripts in Downloads.
struct DownloadCheck: Sendable {
    let locations: GuardLocations
    enum Kind: Sendable { case app, installer, diskImage, script, program, profile }
    struct Candidate: Sendable { let path: String, kind: Kind }
    struct Finding: Sendable { let path: String, family: ThreatFamily?, reasons: [String], origin: DownloadOrigin? }
    struct Result: Sendable { var findings: [Finding] = [], checked = 0, unreadable = false, archives = 0, cloudOnly = 0, wasCut = false, unverified = 0 }

    private static let scripts: Set<String> = ["sh", "bash", "zsh", "command", "tool", "scpt", "applescript", "py", "rb", "pl", "terminal"]
    private static let archives: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"]

    func run(progress: @escaping @Sendable (String) -> Void) async throws -> Result {
        var (list, result) = await offload { self.collect() }
        result.checked = list.count
        let all = try await inParallel(list) { c in progress(c.path); return await assess(c) }
        result.findings = all.compactMap(\.finding)
        result.unverified = all.filter(\.unverified).count
        return result
    }

    func collect() -> ([Candidate], Result) {
        var out: [Candidate] = [], r = Result(), seen = 0
        func walk(_ folder: String, _ depth: Int) {
            guard let names = Disk.names(folder) else { if depth == 0 { r.unreadable = true }; return }
            for n in names where !n.hasPrefix(".") {
                seen += 1
                if seen > 20_000 { r.wasCut = true; return }
                let p = folder + "/" + n, ext = (n as NSString).pathExtension.lowercased()
                var s = stat()
                guard lstat(p, &s) == 0 else { continue }
                // Reading a file that is only in iCloud would download it.
                if s.st_flags & DirectoryReader.datalessFlag != 0 { r.cloudOnly += 1; continue }
                switch s.st_mode & S_IFMT {
                case S_IFDIR:
                    if ext == "app" { out.append(.init(path: p, kind: .app)) }
                    else if ext == "pkg" || ext == "mpkg" { out.append(.init(path: p, kind: .installer)) }
                    else if depth < 2, n != "node_modules" { walk(p, depth + 1) }
                case S_IFREG:
                    if ext == "pkg" || ext == "mpkg" { out.append(.init(path: p, kind: .installer)) }
                    else if ext == "dmg" { out.append(.init(path: p, kind: .diskImage)) }
                    else if ext == "mobileconfig" { out.append(.init(path: p, kind: .profile)) }
                    else if Self.scripts.contains(ext) { out.append(.init(path: p, kind: .script)) }
                    else if Self.archives.contains(ext) { r.archives += 1 }
                    // Programs built on this Mac have no download record and are left out.
                    else if s.st_mode & 0o111 != 0, Disk.attribute("com.apple.quarantine", p) != nil, MachO.isMachO(p) { out.append(.init(path: p, kind: .program)) }
                default: break
                }
            }
        }
        walk(locations.downloads, 0)
        return (out, r)
    }

    struct Assessment: Sendable { var finding: Finding?, unverified = false }

    func assess(_ c: Candidate) async -> Assessment {
        var reasons: [String] = [], family: ThreatFamily?, unverified = false
        switch c.kind {
        case .script:
            guard let d = Disk.head(c.path, 200_000) else { return Assessment(unverified: true) }
            reasons = ScriptRules.reasons(String(decoding: d, as: UTF8.self))
        case .profile: reasons = ["This is a configuration profile. Opening it can change network, security and browser settings. Install it only if you asked for it."]
        case .installer:
            guard let r = await Tool.run("/usr/sbin/pkgutil", ["--check-signature", c.path], timeout: 30), !r.timedOut else { return Assessment(unverified: true) }
            let verdict = Self.installerVerdict(r.output)
            reasons = verdict.reasons; family = ThreatFamily.matching(team: verdict.team)
            // The offline answer can miss a notarization that is not attached to the file, so ask Gatekeeper before saying so.
            if verdict.needsGatekeeper { reasons = await gatekeeper(c, unverified: &unverified) }
        case .app, .program, .diskImage:
            guard let s = await offload({ CodeSignature.read(c.path) }) else { return Assessment(unverified: true) }
            family = ThreatFamily.matching(team: s.team)
            let thing = c.kind == .diskImage ? "disk image" : c.kind == .app ? "app" : "program"
            switch (s.problem, s.kind) {
            case (.revoked, _): reasons = ["Apple withdrew the certificate that signed this \(thing)."]
            case (.changed, _): reasons = ["This \(thing) was changed after it was signed."]
            case (_, .unsigned), (_, .adHoc):
                reasons = [c.kind == .diskImage ? "This disk image has no signature, so its maker cannot be confirmed. Many free apps come like this. Its contents were not opened."
                                                : "This \(thing) has no developer signature, so its maker cannot be confirmed."]
            case (_, .other): reasons = ["This \(thing) is signed by someone Apple does not know."]
            case (_, .developerID) where !s.isNotarized && c.kind != .diskImage: reasons = await gatekeeper(c, unverified: &unverified)
            default: break
            }
        }
        let name = (c.path as NSString).lastPathComponent.lowercased()
        if name.contains("flash"), name.contains("player"), c.kind == .app || c.kind == .installer || c.kind == .diskImage {
            reasons.append("Flash Player ended in 2020. Files that offer to install it are often a disguise for adware.")
        }
        guard family != nil || !reasons.isEmpty else { return Assessment(unverified: unverified) }
        return Assessment(finding: Finding(path: c.path, family: family, reasons: reasons, origin: DownloadOrigin.read(c.path)), unverified: unverified)
    }

    /// Asks macOS whether it would open the file. This only reads.
    private func gatekeeper(_ c: Candidate, unverified: inout Bool) async -> [String] {
        let type = c.kind == .installer ? "install" : "execute"
        guard let r = await Tool.run("/usr/sbin/spctl", ["--assess", "--type", type, "-vv", c.path], timeout: 30), !r.timedOut else { unverified = true; return [] }
        if r.output.contains("source=Unnotarized Developer ID") { return ["Its developer is known, but Apple has not checked it for malicious software (it is not notarized)."] }
        if r.output.lowercased().contains("revoked") { return ["Apple withdrew the certificate that signed it."] }
        return []
    }

    static func installerVerdict(_ output: String) -> (reasons: [String], needsGatekeeper: Bool, team: String?) {
        let t = output.lowercased()
        let status = output.split(separator: "\n").first { $0.contains("Status:") }.map(String.init)?.lowercased() ?? ""
        var team: String?
        if let r = output.range(of: "\\([A-Z0-9]{10}\\)", options: .regularExpression) { team = String(output[r].dropFirst().dropLast()) }
        if status.contains("no signature") { return (["This installer has no signature, so its maker cannot be confirmed."], false, nil) }
        if status.contains("revoked") { return (["Apple withdrew the certificate that signed this installer."], false, team) }
        if status.contains("invalid") { return (["This installer was changed after it was signed."], false, team) }
        if status.contains("untrusted") { return (["This installer is signed by someone Apple does not know."], false, team) }
        let isDeveloper = status.contains("developer certificate issued by apple")
        return ([], isDeveloper && !t.contains("notarization: trusted"), team)
    }
}
