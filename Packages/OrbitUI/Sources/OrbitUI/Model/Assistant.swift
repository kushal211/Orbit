import Foundation
import Observation
import OrbitCore

public struct AssistantLink: Hashable, Sendable, Identifiable {
    public var id: String { section.rawValue + (groupID ?? "") + title }
    public var title: String, section: SectionID, groupID: String?
    public init(title: String, section: SectionID, groupID: String? = nil) { self.title = title; self.section = section; self.groupID = groupID }
}

public struct AssistantMessage: Hashable, Sendable, Identifiable {
    public enum Role: Sendable { case user, assistant }
    public let id: UUID
    public var role: Role, text: String, links: [AssistantLink]
    public init(id: UUID = UUID(), role: Role, text: String, links: [AssistantLink] = []) { self.id = id; self.role = role; self.text = text; self.links = links }
}

public enum AssistantAvailability: Hashable, Sendable {
    case ready
    /// The reason in plain words, for example that Apple Intelligence is off.
    case unavailable(String)
}

/// App/ implements this with an on-device model. Implementations should be @Observable so the chat updates.
/// It only gets read access and navigation; it has no way to remove anything.
@MainActor public protocol AssistantViewModel: AnyObject {
    var availability: AssistantAvailability { get }
    var messages: [AssistantMessage] { get }
    /// True from send() until the answer is complete. The last assistant message may grow while this is true.
    var isResponding: Bool { get }
    var suggestions: [String] { get }
    /// Called once by OrbitAppModel. Keep the context weakly.
    func attach(_ context: any AssistantContext)
    func send(_ text: String)
    func stop()
    func clear()
}

/// A short, factual digest of what a section last found.
public struct SectionSummary: Hashable, Sendable {
    public struct Group: Hashable, Sendable { public let id: String, title: String, bytes: Int64, itemCount: Int, topItems: [String] }
    public let section: SectionID, isScanned: Bool, groups: [Group], selectedBytes: Int64, notices: [String]
}

/// Read-only view of the app for the assistant. Everything here is safe to call without asking the user.
@MainActor public protocol AssistantContext: AnyObject {
    func summary(of section: SectionID) -> SectionSummary
    func installedApps() -> [InstalledApp]
    func volumes() -> [VolumeInfo]
    /// Shows the section, and a group inside it when given.
    func open(_ section: SectionID, groupID: String?)
    /// Starts a read-only scan.
    func startScan(_ section: SectionID)
}
