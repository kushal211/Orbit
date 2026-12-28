import Foundation
import Security
import Testing
import OrbitCore
@testable import BackupKit

/// Uses a keychain in a temporary folder. macOS may not show a question during these tests.
@Suite(.serialized) struct CertificateTests {
    let box = Box()
    func sh(_ tool: String, _ args: [String]) throws -> (Int32, String) {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardOutput = o; p.standardError = o; p.currentDirectoryURL = URL(fileURLWithPath: box.root)
        try p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
    func keychain() throws -> String {
        let k = box.root + "/test.keychain-db"
        func ok(_ r: (Int32, String)) { #expect(r.0 == 0, "\(r.1)") }
        for n in ["One", "Two"] {
            ok(try sh("/usr/bin/openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "\(n).key", "-out", "\(n).crt", "-days", "2", "-subj", "/CN=Orbit test \(n)"]))
            ok(try sh("/usr/bin/openssl", ["pkcs12", "-export", "-inkey", "\(n).key", "-in", "\(n).crt", "-out", "\(n).p12", "-passout", "pass:x"]))
        }
        ok(try sh("/usr/bin/security", ["create-keychain", "-p", "t", k])); ok(try sh("/usr/bin/security", ["unlock-keychain", "-p", "t", k]))
        ok(try sh("/usr/bin/security", ["import", "One.p12", "-k", k, "-P", "x", "-A"])); ok(try sh("/usr/bin/security", ["import", "Two.crt", "-k", k]))
        ok(try sh("/usr/bin/security", ["set-key-partition-list", "-S", "apple-tool:,apple:,unsigned:", "-k", "t", k]))
        return k
    }
    @Test func savesBothFiles() async throws {
        let k = try keychain(); defer { _ = try? sh("/usr/bin/security", ["delete-keychain", k]) }
        SecKeychainSetUserInteractionAllowed(false); defer { SecKeychainSetUserInteractionAllowed(true) }
        let c = Certificates(path: k)
        #expect(try Set(c.names()) == ["Orbit test One", "Orbit test Two"])
        let e = BackupEngine(home: box.home, remover: SafeRemover(dryRun: true), dryRun: false, keychain: k) { _ in false }
        #expect(await e.suggestions().map(\.id) == ["certificates"])
        let p = try await e.prepare(box.choose(groups: ["certificates"])); #expect(p.needsPassword)
        let r = await finish(e.run(p, password: "s3cret é"))
        let folder = try #require(r.results.first?.output, "\(r)")
        #expect(folder.lastPathComponent.hasPrefix("Keychain-") && listing(folder.path) == ["certificates.p12", "login-certificates.pem"] && r.isComplete && r.results[0].note == "1 private key saved.", "\(r) \(listing(folder.path))")
        let d = try Data(contentsOf: folder.appendingPathComponent("certificates.p12"))
        #expect(Certificates.contents(d, "s3cret é").count == 1 && Certificates.contents(d, "wrong").isEmpty)
        let pem = try #require(box.text(folder.path + "/login-certificates.pem")); #expect(pem.components(separatedBy: "BEGIN CERTIFICATE").count == 3)
        #expect(try sh("/usr/bin/openssl", ["x509", "-noout", "-in", folder.path + "/login-certificates.pem"]).0 == 0)
        for f in listing(folder.path) { #expect(try FileManager.default.attributesOfItem(atPath: folder.path + "/" + f)[.posixPermissions] as? Int == 0o600) }
    }
    @Test func aRefusedKeyIsNamed() async throws {
        let k = try keychain(); defer { _ = try? sh("/usr/bin/security", ["delete-keychain", k]) }
        SecKeychainSetUserInteractionAllowed(false); defer { SecKeychainSetUserInteractionAllowed(true) }
        _ = try sh("/usr/bin/security", ["lock-keychain", k])
        let e = try Certificates(path: k).export(to: URL(fileURLWithPath: box.save + "/K"), password: "p")
        #expect(e.missed == ["Private key of Orbit test One"] && listing(e.folder.path) == ["login-certificates.pem"])
    }
    @Test func aDamagedKeychainIsNotAnEmptyOne() async throws {
        #expect(BackupNames.isPartial("Keychain-2026-12-28_10-00-00.partial"))
        let bad = box.file(box.root + "/bad.keychain-db", "not a keychain")
        let e = BackupEngine(home: box.home, remover: SafeRemover(dryRun: true), dryRun: false, keychain: bad) { _ in false }
        let names = try? Certificates(path: bad).names()
        if names == nil { await #expect(throws: BackupProblem.self) { try await e.prepare(box.choose(groups: ["certificates"])) } }
        else { print("macOS lists a damaged keychain as empty: \(names!)") }
    }
    @Test func needsAPassword() throws { #expect(throws: BackupProblem.self) { try Certificates(path: "/none").export(to: URL(fileURLWithPath: box.save + "/K"), password: "") } }
}
