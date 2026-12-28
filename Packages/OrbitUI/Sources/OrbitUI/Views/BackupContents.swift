import OrbitCore
import SwiftUI

/// One ticked item in the side panel. A click shows its files.
struct ChosenRow: View {
    let model: BackupModel, item: BackupModel.Chosen
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        let on = model.viewing == item.id, canOpen = model.canLookInside(item.id)
        HStack(spacing: 4) {
            Button { withAnimation(OrbitMotion.quick) { model.view(on ? nil : item.id) } } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle)
                        Text(item.detail + (item.leftOut > 0 ? ", \(item.leftOut) left out" : "")).font(.system(size: 11.5)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    if item.id != "certificates" { Text(item.bytes.map(ByteText.string) ?? "Measuring").font(OrbitFont.number(11.5, .medium)).foregroundStyle(p.dim.color).fixedSize() }
                    if canOpen { Image(systemName: "chevron.left").font(.system(size: 9, weight: .bold)).foregroundStyle(on ? p.ink.color : p.dim.color).opacity(on || hover ? 1 : 0.5).accessibilityHidden(true) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).allowsHitTesting(canOpen).help(canOpen ? "Show the files in \(item.title)" : item.detail).accessibilityHint(canOpen ? "Shows its files" : "")
            SymbolButton(symbol: "xmark", label: "Do not back up \(item.title)", size: 22) { model.remove(item) }
        }
        .padding(.leading, 8).padding(.trailing, 4).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? OrbitColor.button.color.opacity(p.isDark ? 0.13 : 0.26) : hover && canOpen ? p.hover : .clear))
        .padding(.horizontal, 6).onHover { hover = $0 }
    }
}

/// The files of one ticked item, in place of the file browser.
struct BackupContents: View {
    let app: OrbitAppModel, model: BackupModel, item: BackupModel.Chosen
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { withAnimation(OrbitMotion.quick) { model.view(nil) } } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(GhostButtonStyle(compact: true)).keyboardShortcut(.cancelAction)
                Text("Files in \(item.title)").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(item.leftOut > 0 ? "\(item.leftOut) left out" : "Untick what you do not need").font(.system(size: 12)).foregroundStyle(p.dim.color).lineLimit(1)
            }
            .padding(.leading, 10).padding(.trailing, 14).frame(height: 44)
            Rectangle().fill(p.line).frame(height: 1)
            ScrollView { PartList(app: app, model: model, id: item.id).padding(6) }.id(item.id).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
        .accessibilityElement(children: .contain).accessibilityLabel("Files in \(item.title)")
    }
}

/// Files and folders with a box each. Folders open in place.
struct PartList: View {
    let app: OrbitAppModel, model: BackupModel, id: String
    var body: some View { LazyVStack(spacing: 0) { ForEach(model.parts(of: id)) { PartRowView(app: app, model: model, row: $0, item: id) } } }
}

private struct PartRowView: View {
    let app: OrbitAppModel, model: BackupModel, row: BackupModel.PartRow, item: String
    @Environment(\.palette) private var p
    @State private var hover = false
    private var note: String? { row.coveredBy.map { "Included in \($0)" } ?? (row.state == .none ? "Left out" : row.isOpen && model.isUnreadable(row.id) ? "Cannot be read" : nil) }
    var body: some View {
        HStack(spacing: 4) {
            CheckButton(state: row.state, label: row.name, size: 15, disabledReason: row.coveredBy.map { "Included in \($0)" }) { model.togglePart(row, of: item) }
            Button { if row.isFolder { Task { await model.openPart(row.id) } } else { model.togglePart(row, of: item) } } label: {
                HStack(spacing: 8) {
                    FileIcon(url: URL(fileURLWithPath: row.id), size: 20).opacity(row.state == .none ? 0.5 : 1)
                    Text(row.name).font(.system(size: 13, weight: row.depth == 0 ? .medium : .regular)).foregroundStyle(row.state == .none ? p.dim.color : p.ink.color).lineLimit(1).truncationMode(.middle)
                    if row.isFolder { Chevron(open: row.isOpen) }
                    if let note { Text(note).font(.system(size: 11.5)).foregroundStyle(p.dim.color).fixedSize() }
                    Spacer(minLength: 6)
                    if let b = model.size(row, of: item) { Text(ByteText.string(b)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).fixedSize() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(row.id).accessibilityHint(row.isFolder ? (row.isOpen ? "Closes the folder" : "Opens the folder") : "Ticks or unticks the file")
        }
        .padding(.leading, CGFloat(row.depth) * 20).padding(.trailing, 8).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? p.hover : .clear)).onHover { hover = $0 }
        .contextMenu { Button("Show in Finder") { app.reveal(URL(fileURLWithPath: row.id)) } }
    }
}
