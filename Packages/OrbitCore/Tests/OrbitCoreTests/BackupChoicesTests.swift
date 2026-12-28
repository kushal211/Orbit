import Foundation
import Testing
@testable import OrbitCore

@Suite struct BackupChoicesTests {
    @Test func tickingAFolderCoversWhatIsInside() {
        var c = BackupChoices(); c.toggle("/h/data")
        #expect(c.state("/h/data") == .all && c.state("/h/data/a/b") == .all && c.state("/h") == .some && c.state("/h/data2") == .none)
        #expect(c.roots == ["/h/data"])
    }
    @Test func untickingInsideLeavesItOut() {
        var c = BackupChoices(); c.toggle("/h/data"); c.toggle("/h/data/a")
        #expect(c.state("/h/data") == .some && c.state("/h/data/a") == .none && c.state("/h/data/a/x") == .none && c.state("/h/data/b") == .all)
        #expect(c.roots == ["/h/data"] && c.exclusions(under: "/h/data") == ["/h/data/a"])
        c.toggle("/h/data/a")
        #expect(c.state("/h/data") == .all && c.excluded.isEmpty)
    }
    @Test func aTickInsideATickedFolderIsNotASecondArchive() {
        var c = BackupChoices(); c.toggle("/h/data/a"); c.toggle("/h/data")
        #expect(c.roots == ["/h/data"])
    }
    @Test func aTickInsideALeftOutFolderStandsAlone() {
        var c = BackupChoices(); c.toggle("/h/data"); c.toggle("/h/data/a"); c.toggle("/h/data/a/keep")
        #expect(c.state("/h/data/a") == .some && c.state("/h/data/a/keep") == .all && c.state("/h/data/a/other") == .none)
        #expect(c.roots == ["/h/data", "/h/data/a/keep"])
        #expect(c.exclusions(under: "/h/data") == ["/h/data/a"] && c.exclusions(under: "/h/data/a/keep").isEmpty)
    }
    @Test func aPartlyTickedFolderBecomesFullyTicked() {
        var c = BackupChoices(); c.toggle("/h/data"); c.toggle("/h/data/a"); c.toggle("/h/data")
        #expect(c.state("/h/data") == .all && c.excluded.isEmpty)
        c.toggle("/h/data"); #expect(c.state("/h/data") == .none && c.roots.isEmpty)
    }
    @Test func rememberedAsData() throws {
        var c = BackupChoices(); c.toggle("/h/a"); c.groups = ["claude"]; c.folder = "/Volumes/T7"
        #expect(try JSONDecoder().decode(BackupChoices.self, from: JSONEncoder().encode(c)) == c)
    }
    @Test func completeNeedsEverything() {
        let u = URL(fileURLWithPath: "/x"), good = BackupResult(id: "a", title: "A", output: u)
        #expect(BackupReport(results: [good]).isComplete)
        #expect(!BackupReport(results: []).isComplete && !BackupReport(results: [good], wasStopped: true).isComplete && !BackupReport(results: [good], wasDryRun: true).isComplete)
        for bad in [BackupResult(id: "b", title: "B", output: u, missed: ["/x"]), BackupResult(id: "b", title: "B", output: u, changed: ["/x"]), BackupResult(id: "b", title: "B", failure: "No")] { #expect(!BackupReport(results: [good, bad]).isComplete) }
    }
}
