import SwiftUI
import OrbitCore

/// Every item of a group with its paths. Built from flat rows, so thousands of them stay smooth.
struct ReviewList: View {
    let app: OrbitAppModel
    @Bindable var model: SectionModel
    @Binding var hovered: String?
    @FocusState private var focus: String?
    @Environment(\.palette) private var p

    var body: some View {
        if let g = model.openGroup {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Button { model.openGroupID = nil } label: {
                        HStack(spacing: 7) { Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold)); Text(g.title).font(.system(size: 16, weight: .bold, design: .rounded)) }
                            .foregroundStyle(p.ink.color).frame(minHeight: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).keyboardShortcut("[", modifiers: .command).help("Back to all groups").accessibilityLabel("Back from \(g.title)").fixedSize()
                    Spacer(minLength: 4)
                    SearchField(text: $model.query, request: app.searchRequest).frame(minWidth: 90, maxWidth: 170)
                    if !model.countsItems { SortMenu(sort: $model.sort, options: g.items.contains { $0.lastUsed != nil } ? ItemSort.allCases : [.size, .name]) }
                }
                VStack(spacing: 0) {
                    HStack(spacing: 2) {
                        Text("Select").foregroundStyle(p.dim.color).padding(.trailing, 6)
                        bulk("All", .all, g.id); bulk("Suggested", .recommended, g.id); bulk("None", .none, g.id)
                        Spacer()
                        Text(countText(g.items.count, noun)).foregroundStyle(p.dim.color)
                    }
                    .font(.system(size: 12, weight: .medium)).padding(.leading, 16).padding(.trailing, 16).frame(height: 36)
                    Rectangle().fill(p.line).frame(height: 1)
                    list(g)
                    ActionFooter(text: footerText(g)) {
                        Button(actionTitle(g)) { app.reviewSection(model.section, only: g.id) }.buttonStyle(PrimaryButtonStyle(.compact)).disabled(g.selectedCount == 0)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
            }
            .onExitCommand { model.openGroupID = nil }
        }
    }

    private var noun: String { model.openGroupID == "maintenance" ? "task" : "item" }
    private func bulk(_ t: String, _ how: SectionModel.BulkSelection, _ id: String) -> some View {
        Button(t) { model.select(how, groupID: id) }.buttonStyle(LinkPill()).accessibilityLabel(how == .none ? "Select none" : "Select \(t.lowercased())")
    }

    @ViewBuilder private func list(_ g: ScanGroup) -> some View {
        if model.rows.isEmpty {
            if model.query.isEmpty { ListMessage(symbol: "checkmark.circle", title: "Nothing left here", detail: "Everything in this group is done.") }
            else { ListMessage(symbol: "magnifyingglass", title: "No match for “\(model.query)”", detail: "Search looks at names and full paths.") }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(model.rows) { row($0, g) } }.padding(6)
            }
            .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder private func row(_ r: SectionModel.ReviewRow, _ g: ScanGroup) -> some View {
        if let item = model.item(r) {
            if let n = r.path, item.paths.indices.contains(n) {
                let e = item.paths[n]
                PathRowView(entry: e, showsCheckbox: !item.isTask, locked: item.protectedReason, onToggle: { toggle(g, item, e) }, onReveal: { app.reveal(e.url) }, onIgnore: { app.ignore(e.url) })
                    .modifier(RowKeys(id: r.id, focus: $focus, order: { model.rows.map(\.id) }, onSpace: { toggle(g, item, e) }, radius: 8))
                    .padding(.leading, 41).padding(.bottom, r.isLastPath ? 8 : 0)
                    .background(alignment: .leading) { Rectangle().fill(p.line).frame(width: 1.5).padding(.leading, 34).padding(.bottom, r.isLastPath ? 10 : 0) }
                    .transition(.opacity)
            } else if r.path == nil {
                let open = model.expanded.contains(item.id)
                ItemRowView(item: item, selection: item.uiSelection(in: model.section), color: model.itemColors[item.id], share: model.countsItems ? nil : Double(item.totalBytes) / Double(max(model.largestItem, 1)), isOpen: open,
                            onToggle: { model.toggleItem(groupID: g.id, itemID: item.id) }, onExpand: { withAnimation(OrbitMotion.quick) { model.toggleExpanded(item.id) } })
                    .modifier(RowKeys(id: r.id, focus: $focus, order: { model.rows.map(\.id) }, onSpace: { model.toggleItem(groupID: g.id, itemID: item.id) },
                                      onOpen: { want in if want != open, !item.paths.isEmpty { model.toggleExpanded(item.id) } }))
                    .onHover { h in if h { hovered = item.id } else if hovered == item.id { hovered = nil } }
            }
        }
    }
    private func toggle(_ g: ScanGroup, _ i: ScanItem, _ e: PathEntry) {
        if model.togglePath(groupID: g.id, itemID: i.id, pathID: e.id) == .keepsLastCopy { app.say("One copy is always kept. Deselect another copy first.") }
    }

    private func footerText(_ g: ScanGroup) -> String {
        let n = g.selectedCount
        return n == 0 ? "Nothing selected" : countText(n, noun) + " selected" + (g.selectedBytes > 0 ? ", " + ByteText.string(g.selectedBytes) : "")
    }
    private func actionTitle(_ g: ScanGroup) -> String {
        let on = g.items.filter { $0.selection != .none }
        if on.contains(where: \.isEmptyTrash), on.count == 1 { return "Empty Trash" }
        if !on.isEmpty, on.allSatisfy(\.isTask) { return "Run \(countText(on.count, "task"))" }
        return "Move to Trash"
    }
}

struct LinkPill: ButtonStyle {
    var isOn = false
    @Environment(\.palette) private var p
    func makeBody(configuration c: Configuration) -> some View { Hovering(c: c, isOn: isOn) }
    private struct Hovering: View {
        let c: Configuration, isOn: Bool
        @Environment(\.palette) private var p
        @State private var hover = false
        var body: some View {
            c.label.foregroundStyle(p.ink.color).padding(.horizontal, 9).frame(height: 24).background(Capsule(style: .circular).fill(c.isPressed ? p.pressed : hover || isOn ? p.hover : .clear)).contentShape(Capsule(style: .circular)).onHover { hover = $0 }
        }
    }
}
