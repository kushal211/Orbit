import Foundation
import SweepCore

/// Compares the script with the approved one again inside the command itself, after any password prompt and right before the start.
struct VerifyingElevator: Elevating {
    /// The command's status when the script was no longer the approved one. The script was not started.
    static let refusedStatus: Int32 = 97

    let base: any Elevating, approval: ScriptApproval
    /// A word in the command line by which the run can be recognized in the process list.
    var token = ""
    var presentsPrompt: Bool { base.presentsPrompt }
    var allowsClean: Bool { base.allowsClean }

    func runElevated(shellCommand: String) async throws -> Int32 { try await base.runElevated(shellCommand: ": \(ScriptRunner.shellQuote(token))\n" + Self.check(approval) + "\n" + shellCommand) }

    static func check(_ a: ScriptApproval) -> String {
        func same(_ path: String, _ hash: String) -> String {
            "[ \"$(/usr/bin/shasum -a 256 < \(ScriptRunner.shellQuote(path)) 2>/dev/null | /usr/bin/cut -d ' ' -f 1)\" = \(ScriptRunner.shellQuote(hash)) ] || exit \(refusedStatus)"
        }
        let g = ScriptApproval.guardURL(for: a.url).path
        return [same(a.path, a.hash), a.guardHash.map { same(g, $0) } ?? "[ ! -e \(ScriptRunner.shellQuote(g)) ] || exit \(refusedStatus)"].joined(separator: "\n")
    }
}
