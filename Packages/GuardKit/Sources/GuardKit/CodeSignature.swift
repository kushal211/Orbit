import Foundation
import Security

/// What the code signature of a program, app or disk image says. Reading it never runs the code.
struct CodeSignature: Sendable, Equatable {
    enum Kind: Sendable { case unsigned, adHoc, apple, appStore, developerID, other }
    enum Problem: Sendable { case changed, revoked }
    var kind: Kind
    var team: String? = nil
    var signer: String? = nil
    var problem: Problem? = nil
    var isNotarized = false

    var isIdentified: Bool { problem == nil && (kind == .apple || kind == .appStore || kind == .developerID) }

    /// Checks the main executable. Nested resources are not hashed, because that takes many seconds for large apps.
    /// Returns nil when the file cannot be read.
    static func read(_ path: String) -> CodeSignature? {
        guard let code = staticCode(path) else { return nil }
        let quick = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        let status = SecStaticCodeCheckValidity(code, quick, nil)
        if status == errSecCSUnsigned { return CodeSignature(kind: .unsigned) }
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess, let info = raw as? [CFString: Any] else {
            return status == errSecSuccess ? nil : access(path, R_OK) == 0 ? CodeSignature(kind: .unsigned) : nil
        }
        // A file without a signature has no identifier.
        guard info[kSecCodeInfoIdentifier] != nil else { return CodeSignature(kind: .unsigned) }
        var s = CodeSignature(kind: .other)
        let flags = (info[kSecCodeInfoFlags] as? NSNumber)?.uint32Value ?? 0
        s.team = info[kSecCodeInfoTeamIdentifier] as? String
        if let leaf = (info[kSecCodeInfoCertificates] as? [SecCertificate])?.first { s.signer = SecCertificateCopySubjectSummary(leaf) as String? }
        if flags & 0x2 != 0 { s.kind = .adHoc }
        else if meets(code, "anchor apple") { s.kind = .apple }
        else if meets(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists") { s.kind = .appStore }
        else if meets(code, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists") { s.kind = .developerID }
        switch status {
        case errSecSuccess: break
        case errSecCSReqFailed: break
        case OSStatus(truncatingIfNeeded: CSSMERR_TP_CERT_REVOKED): s.problem = .revoked
        case errSecCSSignatureFailed, errSecCSInfoPlistFailed, errSecCSBadResource, errSecCSSignatureInvalid: s.problem = .changed
        default: break
        }
        // A broken signature fails the requirement checks above, so the signer has to come from the certificate.
        if s.problem != nil, s.kind == .other, s.signer?.hasPrefix("Developer ID") == true { s.kind = .developerID }
        if s.kind == .developerID, s.problem == nil { s.isNotarized = meets(code, "notarized") }
        return s
    }

    /// True when files inside the bundle were changed, added or removed after signing. Slow for large apps.
    static func contentsWereChanged(_ path: String) -> Bool {
        guard let code = staticCode(path) else { return false }
        // Other results, such as a file that may not be read, do not show a change.
        return [errSecCSBadResource, errSecCSSignatureFailed, errSecCSSignatureInvalid, errSecCSInfoPlistFailed, errSecCSResourcesInvalid, errSecCSBadNestedCode, errSecCSUnsealedFrameworkRoot, errSecCSUnsealedAppRoot]
            .contains(SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckNestedCode), nil))
    }

    private static func staticCode(_ path: String) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }
    private static func meets(_ code: SecStaticCode, _ text: String) -> Bool {
        var r: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &r) == errSecSuccess, let r else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), r) == errSecSuccess
    }
}

/// The few parts of a Mach-O file that are needed to see which libraries a program loads.
struct MachO {
    var libraries: [String] = [], searchPaths: [String] = []

    static func isMachO(_ path: String) -> Bool {
        guard let d = Disk.head(path, 8), d.count == 8 else { return false }
        let m = d.u32(0)
        if m == 0xFEED_FACF || m == 0xFEED_FACE { return true }
        // Java class files share the universal magic; their second field is a version number of 45 or more.
        return (m == 0xBEBA_FECA || m == 0xBFBA_FECA) && d.u32(4).byteSwapped < 30
    }

    init?(path: String) {
        guard let f = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? f.close() }
        guard var head = try? f.read(upToCount: 4096), head.count >= 32 else { return nil }
        var base: UInt64 = 0
        let magic = head.u32(0)
        if magic == 0xBEBA_FECA || magic == 0xBFBA_FECA {
            let wide = magic == 0xBFBA_FECA, step = wide ? 32 : 20, count = Int(head.u32(4).byteSwapped)
            guard count > 0, count < 30, 8 + count * step <= head.count else { return nil }
            let slices = (0..<count).map { i -> (cpu: UInt32, offset: UInt64) in
                let o = 8 + i * step
                return (head.u32(o).byteSwapped, wide ? head.u64(o + 8).byteSwapped : UInt64(head.u32(o + 8).byteSwapped))
            }
            base = (slices.first { $0.cpu == 0x0100_000C } ?? slices[0]).offset
            guard (try? f.seek(toOffset: base)) != nil, let h = try? f.read(upToCount: 4096), h.count >= 32 else { return nil }
            head = h
        }
        guard head.u32(0) == 0xFEED_FACF else { return nil }
        let count = Int(head.u32(16)), size = Int(head.u32(20))
        guard size < 4_000_000, (try? f.seek(toOffset: base + 32)) != nil, let c = try? f.read(upToCount: size), c.count == size else { return nil }
        var at = 0
        for _ in 0..<count {
            guard at + 8 <= size else { break }
            let cmd = c.u32(at) & 0x7FFF_FFFF, length = Int(c.u32(at + 4))
            guard length >= 8, at + length <= size else { break }
            if [0x0C, 0x18, 0x1C, 0x1F, 0x20].contains(cmd), length > 12 {
                let offset = Int(c.u32(at + 8))
                if offset >= 12, offset < length {
                    let text = String(decoding: c[(c.startIndex + at + offset)..<(c.startIndex + at + length)].prefix { $0 != 0 }, as: UTF8.self)
                    if cmd == 0x1C { searchPaths.append(text) } else { libraries.append(text) }
                }
            }
            at += length
        }
    }

    /// Full path of each library that is not part of macOS.
    func resolvedLibraries(executable: String) -> [String] {
        let folder = (executable as NSString).deletingLastPathComponent
        func expand(_ p: String) -> String {
            for prefix in ["@executable_path", "@loader_path"] where p.hasPrefix(prefix) { return (folder + p.dropFirst(prefix.count) as NSString).standardizingPath }
            return p
        }
        return libraries.compactMap { lib in
            if lib.hasPrefix("/System/") || lib.hasPrefix("/usr/lib/") { return nil }
            guard lib.hasPrefix("@rpath/") else { return expand(lib) }
            return searchPaths.lazy.map { (expand($0) + "/" + lib.dropFirst(7) as NSString).standardizingPath }.first { access($0, F_OK) == 0 }
        }.filter { !$0.hasPrefix("/usr/lib/") && !$0.hasPrefix("/System/") }
    }
}

private extension Data {
    func u32(_ o: Int) -> UInt32 { withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) } }
    func u64(_ o: Int) -> UInt64 { withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt64.self) } }
}
