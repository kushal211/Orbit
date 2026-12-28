import Foundation
import OrbitCore
import OrbitUI

/// Everything the Assistant may do: read what Orbit already knows, start a read-only scan and show a screen.
/// There is no way from here to a removal, so no answer and no file name can cause one.
@MainActor final class MacFacts {
    weak var context: (any AssistantContext)?
    /// Buttons to put under the current answer.
    private(set) var links: [AssistantLink] = []
    /// True when the user's own words asked to be taken somewhere. Otherwise a button is offered instead.
    var mayNavigate = false

    func begin(question: String) { links = []; mayNavigate = Intent.asksToOpen(question) }
    func link(_ s: SectionID, group: String? = nil, title: String? = nil) {
        guard s != .assistant, !links.contains(where: { $0.section == s && $0.groupID == group }), links.count < 3 else { return }
        links.append(AssistantLink(title: title ?? "Open \(s.title)", section: s, groupID: group))
    }

    /// Names come from files anyone could have made. They are shortened, kept on one line and quoted, so they read as data.
    nonisolated static func quoted(_ name: String) -> String {
        let clean = String(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) || $0 == "\"" || $0.properties.isDefaultIgnorableCodePoint ? " " : Character($0) })
            .split(separator: " ").joined(separator: " ")
        return "\"" + (clean.count > 48 ? clean.prefix(47) + "…" : clean) + "\""
    }

    func freeSpace() -> String {
        guard let v = context?.volumes(), !v.isEmpty else { return "The disk could not be read." }
        return v.prefix(4).map { "\(Self.quoted($0.name)): \(ByteText.string($0.freeBytes)) free of \(ByteText.string($0.totalBytes))." }.joined(separator: "\n")
    }

    static let scannable: [SectionID] = [.cleanup, .protection, .performance, .clutter]

    func results(_ s: SectionID) -> String {
        if s == .smartCare { return Self.scannable.map(results).joined(separator: "\n\n") }
        if s == .applications { return "Installed apps: \(context?.installedApps().count ?? 0). Use the largest apps tool for sizes." }
        guard Self.scannable.contains(s), let r = context?.summary(of: s) else { return "\(s.title) has no scan results." }
        guard r.isScanned else { return "\(s.title) has not been scanned since Orbit was opened, so nothing is known yet." }
        let groups = r.groups.filter { $0.itemCount > 0 }
        guard !groups.isEmpty else { return "\(s.title) was scanned. " + (s == .protection ? "No known threats were found." : "It found nothing.") }
        let counts = s == .protection || s == .performance
        var out = [s.title + " results:"]
        for g in groups.sorted(by: { $0.bytes > $1.bytes }).prefix(6) {
            let size = counts || g.bytes == 0 ? "" : ", \(ByteText.string(g.bytes))"
            out.append("- \(g.title): \(g.itemCount) \(g.itemCount == 1 ? "item" : "items")\(size). Examples: " + g.topItems.prefix(3).map(Self.quoted).joined(separator: ", "))
        }
        if s == .protection, !groups.contains(where: { $0.id == "threats" }) { out.append("No known threats were found. The items above are only worth a look.") }
        if !counts { out.append("Total found \(ByteText.string(groups.reduce(0) { $0 + $1.bytes })), of which \(ByteText.string(r.selectedBytes)) is ticked for review.") }
        return out.joined(separator: "\n")
    }

    /// Starts a scan and waits a while for it, so the answer can include what was found.
    func scan(_ s: SectionID, wait limit: Duration = .seconds(45)) async throws -> String {
        guard let context, s != .assistant else { return "That section has no scan." }
        // Only the user starts a backup or a restore.
        if s == .backup { link(s); return "Backup has no scan. The user chooses there what to back up or restore, and confirms it." }
        link(s)
        context.startScan(s)
        guard Self.scannable.contains(s) else { return "The \(s.title) scan has started. The user can follow it in \(s.title)." }
        let end = ContinuousClock.now + limit, before = context.summary(of: s)
        // startScan is ignored while the section is busy or a review is open, so a finished result is what counts.
        var changed = false
        while ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(300))
            if !isScanning(s) { changed = true; break }
        }
        guard changed else { return "The \(s.title) scan is still running. The user can follow it in \(s.title)." }
        let after = context.summary(of: s)
        return after.isScanned || before.isScanned ? results(s) : "The \(s.title) scan did not finish. Open \(s.title) to see why."
    }
    private func isScanning(_ s: SectionID) -> Bool { (context as? OrbitAppModel)?.sections[s]?.phase == .scanning }

    /// Apps with their sizes, loading the list first when the Applications screen was never opened.
    func largestApps(_ count: Int) async throws -> [InstalledApp] {
        guard let context else { return [] }
        if context.installedApps().isEmpty { context.startScan(.applications) }
        let end = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < end {
            let a = context.installedApps()
            if !a.isEmpty, a.allSatisfy({ $0.appBytes > 0 && ($0.dataBytes != nil || $0.protectedReason != nil) }) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        return Array(context.installedApps().filter { $0.appBytes > 0 }.sorted { $0.totalBytes > $1.totalBytes }.prefix(min(max(count, 1), 10)))
    }
    func largestAppsText(_ count: Int) async throws -> String {
        let a = try await largestApps(count)
        link(.applications)
        guard !a.isEmpty else { return "The list of apps could not be read." }
        return a.enumerated().map { "\($0 + 1). \(Self.quoted($1.name)), \(ByteText.string($1.totalBytes))\($1.protectedReason == nil ? "" : ", cannot be removed")" }.joined(separator: "\n")
    }

    func show(_ s: SectionID, group: String? = nil) -> String {
        guard s != .assistant else { return "The user is already in the Assistant." }
        guard mayNavigate else { link(s, group: group); return "A button to open \(s.title) is under your answer." }
        context?.open(s, groupID: group)
        link(s, group: group)
        return "\(s.title) is open now."
    }
}

/// Plain word matching for the built-in answers, and to tell whether the user asked to be taken somewhere.
enum Intent: Equatable {
    case freeSpace, largestApps, scan(SectionID), open(SectionID), about(SectionID), remove(SectionID), help

    private static let names: [(SectionID, [String])] = [
        (.backup, ["backup", "back up", "backing up", "restore", "tar.gz"]),
        (.spaceLens, ["space lens", "disk map", "folder", "what fills", "taking up", "takes up", "using my disk", "using space", "takes space"]),
        (.clutter, ["clutter", "duplicate", "similar photo", "photos", "large file", "old file", "big file"]),
        (.protection, ["protect", "malware", "virus", "threat", "adware", "extension", "privacy", "safe", "infected"]),
        (.startup, ["startup", "start up", "login item", "at login"]),
        (.performance, ["performance", "slow", "speed", "faster", "background", "maintenance", "memory"]),
        (.applications, ["application", "uninstall", "leftover", "update", "unused app", "app", "apps"]),
        (.cleanup, ["cleanup", "clean up", "clean", "cache", "junk", "log files", "logs", "xcode", "trash", "free up", "safe to remove", "safe to delete"]),
        (.smartCare, ["smart care", "everything", "whole mac", "all of it"]),
    ]
    private static func has(_ q: String, _ words: [String]) -> Bool {
        words.contains { w in q.range(of: "\\b" + NSRegularExpression.escapedPattern(for: w) + (w.count > 4 ? "" : "\\b"), options: .regularExpression) != nil }
    }
    static func section(_ q: String) -> SectionID? {
        // "Safe to remove" is about junk, not about threats.
        if has(q, ["safe to remove", "safe to delete", "free up"]) { return .cleanup }
        return names.first { has(q, $0.1) }?.0
    }
    static func asksToOpen(_ question: String) -> Bool { has(question.lowercased(), ["open", "take me", "go to", "bring me", "switch to", "show me the"]) }

    init(_ question: String) {
        let q = question.lowercased(), s = Self.section(q)
        if Self.has(q, ["biggest app", "largest app", "big apps", "large apps", "app sizes", "biggest apps", "largest apps"]) || (Self.has(q, ["app", "apps"]) && Self.has(q, ["most space", "biggest", "largest"])) { self = .largestApps }
        else if Self.has(q, ["scan", "check"]) { self = .scan(s ?? .smartCare) }
        else if Self.asksToOpen(q), let s { self = .open(s) }
        else if Self.has(q, ["delete", "remove", "uninstall", "erase", "get rid"]) { self = .remove(s ?? .cleanup) }
        else if Self.has(q, ["free space", "disk space", "storage", "how much space", "disk full", "space left", "space do i have", "free disk", "how full"]) { self = .freeSpace }
        else if let s { self = .about(s) }
        else { self = .help }
    }
}
