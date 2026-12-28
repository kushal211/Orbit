import Foundation

/// The cards the Results screen groups scan checks into.
///
/// The check-number table below is the only place the grouping lives. A check number that
/// is not in the table lands in `.other`, so a check added to the script still shows up.
public enum CheckCategory: String, CaseIterable, Sendable {
    case persistence, payloads, security, projects, apps, shell, other

    /// Check number → category. Numbers 1–24, without 16.
    private static let table: [Int: CheckCategory] = [
        1: .persistence, 2: .persistence, 11: .persistence, 12: .persistence,
        3: .payloads, 4: .payloads, 5: .payloads, 7: .payloads, 20: .payloads, 21: .payloads,
        6: .security, 13: .security, 14: .security, 22: .security, 18: .security,
        8: .projects, 9: .projects, 23: .projects, 24: .projects,
        17: .apps, 19: .apps,
        10: .shell, 15: .shell,
    ]

    public var title: String {
        switch self {
        case .persistence: return "Persistence"
        case .payloads: return "Payloads & live activity"
        case .security: return "Security settings"
        case .projects: return "Projects & build scripts"
        case .apps: return "Apps"
        case .shell: return "Shell & system access"
        case .other: return "Other checks"
        }
    }

    public var subtitle: String {
        switch self {
        case .persistence: return "Launch agents, cron jobs and login hooks"
        case .payloads: return "Payload stores, droppers and running implants"
        case .security: return "macOS protections, profiles and updates"
        case .projects: return "Xcode projects, Gradle scripts and git hooks"
        case .apps: return "Installed app bundles and Dock entries"
        case .shell: return "Shell startup files and sudo rules"
        case .other: return "Checks that belong to no other group"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .persistence: return "arrow.triangle.2.circlepath"
        case .payloads: return "bolt.horizontal.fill"
        case .security: return "lock.shield.fill"
        case .projects: return "hammer.fill"
        case .apps: return "square.grid.2x2.fill"
        case .shell: return "terminal.fill"
        case .other: return "ellipsis.circle.fill"
        }
    }

    public static func category(forCheck number: Int) -> CheckCategory {
        table[number] ?? .other
    }

    /// How many checks the table knows (23). Used as the progress total for a scan until
    /// the log shows more.
    public static var knownCheckCount: Int { table.count }
}

/// The check sections of one category, with their combined status and tally.
public struct CategoryGroup: Identifiable, Sendable {
    public var id: CheckCategory { category }
    public let category: CheckCategory
    public let sections: [ReportSection]
    public let status: LineStatus
    public let tally: Tally

    public init(category: CheckCategory, sections: [ReportSection]) {
        self.category = category
        self.sections = sections
        self.status = LineStatus.worst(of: sections.lazy.flatMap(\.lines))
        self.tally = Tally(sections: sections)
    }
}

public extension ScanReport {
    /// Non-empty category groups: worst first, then table order. Sections keep log order.
    var categoryGroups: [CategoryGroup] {
        var buckets: [CheckCategory: [ReportSection]] = [:]
        for section in sections {
            guard case .check(let number) = section.kind else { continue }
            buckets[CheckCategory.category(forCheck: number), default: []].append(section)
        }
        let order = CheckCategory.allCases
        return order
            .compactMap { category in
                buckets[category].map { CategoryGroup(category: category, sections: $0) }
            }
            .enumerated()
            .sorted { lhs, rhs in
                if lhs.element.status.severity != rhs.element.status.severity {
                    return lhs.element.status.severity > rhs.element.status.severity
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
