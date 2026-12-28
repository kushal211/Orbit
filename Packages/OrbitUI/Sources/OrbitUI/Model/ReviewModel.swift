import Foundation
import Observation
import OrbitCore

/// The last screen before anything changes: every path and task, each with its own checkbox.
@MainActor @Observable
public final class ReviewModel: Identifiable {
    public enum Kind: Sendable { case section(SectionID), smartCare, uninstall, reset, leftovers, spaceLens }
    public struct Part: Identifiable, Sendable {
        public let id: String
        public let section: SectionID, title: String
        public var items: [ScanItem]
    }
    public nonisolated let id = UUID()
    public let kind: Kind
    public internal(set) var parts: [Part]
    /// Apps that are open and have to quit before their files are moved.
    public let runningApps: [InstalledApp]
    /// True while the separate permanent-deletion question is on screen.
    public internal(set) var isAskingPermanent = false
    /// Things this review leaves out on purpose.
    public let remarks: [String]
    private(set) var hint: String?

    init(kind: Kind, parts: [Part], runningApps: [InstalledApp] = [], remarks: [String] = []) {
        self.kind = kind; self.runningApps = runningApps; self.remarks = remarks
        self.parts = parts.compactMap { p in
            var p = p
            p.items = p.items.filter { $0.selection != .none }
            return p.items.isEmpty ? nil : p
        }
    }

    public var items: [ScanItem] { parts.flatMap(\.items) }
    public var pathCount: Int { items.reduce(0) { $0 + ($1.isTask ? 0 : $1.paths.filter { $0.isSelected && $0.isRemovable }.count) } }
    public var tasks: [ScanItem] { items.filter { $0.isTask && $0.isTaskSelected && !$0.isEmptyTrash } }
    public var emptyTrashItem: ScanItem? { items.first { $0.isEmptyTrash && $0.isTaskSelected } }
    public var bytes: Int64 { items.reduce(0) { $0 + $1.selectedBytes } }
    /// Files that could go but are not ticked.
    var leftBytes: Int64 { items.reduce(0) { $0 + $1.paths.reduce(0) { $0 + ($1.isRemovable && !$1.isSelected ? $1.bytes ?? 0 : 0) } } }
    public var canConfirm: Bool { pathCount > 0 || !tasks.isEmpty || emptyTrashItem != nil }

    public var title: String {
        switch kind {
        case .uninstall: "Uninstall \(names)?"
        case .reset: "Reset \(names)?"
        case .leftovers: "Remove leftovers?"
        case .spaceLens: "Move to Trash?"
        default: pathCount == 0 ? "Run \(countText(tasks.count + (emptyTrashItem == nil ? 0 : 1), "task"))?" : "Review before anything changes"
        }
    }
    private var names: String { items.count == 1 ? items[0].title : countText(items.count, "app") }

    public var message: String {
        var s: [String] = []
        if pathCount > 0 {
            switch kind {
            case .reset: s.append("The app stays. Its settings and data move to the Trash, so it opens like new.")
            default: s.append("\(countText(pathCount, "location")) will move to the Trash. You can put them back until the Trash is emptied.")
            }
        }
        if case .uninstall = kind, leftBytes >= 1_000_000 { s.append("\(ByteText.string(leftBytes)) is not ticked and stays on your Mac. Tick it below to remove it too.") }
        if pathCount == 0, !tasks.isEmpty { return "Each line says what it does. Clear a checkbox to leave one out." }
        if !tasks.isEmpty { s.append("\(countText(tasks.count, "task")) will run.") }
        return s.joined(separator: " ")
    }

    /// Says exactly what the button does.
    public var actionTitle: String {
        let quit = runningApps.isEmpty ? "" : "Quit and "
        switch kind {
        case .uninstall: return quit.isEmpty ? "Uninstall \(names)" : quit + "uninstall \(names)"
        case .reset: return quit.isEmpty ? "Reset \(names)" : quit + "reset \(names)"
        default: break
        }
        if pathCount == 0 {
            if tasks.isEmpty { return emptyTrashItem == nil ? "Nothing selected" : "Continue to Empty Trash" }
            return "Run \(countText(tasks.count, "task"))"
        }
        let size = bytes > 0 ? ByteText.string(bytes) : countText(pathCount, "location")
        return tasks.isEmpty ? "Move \(size) to Trash" : "Move \(size) to Trash and run \(countText(tasks.count, "task"))"
    }

    func togglePath(part: Int, item: Int, path: Int) {
        hint = nil
        let i = parts[part].items[item]
        guard i.paths[path].isRemovable, !i.isTask else { return }
        if !i.paths[path].isSelected, i.isKeepOneSet(in: parts[part].section), i.paths.filter({ !$0.isSelected }).count == 1 {
            hint = "One copy is always kept. Deselect another copy first."
            return
        }
        parts[part].items[item].paths[path].isSelected.toggle()
    }
    func toggleTask(part: Int, item: Int) { hint = nil; parts[part].items[item].isTaskSelected.toggle() }
    func dropEmptyTrash() {
        for p in parts.indices { for i in parts[p].items.indices where parts[p].items[i].isEmptyTrash { parts[p].items[i].isTaskSelected = false } }
    }
}
