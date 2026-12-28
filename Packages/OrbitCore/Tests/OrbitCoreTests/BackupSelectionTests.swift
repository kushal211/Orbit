import Foundation
import Testing
@testable import OrbitCore

@Suite struct BackupSelectionTests {
    @Test func theSameCanBeTickedAgain() throws {
        var c = BackupChoices(); c.toggle("/a"); c.toggle("/a/b"); c.groups = ["g"]; c.togglePart("/g/x"); c.save(in: "/save")
        let s = c.selection; c.last = s; c.selection = BackupSelection()
        #expect(c.isEmpty && c.leftOut.isEmpty && c.folder == "/save")
        c = try JSONDecoder().decode(BackupChoices.self, from: JSONEncoder().encode(c)); c.selection = try #require(c.last)
        #expect(c.roots == ["/a"] && c.exclusions(under: "/a") == ["/a/b"] && c.groups == ["g"] && c.partsLeftOut(["/g"]) == ["/g/x"])
    }
    @Test func choicesOfAnEarlierVersionStillOpen() throws {
        let c = try JSONDecoder().decode(BackupChoices.self, from: Data(#"{"ticked":["/a"],"excluded":[],"groups":[],"folder":"/save","showsHidden":true}"#.utf8))
        #expect(c.roots == ["/a"] && c.last == nil && !c.showsList && c.recentFolders.isEmpty && c.showsHidden)
    }
    @Test func remembersAFewFolders() {
        var c = BackupChoices(); for f in ["/1", "/2", "/3", "/1", "/4", "/5"] { c.save(in: f) }
        #expect(c.recentFolders == ["/5", "/4", "/1", "/3"] && c.folder == "/5")
    }
    @Test func allUsersIsNotOneArchive() { #expect(BackupChoices.wholePlaces.contains("/Users") && !BackupChoices.wholePlaces.contains("/Users/me")) }
}
