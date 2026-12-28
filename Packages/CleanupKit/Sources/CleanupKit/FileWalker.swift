import Foundation

struct FileRecord: Hashable, Sendable {
    let url: URL, size: Int64, allocated: Int64, device: Int32, inode: UInt64, links: UInt16
    let created: Date, modified: Date, accessed: Date
    /// Inside a code project, where equal files are normal and needed.
    let isInProject: Bool
}

/// Lists personal files. Leaves out hidden files, packages, media libraries, links, other disks and files that are only in iCloud.
struct FileWalker {
    struct Result: Sendable { var files: [FileRecord] = [], unreadable = 0, cloudOnly = 0, projects = 0 }

    static let skippedFolders: Set<String> = ["node_modules", "deriveddata", "pods", "venv", "site-packages", "__pycache__", "bower_components", "carthage", "$recycle.bin", "system volume information"]
    static let packageTypes: Set<String> = ["app", "bundle", "framework", "xcframework", "plugin", "kext", "appex", "photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary", "musiclibrary",
        "tvlibrary", "imovielibrary", "imovieproject", "fcpbundle", "fcpproject", "fcpxmld", "logicx", "band", "lrlibrary", "lrdata", "lrcat-data", "cocatalog", "cocatalogdb", "sparsebundle", "backupbundle",
        "dvtcolortheme", "xcodeproj", "xcworkspace", "xcarchive", "playground", "xcassets", "rtfd", "pages", "numbers", "key", "graffle", "sketch", "scriv", "utm", "vmwarevm", "pvm", "parallels",
        "dmgcanvas", "download", "ableton", "als", "dsym", "docc", "doccarchive", "workflow", "theater", "bdmv", "wdgt", "tmbundle", "textbundle", "ulysses", "epub"]
    static let projectMarkers: Set<String> = [".git", ".hg", ".svn", "package.json", "package.swift", "cargo.toml", "go.mod", "pyproject.toml", "setup.py", "requirements.txt", "pom.xml", "build.gradle",
        "build.gradle.kts", "cmakelists.txt", "makefile", "gemfile", "composer.json", "pubspec.yaml", "platformio.ini"]
    static let projectTypes: Set<String> = ["xcodeproj", "xcworkspace", "sln", "csproj", "uproject"]

    /// Folders to look at: everything visible in the home folder except Library and Applications.
    static func personalFolders(home: URL) -> [URL] {
        FS.folders(home).filter { !$0.lastPathComponent.hasPrefix(".") && !["library", "applications"].contains($0.lastPathComponent.lowercased()) }
    }

    static func walk(_ roots: [URL], visit: (URL, Int) -> Void) throws -> Result {
        var out = Result(), seen = 0
        func scan(_ folder: URL, isRoot: Bool, isInProject: Bool, device: Int32) throws {
            try Task.checkCancellation()
            visit(folder, out.files.count)
            guard let inside = FS.contents(folder) else { out.unreadable += 1; return }
            var inProject = isInProject
            // A stray project file right in Documents or on the Desktop does not make the whole folder a project.
            if !isRoot, !inProject, inside.contains(where: { projectMarkers.contains($0.lastPathComponent.lowercased()) || projectTypes.contains($0.pathExtension.lowercased()) }) {
                inProject = true; out.projects += 1
            }
            for u in inside {
                seen += 1
                if seen % 256 == 0 { try Task.checkCancellation() }
                let name = u.lastPathComponent
                guard !name.hasPrefix("."), let s = FS.info(u.path), s.st_dev == device, s.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
                if FS.isDataless(s) { out.cloudOnly += 1; continue }
                if FS.isFolder(s) {
                    if skippedFolders.contains(name.lowercased()) || isPackage(u) { continue }
                    try scan(u, isRoot: false, isInProject: inProject, device: device)
                } else if FS.isFile(s), s.st_size > 0 {
                    out.files.append(FileRecord(url: u, size: Int64(s.st_size), allocated: Int64(s.st_blocks) * 512, device: s.st_dev, inode: UInt64(s.st_ino), links: UInt16(s.st_nlink),
                                                created: FS.created(s), modified: FS.modified(s), accessed: FS.accessed(s), isInProject: inProject))
                }
            }
        }
        for r in roots { if let s = FS.info(r.path), FS.isFolder(s), !FS.isDataless(s) { try scan(r, isRoot: true, isInProject: false, device: s.st_dev) } }
        return out
    }
    static func isPackage(_ u: URL) -> Bool {
        let type = u.pathExtension.lowercased()
        if packageTypes.contains(type) || FS.exists(u.sub("Contents/Info.plist")) { return true }
        return !type.isEmpty && (try? u.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }
}
