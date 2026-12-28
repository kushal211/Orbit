import Foundation
import OrbitCore

/// The reviewed backup as plain tar commands, one for each archive, as someone would type them.
enum TerminalCommand {
    static func all(_ plan: BackupPlan, home: String) -> [BackupCommand] {
        let items = plan.items.filter { $0.item.kind != .certificates }, save = plan.folder.path, names = items.map { name($0.outputName) }
        return zip(items, names).compactMap { i, name in
            let roots = FileWalk.withTargets(i.item.paths).roots.filter { !i.excluded.contains($0) }
            guard !roots.isEmpty else { return nil }
            func isInside(_ p: String) -> Bool { roots.contains { p.hasPrefix($0 == "/" ? "/" : $0 + "/") } }
            func isFromCommand(_ p: String) -> Bool { let f = (p as NSString).lastPathComponent; return f.hasSuffix(".tar.gz") && names.contains { f.hasPrefix($0 + "-backup-") } }
            let holdsSave = roots.contains(save) || isInside(save)
            var out = (i.excluded + plan.leftOut.sorted() + i.ownBackups.filter { !isFromCommand($0) }).filter(isInside).flatMap { pattern($0, home) }
            // The folder where another drive is connected stays, without its files.
            out += i.otherDrives.flatMap { pattern($0, home) }.map { $0 + "/\\*" }
            // A later run must not pack the archives of an earlier one.
            if holdsSave { for n in names { out += pattern(save + "/" + n + "-backup-", home).map { $0 + "'????-??-??_??-??-??*.tar.gz'" } } }
            let first = "tar -czvf \(typed(save + "/" + name + "-backup-", home))$(date +%Y-%m-%d_%H-%M-%S).tar.gz"
            return BackupCommand(id: i.id, title: i.item.title, text: ([first] + out.map { "--exclude \($0)" } + roots.map { typed($0, home) }).joined(separator: " \\\n  "))
        }
    }
    /// "Documents-backup-2026-12-28_14-05-10.tar.gz" without the date and ending.
    private static func name(_ output: String) -> String { output.range(of: "-backup-", options: .backwards).map { String(output[..<$0.lowerBound]) } ?? output }
    /// A path as it is typed, with ~ for Home and a backslash before a space.
    private static func typed(_ path: String, _ home: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + escaped(String(path.dropFirst(home.count))) : escaped(path)
    }
    /// Internal for tests.
    static func escaped(_ s: String) -> String {
        s.unicodeScalars.map { c in
            if c.value < 32 || c.value == 127 { return "$'\\" + String(repeating: "0", count: 3 - String(c.value, radix: 8).count) + String(c.value, radix: 8) + "'" }
            return !c.isASCII || c.properties.isAlphabetic || (48...57).contains(c.value) || "/._-+,:@%".unicodeScalars.contains(c) ? String(c) : "\\" + String(c)
        }.joined()
    }
    /// Matches exactly this path and what is below it. tar compares bytes, so an accent is given in both ways it can be stored.
    private static func pattern(_ path: String, _ home: String) -> [String] {
        var forms: [String] = []
        for f in [path, path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping] where !forms.contains(where: { $0.utf8.elementsEqual(f.utf8) }) { forms.append(f) }
        // ~ becomes the real path before tar sees it, so it works only while Home itself holds no signs with a meaning.
        func plain(_ s: String) -> String { s.map { #"\*?[]$"#.contains($0) ? "\\\($0)" : String($0) }.joined() }
        return forms.map { plain(home) == home ? typed(plain($0), home) : escaped(plain($0)) }
    }
}
