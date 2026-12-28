import OrbitCore
import Foundation
import SweepCore

extension DeepReport {
    /// - Parameters:
    ///   - endedNormally: the script itself exited with status 0. Pass true for old logs, where only the verdict line is known.
    init(_ r: SweepCore.ScanReport, mode: DeepMode, endedNormally: Bool, stopped: Bool = false, date: Date, logURL: URL? = nil) {
        var groups: [DeepGroup] = []
        let steps = r.stepSections
        if !steps.isEmpty {
            groups.append(DeepGroup(id: "steps", title: mode == .clean ? "Cleaning steps" : "What a clean would do", subtitle: "\(steps.count) steps", symbol: "list.bullet",
                                    status: DeepStatus(LineStatus.worst(of: steps.flatMap(\.lines))), sections: steps.map(DeepSection.init)))
        }
        groups += r.categoryGroups.map { g in
            DeepGroup(id: g.category.rawValue, title: g.category.title, subtitle: g.category.subtitle, symbol: g.category.symbol, status: DeepStatus(g.status), sections: g.sections.map(DeepSection.init))
        }
        self.init(mode: mode, verdict: .init(r.verdict, hits: r.tally.hits, isIncomplete: r.isIncomplete || !r.preamble.isEmpty, endedNormally: endedNormally, stopped: stopped),
                  date: r.startedAt ?? date, groups: groups, warnings: r.preamble, logURL: logURL ?? r.logPath.map { URL(fileURLWithPath: $0) })
    }
}

extension DeepVerdict {
    /// Clean needs the script's own verdict, a normal end and no hit. Problems are believed in any case.
    init(_ v: Verdict, hits: Int, isIncomplete: Bool, endedNormally: Bool, stopped: Bool) {
        self = switch v {
        case .threats: .problems
        case _ where stopped: .stopped
        case .clean: !endedNormally || hits > 0 ? .unknown : isIncomplete ? .incomplete : .clean
        case .preview: endedNormally ? .preview : .unknown
        case .unknown: .unknown
        }
    }
}
extension DeepStatus {
    init(_ s: LineStatus) { self = switch s { case .pass: .pass; case .info: .info; case .skipped: .skipped; case .warning: .warning; case .hit: .hit } }
}
extension DeepSection {
    init(_ s: ReportSection) {
        self.init(id: s.id, title: s.title, status: DeepStatus(s.status), lines: s.lines.map { DeepLine(id: $0.id, status: DeepStatus($0.status), text: $0.text, details: $0.details) })
    }
}
extension DeepMode {
    init(_ k: RunMode, asRoot: Bool? = nil) { self = switch k { case .scan: asRoot == true ? .adminScan : .scan; case .dryRun: .preview; case .clean, .scanAndClean: .clean } }
    var runMode: RunMode { switch self { case .scan, .adminScan: .scan; case .preview: .dryRun; case .clean: .clean } }
}
extension DeepRun {
    init(_ s: RunSummary, scope: String? = nil) {
        self.init(url: s.url, date: s.date, mode: DeepMode(s.kind), verdict: DeepVerdict(s.verdict, hits: s.tally.hits, isIncomplete: s.isIncomplete, endedNormally: true, stopped: false), warnings: s.tally.review, scope: scope)
    }
}
