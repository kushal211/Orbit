import Foundation

/// Rules about bundle identifiers. All values are lowercased.
enum BundleID {
    static let domains: Set<String> = ["com", "org", "net", "io", "app", "dev", "co", "me", "ai", "us", "uk", "de", "fr", "nl", "ch", "at", "it", "es", "se", "no",
        "dk", "fi", "pl", "cz", "ru", "ua", "jp", "cn", "kr", "in", "au", "ca", "br", "eu", "info", "biz", "tv", "cc", "im", "sh", "xyz", "tech", "studio", "software",
        "company", "design", "cloud", "tools", "so", "to", "gg", "ly", "be", "is", "id", "edu", "gov", "eus", "pro", "one", "team", "link", "media", "games"]
    /// Second parts that many unrelated developers share, so they say nothing about the vendor.
    static let sharedHosts: Set<String> = ["github", "gitlab", "gmail", "googlecode", "sourceforge", "electron", "yourcompany", "example", "mycompany", "company",
        "herokuapp", "vercel", "netlify", "bitbucket", "tauri", "java", "python"]
    /// Building blocks that many apps ship, and tools that are not apps.
    static let generic = ["org.sparkle-project", "com.github.electron", "com.electron", "org.chromium", "com.google.keystone", "com.google.googleupdater",
        "com.google.firebase", "com.firebase", "com.microsoft.autoupdate", "com.microsoft.update", "com.microsoft.appcenter", "com.crashlytics", "io.sentry",
        "com.segment", "com.datadoghq", "com.launchdarkly", "com.plausiblelabs", "org.swift", "org.cups", "org.openldap", "org.apache", "org.openssh", "net.java", "org.cocoapods", "org.python", "org.nodejs", "com.oracle.java",
        "org.openjdk", "com.facebook.sdk", "com.amplitude", "com.mixpanel", "com.bugsnag", "org.qt-project", "com.squirrel", "com.installshield", "com.vmware.fusion.tools"]

    static func isValid(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && id.utf8.count <= 255 && parts.allSatisfy { !$0.isEmpty }
            && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }
    static func isApple(_ id: String) -> Bool {
        id == "com.apple" || id.hasPrefix("com.apple.") || id.contains(".com.apple.") || id.hasSuffix(".com.apple") || id == "is.workflow" || id.hasPrefix("is.workflow.")
    }
    static func isGeneric(_ id: String) -> Bool { generic.contains { id == $0 || id.hasPrefix($0 + ".") } }
    static func isReverseDNS(_ id: String) -> Bool {
        let p = id.split(separator: ".")
        return isValid(id) && p.count >= 3 && domains.contains(String(p[0]))
    }
    /// The first two parts, such as "com.vendor", when they really point to one developer.
    static func vendorPrefix(_ id: String) -> String? {
        let p = id.split(separator: ".")
        guard isReverseDNS(id), !isApple(id), !sharedHosts.contains(String(p[1])) else { return nil }
        return p[0] + "." + p[1]
    }
    static func vendorName(_ id: String) -> String? {
        guard let v = vendorPrefix(id)?.split(separator: ".").last, v.count >= 3 else { return nil }
        return String(v)
    }
    /// True when `child` is `parent` plus at least one more part. "com.a.app2" is not a child of "com.a.app".
    static func isChild(_ child: String, of parent: String) -> Bool {
        let p = parent.split(separator: ".")
        // "com.vendor" is not specific enough to own everything below it.
        guard p.count >= 3 || (p.count == 2 && !domains.contains(String(p[0]))) else { return false }
        return child.hasPrefix(parent + ".")
    }
    /// Splits "TEAM123456.com.vendor.app" into its team and the rest.
    static func splitTeam(_ name: String) -> (team: String, rest: String)? {
        guard let dot = name.firstIndex(of: "."), name.distance(from: name.startIndex, to: dot) == 10,
              name[..<dot].unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("0"..."9").contains($0) }) else { return nil }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }
    static func withoutGroup(_ s: String) -> String { s.lowercased().hasPrefix("group.") ? String(s.dropFirst(6)) : s }
    static func isUUID(_ s: String) -> Bool { UUID(uuidString: s) != nil }
}
