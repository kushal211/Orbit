import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import OrbitCore
@testable import CleanupKit

struct ClutterTests {
    func engine(_ t: TempHome, _ change: (inout ClutterEngine.Limits) -> Void = { _ in }) -> ClutterEngine {
        var l = ClutterEngine.Limits(); change(&l)
        return ClutterEngine(policy: t.policy, home: t.home, limits: l)
    }

    @Test func findsExactDuplicatesAndKeepsOne() async throws {
        let t = try TempHome()
        try t.file("Documents/video.mov"); try t.file("Downloads/video copy.mov"); try t.file("Desktop/video.mov")
        // Same size with one changed byte that the quick check does not read.
        var near = TempHome.data(200_000, 1); near[50_000] ^= 0xFF
        try t.file("Documents/near.mov", near)
        let r = try await engine(t).scan { _ in }
        let item = try #require(r.group("duplicates")?.items.first)
        #expect(r.group("duplicates")?.items.count == 1 && item.paths.count == 3)
        #expect(item.paths[0].url.path.hasSuffix("Documents/video.mov") && !item.paths[0].isRemovable && !item.paths[0].isSelected && item.paths[0].note != nil)
        #expect(item.selection == .all)
        let out = await engine(t).perform([item], remover: t.remover()) { _ in }
        #expect(out.trashed.count == 2 && out.failures.isEmpty && t.exists("Documents/video.mov") && !t.exists("Desktop/video.mov"))
    }

    /// A backup, a folder that needs its own copy and a saved web page must not be thinned out by one click.
    @Test func onlyPlainlySpareCopiesStartTicked() async throws {
        let t = try TempHome()
        func pair(_ a: String, _ b: String, _ seed: UInt8) throws { try t.age(try t.file(a, seed: seed), days: 9); try t.file(b, seed: seed) }
        try pair("Documents/one/logo.png", "Documents/two/logo.png", 1)
        try pair("Documents/keys.db", "Desktop/restore-me/my-backup/keys.db", 2)
        try pair("Desktop/old-backup/report.pdf", "Downloads/report.pdf", 3)
        try pair("Downloads/page_files/script.js", "Downloads/page_files/script(1).js", 4)
        try pair("Documents/plan.pdf", "Documents/plan copy.pdf", 5)
        try pair("Documents/song.mp3", "Downloads/song.mp3", 6)
        let items = try #require(try await engine(t).scan { _ in }.group("duplicates")?.items)
        #expect(items.count == 6)
        #expect(Set(items.flatMap(\.paths).filter(\.isSelected).map(\.url.lastPathComponent)) == ["plan copy.pdf", "song.mp3"])
        #expect(items.allSatisfy { !$0.paths[0].isRemovable && $0.paths.dropFirst().allSatisfy { $0.isSelected || $0.note != nil } })
        // The copy in the backup is offered, and the working copy is the one that stays.
        #expect(items.contains { $0.paths[0].url.path.hasSuffix("Downloads/report.pdf") })
    }

    @Test func leavesOutLinksPackagesLibrariesAndProjects() async throws {
        let t = try TempHome()
        let a = try t.file("Documents/a.bin")
        try FileManager.default.linkItem(at: a, to: t.home.sub("Documents/hard.bin"))
        try FileManager.default.createSymbolicLink(at: t.home.sub("Documents/soft.bin"), withDestinationURL: a)
        for p in ["Pictures/Photos Library.photoslibrary/originals/a.bin", "Documents/Film.fcpbundle/a.bin", "Documents/.hidden/a.bin", "Library/a.bin", "Documents/app/node_modules/a.bin", "Documents/repo/x.bin", "Documents/repo/sub/y.bin"] { try t.file(p) }
        try t.file("Documents/repo/package.json", bytes: 5)
        let r = try await engine(t).scan { _ in }
        #expect(r.group("duplicates") == nil)
        #expect(r.notices.contains { $0.contains("1 code project") })
    }

    @Test(arguments: ["missing", "changed", "selected elsewhere", "copy changed"])
    func neverRemovesTheLastGoodCopy(_ problem: String) async throws {
        let t = try TempHome()
        let keeper = try t.file("Documents/a.bin"), copy = try t.file("Downloads/a.bin")
        let item = try #require(try await engine(t).scan { _ in }.group("duplicates")?.items.first)
        var items = [item]
        func edit(_ u: URL) throws { let h = try FileHandle(forWritingTo: u); try h.seek(toOffset: 70_000); try h.write(contentsOf: Data([1, 2, 3, 4])); try h.close() }
        switch problem {
        case "missing": try FileManager.default.moveItem(at: keeper, to: t.root.appendingPathComponent("gone"))
        case "changed": try edit(keeper)
        case "copy changed": try edit(copy)
        default: items.append(ScanItem(id: "file:x", title: "x", paths: [PathEntry(url: keeper, isSelected: true)]))
        }
        let out = await engine(t).perform(items, remover: t.remover()) { _ in }
        #expect(!out.failures.isEmpty && t.exists("Downloads/a.bin"))
    }

    @Test func dryRunMovesNothing() async throws {
        let t = try TempHome()
        try t.file("Documents/a.bin"); try t.file("Downloads/a.bin")
        let item = try #require(try await engine(t).scan { _ in }.group("duplicates")?.items.first)
        let out = await engine(t).perform([item], remover: t.remover(dryRun: true)) { _ in }
        #expect(out.wasDryRun && out.bytes > 0 && out.trashed.isEmpty && t.exists("Downloads/a.bin"))
    }

    @Test func listsLargeAndOldFilesUnticked() async throws {
        let t = try TempHome()
        try t.file("Movies/big.mov", bytes: 900_000, seed: 3)
        let old = try t.file("Documents/old.zip", bytes: 300_000, seed: 4); try t.age(old, days: 800)
        try t.file("Documents/new.zip", bytes: 300_000, seed: 5)
        let r = try await engine(t) { $0.largeSize = 800_000; $0.oldSize = 100_000 }.scan { _ in }
        let g = try #require(r.group("large-old"))
        #expect(g.items.map(\.title) == ["big.mov", "old.zip"] && g.selectedCount == 0)
        #expect(g.items[1].subtitle == "Last used 2 years ago")
    }

    /// Draws a simple scene, so near copies and different pictures can be compared.
    func picture(_ kind: Int, shift: CGFloat = 0, size: Int = 900) -> Data {
        let c = CGContext(data: nil, width: size, height: size * 2 / 3, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.scaleBy(x: CGFloat(size) / 900, y: CGFloat(size) / 900)
        c.setFillColor(kind == 0 ? CGColor(red: 0.4, green: 0.7, blue: 1, alpha: 1) : CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        for i in 0..<60 {
            let x = CGFloat((i * 137) % 860) + shift, y = CGFloat((i * 71) % 560)
            c.setFillColor(CGColor(red: CGFloat(i % 7) / 7, green: CGFloat(i % 5) / 5, blue: CGFloat(i % 3) / 3, alpha: 1))
            if kind == 0 { c.fillEllipse(in: CGRect(x: x, y: y, width: 70, height: 70)) } else { c.fill(CGRect(x: x, y: y, width: 12, height: 260)) }
        }
        let d = NSMutableData(), out = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(out, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary); CGImageDestinationFinalize(out)
        return d as Data
    }

    @Test func groupsSimilarPhotosAndKeepsTheLargest() async throws {
        let t = try TempHome()
        try t.file("Pictures/one.jpg", picture(0)); try t.file("Pictures/small.jpg", picture(0, size: 700)); try t.file("Pictures/other.jpg", picture(1)); try t.file("Movies/three.jpg", picture(0, size: 800))
        let r = try await engine(t) { $0.photoSize = 1_000 }.scan { _ in }
        let g = try #require(r.group("similar-photos"))
        #expect(g.items.count == 1 && g.items[0].paths.map { $0.url.lastPathComponent } == ["one.jpg", "small.jpg"])
        #expect(!g.items[0].paths[0].isRemovable && g.items[0].selection == .none)
        // The best picture is gone, so the other one must stay too.
        var item = g.items[0]; item.setSelected(true)
        try FileManager.default.moveItem(at: t.home.sub("Pictures/one.jpg"), to: t.root.appendingPathComponent("gone.jpg"))
        let out = await engine(t).perform([item], remover: t.remover()) { _ in }
        #expect(out.failures.count == 1 && t.exists("Pictures/small.jpg"))
    }

    @Test func progressFillsTheRing() async throws {
        let t = try TempHome()
        try t.file("Documents/a.bin"); try t.file("Downloads/a.bin")
        final class Box: @unchecked Sendable { let lock = NSLock(); var last: ScanProgress? }
        let box = Box()
        let r = try await engine(t).scan { p in box.lock.lock(); box.last = p; box.lock.unlock() }
        #expect(box.last?.fraction == 1 && box.last?.groupBytes["duplicates"] == r.group("duplicates")?.selectedBytes)
    }
}
