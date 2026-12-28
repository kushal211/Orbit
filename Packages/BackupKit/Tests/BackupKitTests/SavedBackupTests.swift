import Foundation
import Testing
import OrbitCore
@testable import BackupKit

@Suite struct SavedBackupTests {
    let box = Box()

    @Test func listsWhatOrbitSaved() async throws {
        box.file("data/x"); let e = box.engine(), r = await finish(e.run(try await e.prepare(box.choose(["data"])), password: nil)); #expect(r.isComplete)
        let s = try #require(await e.savedBackups(in: URL(fileURLWithPath: box.save)))
        #expect(s.map(\.name) == ["data"] && s[0].url.lastPathComponent == r.results[0].output?.lastPathComponent && s[0].bytes == r.results[0].bytes && abs(s[0].date.timeIntervalSinceNow) < 60)
    }
    @Test func showsOnlyFinishedBackupsNewestFirst() async throws {
        for f in ["notes.txt", "a-backup-2026-12-01_10-00-00.tar.gz", "my-backup-files-backup-2026-12-03_10-00-00-2.tar.gz", "b-backup-2026-12-02_10-00-00.tar.gz.partial", "c-backup-2026-99-99_10-00-00.tar.gz",
                  "Keychain-2026-12-02_10-00-00/Certificate.p12", "sub/d-backup-2026-12-04_10-00-00.tar.gz", "e-backup-2026-12-05_10-00-00.tar.gz/x"] { box.file(box.save + "/" + f) }
        let s = try #require(await box.engine().savedBackups(in: URL(fileURLWithPath: box.save)))
        #expect(s.map(\.name) == ["my-backup-files", "Keychain certificates", "a"] && s.map(\.isCertificates) == [false, true, false] && s[1].bytes == nil)
        #expect(await box.engine().savedBackups(in: URL(fileURLWithPath: box.root + "/gone")) == nil)
    }
    @Test func saysWhichItemWasNotSaved() async throws {
        for p in ["a", "b", "c"] { box.file(p + "/x") }
        let e = box.engine(), plan = try await e.prepare(box.choose(["a", "b", "c"])); try FileManager.default.removeItem(atPath: box.home + "/b")
        var last: BackupProgress?; for await x in e.run(plan, password: nil) { if case .progress(let p) = x { last = p } }
        #expect(last?.index == 3 && last?.failed == [plan.runOrder[1].id])
    }
}
