import Foundation
import Security
import OrbitCore

/// What a code signature says about a bundle.
struct Signing: Sendable, Hashable {
    enum Kind: Sendable { case apple, appStore, developer, none }
    var kind: Kind = .none
    var team: String?
    var groups: [String] = []
    var state = AppSignature.State.unsigned
    /// The name in Apple's certificate for the developer.
    var developer: String?
    var signature: AppSignature { AppSignature(state: state, developer: developer, team: team) }

    private static func requirement(_ s: String) -> SecRequirement? {
        var r: SecRequirement?
        return SecRequirementCreateWithString(s as CFString, [], &r) == errSecSuccess ? r : nil
    }
    private static let apple = requirement("anchor apple")
    private static let store = requirement("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9]")
    private static let generic = requirement("anchor apple generic")

    /// "Developer ID Application: Sample Ltd (ABCDE12345)" becomes "Sample Ltd".
    static func name(_ certificate: String) -> String {
        var n = certificate
        if let r = n.range(of: ": ") { n = String(n[r.upperBound...]) }
        if let r = n.range(of: #" \([A-Z0-9]{10}\)$"#, options: .regularExpression) { n.removeSubrange(r) }
        return n
    }

    /// Reads the signature and checks its certificate chain. File contents are not hashed, so large apps stay fast.
    static func read(_ url: URL) -> Signing {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return Signing() }
        let quick = SecCSFlags(rawValue: kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)
        func meets(_ r: SecRequirement?) -> Bool { r != nil && SecStaticCodeCheckValidity(code, quick, r) == errSecSuccess }
        var out = Signing()
        out.kind = meets(apple) ? .apple : meets(store) ? .appStore : meets(generic) ? .developer : .none
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess, let d = info as? [String: Any] else { return out }
        // A team name is only believed when the certificate chain backs it up.
        if out.kind != .none { out.team = d[kSecCodeInfoTeamIdentifier as String] as? String }
        let leaf = (d[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        let name = leaf.flatMap { SecCertificateCopySubjectSummary($0) as String? }
        if out.kind != .none {
            out.state = .confirmed
            // App Store apps carry Apple's own certificate, which does not name the developer.
            if out.kind == .developer { out.developer = name.map { Self.name($0) } }
        } else if d[kSecCodeInfoIdentifier as String] == nil { out.state = .unsigned }
        else if leaf == nil { out.state = .anonymous }
        else if SecStaticCodeCheckValidity(code, quick, nil) != errSecSuccess { out.state = .changed(name.map { Self.name($0) }) }
        else { out.state = .unconfirmed(name) }
        let ent = d[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        out.groups = ent?["com.apple.security.application-groups"] as? [String] ?? []
        return out
    }
}
