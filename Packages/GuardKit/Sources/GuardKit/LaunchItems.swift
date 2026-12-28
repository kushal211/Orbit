import Foundation
import OrbitCore

/// A launch agent or daemon definition.
struct LaunchJob: Sendable {
    let plist: String, label: String, program: String?, arguments: [String], isDisabled: Bool

    init?(plist path: String) {
        guard let d = Disk.plist(path) else { return nil }
        plist = path
        label = d["Label"] as? String ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let args = (d["ProgramArguments"] as? [Any])?.compactMap { $0 as? String } ?? []
        program = d["Program"] as? String ?? args.first
        arguments = Array(args.dropFirst())
        isDisabled = d["Disabled"] as? Bool ?? false
    }

    struct Target: Equatable {
        /// The program or script that really runs; nil for commands written in the job itself.
        var path: String?
        var isScript = false
        var inline: String?
    }

    private static let interpreters: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "python", "python3", "perl", "ruby", "node", "osascript", "php"]

    /// Looks through interpreters such as /bin/sh to find the script that matters.
    func target() -> Target? {
        guard var tool = program, !tool.isEmpty else { return nil }
        var rest = arguments[...]
        if (tool as NSString).lastPathComponent == "env" {
            while let a = rest.first, a.hasPrefix("-") || a.contains("=") { rest = rest.dropFirst() }
            guard let next = rest.popFirst() else { return Target(path: Self.absolute(tool)) }
            tool = next
        }
        let base = (tool as NSString).lastPathComponent
        let isPython = base.hasPrefix("python") && base.dropFirst(6).allSatisfy { $0.isNumber || $0 == "." }
        guard Self.interpreters.contains(base) || isPython else { return Target(path: Self.absolute(tool)) }
        while let a = rest.first, a.hasPrefix("-") {
            rest = rest.dropFirst()
            // -c and -e carry the commands themselves; flags such as -lc combine letters.
            if !a.hasPrefix("--"), a.hasSuffix("c") || a == "-e", let text = rest.first { return Target(inline: text) }
            if a == "-m" { return Target(path: Self.absolute(tool)) }
        }
        guard let script = rest.first else { return Target(path: Self.absolute(tool)) }
        return Target(path: script.hasPrefix("/") ? script : nil, isScript: true, inline: script.hasPrefix("/") ? nil : script)
    }

    private static func absolute(_ tool: String) -> String {
        if tool.contains("/") { return tool }
        return ["/usr/bin/", "/bin/", "/usr/sbin/", "/sbin/"].map { $0 + tool }.first { access($0, F_OK) == 0 } ?? "/usr/bin/" + tool
    }
}

struct LaunchCheck: Sendable {
    let locations: GuardLocations, entries: EntryBuilder

    struct Finding: Sendable { let job: LaunchJob, target: LaunchJob.Target?, family: ThreatFamily?, reasons: [String], targetIsTrusted: Bool }
    struct Result: Sendable { var findings: [Finding] = [], checked = 0, unreadable = 0 }

    func jobs() -> (jobs: [LaunchJob], unreadable: Int) {
        var out: [LaunchJob] = [], bad = 0
        for folder in locations.launchFolders {
            guard let names = Disk.names(folder) else { bad += 1; continue }
            for n in names where n.lowercased().hasSuffix(".plist") {
                if let j = LaunchJob(plist: folder + "/" + n) { out.append(j) } else { bad += 1 }
            }
        }
        return (out, bad)
    }

    func run() async throws -> Result {
        let (jobs, bad) = await offload { self.jobs() }
        let found = try await inParallel(jobs) { job in await offload { assess(job) } }
        return Result(findings: found.compactMap(\.finding), checked: jobs.count, unreadable: bad + found.filter(\.unreadable).count)
    }

    private struct Assessment: Sendable { var finding: Finding?, unreadable = false }

    private func assess(_ job: LaunchJob) -> Assessment {
        let target = job.target()
        var reasons: [String] = [], trusted = false, unreadable = false
        var signature: CodeSignature?
        var family = ThreatFamily.matching(label: job.label)
        if let text = target?.inline { reasons += ScriptRules.launchReasons(text) }
        if let path = target?.path {
            if family == nil { family = ThreatFamily.matching(path: path, home: locations.home) }
            switch Disk.presence(path) {
            case .missing: reasons.append("The program it starts no longer exists, so it does nothing useful: \(path).")
            case .unknown: unreadable = true
            case .exists:
                if MachO.isMachO(path) {
                    if let s = CodeSignature.read(path) {
                        signature = s; trusted = s.isIdentified
                        if family == nil { family = ThreatFamily.matching(team: s.team) }
                        reasons += signatureReasons(s, path)
                    } else { unreadable = true }
                } else if access(path, R_OK) != 0 { unreadable = true }
                else if !Self.isPackageManager(path) {
                    if Disk.isInHiddenFolder(path) { reasons.append("It runs a script in a hidden folder: \(path).") }
                    else { reasons.append("It runs a script, which has no developer signature: \(path).") }
                    if let d = Disk.head(path, 200_000) { reasons += ScriptRules.launchReasons(String(decoding: d, as: UTF8.self)) }
                }
                if !trusted, signature != nil, Disk.isInHiddenFolder(path) { reasons.append("Its program is in a hidden folder: \(path).") }
            }
            if Disk.isTemporary(path) { reasons.append("It starts a program from a temporary folder: \(path).") }
        }
        if job.label.lowercased().hasPrefix("com.apple."), signature?.kind != .apple, !unreadable, family == nil {
            reasons.append("Its name looks like a part of macOS, but it does not start an Apple program.")
        }
        guard family != nil || !reasons.isEmpty else { return Assessment(unreadable: unreadable) }
        return Assessment(finding: Finding(job: job, target: target, family: family, reasons: reasons, targetIsTrusted: trusted), unreadable: unreadable)
    }

    private func signatureReasons(_ s: CodeSignature, _ path: String) -> [String] {
        switch (s.problem, s.kind) {
        case (.revoked, _): ["Apple withdrew the certificate that signed its program."]
        case (.changed, _): ["Its program was changed after it was signed."]
        // Homebrew signs its own builds this way, so it says nothing there.
        case (_, .unsigned) where !Self.isPackageManager(path): ["Its program has no developer signature."]
        case (_, .adHoc) where !Self.isPackageManager(path): ["Its program has no developer signature (it is only signed locally)."]
        case (_, .other): ["Its program is signed by someone Apple does not know."]
        default: []
        }
    }
    static func isPackageManager(_ path: String) -> Bool {
        ["/opt/homebrew/", "/usr/local/Cellar/", "/usr/local/opt/", "/opt/local/", "/nix/store/"].contains { path.hasPrefix($0) }
    }

    /// Path rows for a job: its definition, then the program when that is a separate file.
    func paths(_ f: Finding, selected: Bool) -> [PathEntry] {
        let isDaemon = f.job.plist.hasPrefix("/Library/LaunchDaemons/")
        var out = [entries.entry(f.job.plist, selected: selected, note: isDaemon ? "Starts at boot. Removing it takes full effect after a restart." : nil)]
        guard let p = f.target?.path, Disk.presence(p) == .exists, !Self.isPackageManager(p) else { return out }
        if ["/System/", "/usr/", "/bin/", "/sbin/"].contains(where: { p.hasPrefix($0) }) { return out }
        if let app = Disk.enclosingApp(p), !selected || f.targetIsTrusted {
            out.append(entries.entry(app, removable: false, note: "The app it belongs to. Shown for information.", measure: false))
        } else {
            out.append(entries.entry(p, selected: selected && !f.targetIsTrusted, note: selected && !f.targetIsTrusted ? nil : "The program it starts. Tick it only if you do not need it."))
        }
        return out
    }
}
