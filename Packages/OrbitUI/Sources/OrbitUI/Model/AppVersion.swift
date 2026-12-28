import Foundation

/// The version of this build, from its Info.plist.
enum AppVersion {
    static let current = read(Bundle.main.infoDictionary)
    /// The build number, such as "2", for Settings.
    static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    /// Nothing is made up when a build has no version, as in tests.
    static func read(_ info: [String: Any]?) -> String { (info?["CFBundleShortVersionString"] as? String).map { "Version \($0)" } ?? "Development build" }
    static func full(_ version: String = current, build: String? = build) -> String { version.hasPrefix("Version") ? version + (build.map { " (\($0))" } ?? "") : version }
}
