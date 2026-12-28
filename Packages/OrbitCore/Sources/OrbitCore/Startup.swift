import Foundation

/// A program macOS starts by itself, at login or in the background.
public struct StartupItem: Identifiable, Hashable, Sendable {
    public enum Control: Hashable, Sendable {
        case toggle
        /// Can only be changed in System Settings, with the reason.
        case settings(String)
        /// Orbit leaves it alone, with the reason.
        case locked(String)
    }
    public let id: String
    /// The name launchd knows it by.
    public let label: String
    public var title: String, kind: String
    public var iconURL: URL?
    public var paths: [PathEntry]
    public var isOn: Bool
    public var control: Control
    public init(id: String, label: String, title: String, kind: String, iconURL: URL? = nil, paths: [PathEntry] = [], isOn: Bool, control: Control = .toggle) {
        self.id = id; self.label = label; self.title = title; self.kind = kind; self.iconURL = iconURL; self.paths = paths; self.isOn = isOn; self.control = control
    }
}

public protocol StartupProviding: Sendable {
    /// Nil when macOS did not give the list.
    func startupItems() async -> [StartupItem]?
    /// Nil on success, otherwise the reason. Changes nothing in a dry run.
    func setStartup(_ item: StartupItem, on: Bool) async -> String?
}
