import FoundationModels
import OrbitCore

@Generable enum SectionName: String, CaseIterable {
    case smartCare, cleanup, protection, performance, applications, clutter, spaceLens, backup
    var id: SectionID { SectionID(rawValue: rawValue)! }
}
@Generable struct NoInput {}
@Generable struct SectionInput {
    @Guide(description: "The section of Orbit") var section: SectionName
}
@Generable struct CountInput {
    @Guide(description: "How many apps to list", .range(1...10)) var count: Int
}

/// The complete list of what the model can do. Nothing here removes, moves or changes anything.
enum AssistantTools {
    static func all(_ f: MacFacts) -> [any Tool] { [FreeSpace(facts: f), ScanResults(facts: f), StartScan(facts: f), LargestApps(facts: f), OpenSection(facts: f)] }

    struct FreeSpace: Tool {
        let facts: MacFacts
        let name = "freeSpace", description = "Free and total space of the disks of this Mac."
        func call(arguments: NoInput) async throws -> String {
            await MainActor.run { facts.link(.spaceLens, title: "See what fills it"); return facts.freeSpace() }
        }
    }
    struct ScanResults: Tool {
        let facts: MacFacts
        let name = "lastScanResults", description = "What the last scan of a section found. Does not start a scan."
        func call(arguments a: SectionInput) async throws -> String { await MainActor.run { facts.link(a.section.id); return facts.results(a.section.id) } }
    }
    struct StartScan: Tool {
        let facts: MacFacts
        let name = "startScan", description = "Starts a read-only scan of a section and returns what it found. Use it when the user asks to scan or check, or when there are no results yet."
        func call(arguments a: SectionInput) async throws -> String { try await facts.scan(a.section.id) }
    }
    struct LargestApps: Tool {
        let facts: MacFacts
        let name = "largestApps", description = "The installed apps that use the most disk space, largest first."
        func call(arguments a: CountInput) async throws -> String { try await facts.largestAppsText(a.count) }
    }
    struct OpenSection: Tool {
        let facts: MacFacts
        let name = "openSection", description = "Takes the user to a section of Orbit, where they review and confirm everything themselves."
        func call(arguments a: SectionInput) async throws -> String { await MainActor.run { facts.show(a.section.id) } }
    }
}
