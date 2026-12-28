import Foundation
import XCTest

/// Real scanner logs copied into the test bundle (see `Fixtures/`).
///
/// - `scan-clean-user`  unprivileged scan, 23 checks, skipped lines, ends CLEAN
/// - `scan-clean-root`  root scan, 23 checks, ends CLEAN
/// - `scan-threats`     root scan ending NOT CLEAN (git hooks)
/// - `dryrun`           dry-run, STEP n/14, no verdict line
/// - `clean-run`        clean, STEP n/14, then the re-verify scan and its verdict
/// - `scan-old-format`  early interactive-menu log with 9 checks
/// - `scan-truncated`   first 60 lines of `scan-clean-user` (no verdict)
enum Fixture {
    static func url(_ name: String) -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures") else {
            fatalError("Missing fixture \(name).txt")
        }
        return url
    }

    static func text(_ name: String) -> String {
        do {
            return try String(contentsOf: url(name), encoding: .utf8)
        } catch {
            fatalError("Unreadable fixture \(name).txt: \(error)")
        }
    }

    static var directory: URL { url("scan-clean-user").deletingLastPathComponent() }
}
