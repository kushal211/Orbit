import Foundation
import OrbitCore
import Security

/// Saves the certificates of one keychain as Keychain Access would: a .p12 with the private keys and a .pem with all certificates.
struct Certificates: Sendable {
    let path: String
    struct Exported: Sendable { let folder: URL, bytes: Int64, missed: [String], keys: Int }
    /// Files were written before something went wrong.
    struct Unfinished: Error { let message: String, folder: String }

    // These calls are old, but they are the only way to look in one file keychain and not in all of them.
    @available(macOS, deprecated: 10.10) private func open() -> SecKeychain? {
        var k: SecKeychain?
        return FileManager.default.fileExists(atPath: path) && SecKeychainOpen(path, &k) == errSecSuccess ? k : nil
    }
    private func find(_ kind: CFString) throws -> [CFTypeRef] {
        guard let k = (self as Opening).keychain() else { return [] }
        var out: CFTypeRef?
        let q: [CFString: Any] = [kSecClass: kind, kSecMatchSearchList: [k], kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true]
        let e = SecItemCopyMatching(q as CFDictionary, &out)
        if e == errSecItemNotFound { return [] }
        // An error is not the same as an empty keychain.
        guard e == errSecSuccess, let list = out as? [CFTypeRef] else { throw BackupProblem("The login keychain could not be read. \(SecCopyErrorMessageString(e, nil) as String? ?? "Error \(e).")") }
        return list
    }
    private func certificates() throws -> [SecCertificate] { try find(kSecClassCertificate).map { $0 as! SecCertificate } }
    private func identities() throws -> [(identity: SecIdentity, certificate: SecCertificate)] {
        try find(kSecClassIdentity).map { r in
            let i = r as! SecIdentity
            var c: SecCertificate?
            guard SecIdentityCopyCertificate(i, &c) == errSecSuccess, let c else { throw BackupProblem("A private key in the login keychain could not be read.") }
            return (i, c)
        }
    }
    private static func name(_ c: SecCertificate) -> String { SecCertificateCopySubjectSummary(c) as String? ?? "Certificate without a name" }
    private static func data(_ c: SecCertificate) -> Data { SecCertificateCopyData(c) as Data }
    /// Reads names only. macOS asks for nothing.
    func names() throws -> [String] { try certificates().map(Self.name) }

    func export(to wanted: URL, password: String) throws -> Exported {
        guard !password.isEmpty else { throw BackupProblem("A password for the certificates is needed.") }
        let all = try certificates(), mine = try identities()
        guard !all.isEmpty else { throw BackupProblem("The login keychain has no certificates.") }
        // Named as unfinished until everything is in it.
        let unfinished = wanted.appendingPathExtension("partial")
        var folder = unfinished, n = 2
        while mkdir(folder.path, 0o700) != 0 {
            guard errno == EEXIST, n < 1000 else { throw BackupProblem("Orbit could not write in the folder to save in. \(String(cString: strerror(errno))).") }
            folder = wanted.deletingLastPathComponent().appendingPathComponent("\(wanted.lastPathComponent)-\(n).partial"); n += 1
        }
        do { return try fill(folder, wanted, all, mine, password) }
        catch { throw Unfinished(message: (error as? BackupProblem)?.message ?? "The certificates could not be saved. \(error.localizedDescription)", folder: folder.path) }
    }
    private func fill(_ folder: URL, _ wanted: URL, _ all: [SecCertificate], _ mine: [(identity: SecIdentity, certificate: SecCertificate)], _ password: String) throws -> Exported {
        var bytes: Int64 = 0, missed: [String] = []
        func write(_ d: Data, _ name: String) throws {
            let p = folder.appendingPathComponent(name).path, fd = Darwin.open(p, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            guard fd >= 0 else { throw BackupProblem("\(name) could not be written. \(String(cString: strerror(errno))).") }
            let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try h.write(contentsOf: d); try h.synchronize(); try h.close()
            guard FileManager.default.contents(atPath: p) == d else { throw BackupProblem("\(name) could not be read back.") }
            bytes += Int64(d.count)
        }

        // One certificate can be in the list more than once; its content decides.
        var pem = "", written = Set<Data>()
        for c in all where written.insert(Self.data(c)).inserted {
            pem += "-----BEGIN CERTIFICATE-----\n" + Self.data(c).base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END CERTIFICATE-----\n"
        }
        try write(Data(pem.utf8), "login-certificates.pem")

        if !mine.isEmpty {
            let wantedCerts = Set(mine.map { Self.data($0.certificate) })
            if let d = Self.pkcs12(mine.map(\.identity), password), Self.contents(d, password).isSuperset(of: wantedCerts) { try write(d, "certificates.p12") } else {
                // One refused key makes macOS refuse all of them, so each goes on its own.
                var n = 0
                for i in mine {
                    let name = Self.name(i.certificate)
                    guard let d = Self.pkcs12([i.identity], password), Self.contents(d, password).contains(Self.data(i.certificate)) else { missed.append("Private key of \(name)"); continue }
                    n += 1
                    let safe = String(name.map { $0.isLetter || $0.isNumber || " -_.".contains($0) ? $0 : "_" }.prefix(80))
                    try write(d, "\(n) \(safe).p12")
                }
            }
        }
        guard let kept = BackupEngine.rename(folder.path, to: wanted.path) else { throw BackupProblem("The finished folder could not get its name.") }
        return Exported(folder: URL(fileURLWithPath: kept), bytes: bytes, missed: missed, keys: mine.count - missed.count)
    }

    /// The password goes to macOS inside this process, never through a command line.
    private static func pkcs12(_ list: [SecIdentity], _ password: String) -> Data? {
        var out: CFData?
        let pass = password as CFString
        return withExtendedLifetime(pass) {
            var k = SecItemImportExportKeyParameters()
            k.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION); k.passphrase = Unmanaged.passUnretained(pass)
            return SecItemExport(list as CFArray, .formatPKCS12, [], &k, &out) == errSecSuccess ? out as Data? : nil
        }
    }
    /// The certificates that have a private key in a .p12. Opened in memory; no keychain is changed.
    static func contents(_ d: Data, _ password: String) -> Set<Data> {
        var items: CFArray?
        let o: [CFString: Any] = [kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true]
        guard SecPKCS12Import(d as CFData, o as CFDictionary, &items) == errSecSuccess, let list = items as? [[CFString: Any]] else { return [] }
        return Set(list.compactMap { i in
            guard let r = i[kSecImportItemIdentity] else { return nil }
            var c: SecCertificate?
            return SecIdentityCopyCertificate(r as! SecIdentity, &c) == errSecSuccess ? c.map(data) : nil
        })
    }
}
/// Calls the deprecated opener in one marked place.
private protocol Opening { func keychain() -> SecKeychain? }
extension Certificates: Opening { @available(macOS, deprecated: 10.10) func keychain() -> SecKeychain? { open() } }
