import SwiftUI
import OrbitCore

struct LensScreen: View {
    let app: OrbitAppModel, model: LensModel
    @State private var hovered: String?
    @FocusState private var focus: String?
    @Environment(\.palette) private var p
    init(app: OrbitAppModel) { self.app = app; model = app.lens }

    private var browsing: Bool { model.phase == .browsing }
    private var failures: [ActionFailure] { model.phase == .done ? model.outcome?.failures ?? [] : [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: SectionID.spaceLens.title, subtitle: SectionID.spaceLens.subtitle) {
                if browsing { HStack(spacing: 8) { picker; Button("Map again") { app.startScan(.spaceLens) }.buttonStyle(GhostButtonStyle()) } }
            }
            if !model.restoreFailures.isEmpty {
                NoticeBar(symbol: "exclamationmark.circle", text: "\(countText(model.restoreFailures.count, "item")) could not be put back. \(model.restoreFailures[0].reason)", tint: OrbitColor.danger, onClose: { model.dismissRestoreFailures() })
            }
            if browsing { crumbs }
            GeometryReader { geo in
                let side = browsing || !failures.isEmpty
                let ring = side ? min(geo.size.width * 0.41, geo.size.height - 30, 420) : min(geo.size.height - 104, OrbitSize.ring)
                HStack(spacing: 28) {
                    VStack(spacing: 20) {
                        OrbitRing(segments: segments, mode: mode, highlighted: $hovered, onSelect: { id in if let n = model.children.first(where: { $0.id == id }) { Task { await model.open(n) } } }) { center }
                            .frame(width: ring, height: ring)
                        below
                    }
                    .frame(width: side ? ring : geo.size.width)
                    if browsing { list.frame(maxWidth: .infinity, maxHeight: .infinity).transition(.opacity.combined(with: .offset(x: 18))) }
                    else if side { FailureList(title: "\(countText(failures.count, "item")) could not be handled", failures: failures) }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .animation(OrbitMotion.screen, value: model.phase).animation(OrbitMotion.screen, value: model.trail)
        .task { await model.refreshVolumes() }
    }

    private var picker: some View {
        PillMenu(title: model.root.name, symbol: model.root.symbol, label: "Place to map") {
            ForEach(model.roots) { r in Button { model.choose(r) } label: { Label(r.name, systemImage: r.symbol) } }
        }
    }

    // MARK: Ring

    private var segments: [RingSegment] {
        switch model.phase {
        case .mapping: RingSegment.from(model.scanOrder, id: \.self, value: { Double(model.progress.groupBytes[$0] ?? 0) }, label: \.self)
        case .browsing: RingSegment.from(model.children.filter { $0.bytes > 0 }, id: \.id, value: { Double($0.bytes) }, label: \.name)
        default: []
        }
    }
    private var mode: RingMode {
        switch model.phase {
        case .idle, .failed: .idle
        case .mapping: .scanning(model.progress.fraction ?? (segments.isEmpty ? 0 : nil))
        case .browsing: segments.isEmpty ? .idle : .share
        case .working: .scanning(model.progress.fraction)
        case .done: model.outcome?.trashed.isEmpty == true ? .idle : .complete(OrbitColor.good)
        }
    }
    @ViewBuilder private var center: some View {
        switch model.phase {
        case .idle: HubMessage(symbol: SectionID.spaceLens.symbol, title: "Ready") { Button("Map \(model.root.name)") { app.startScan(.spaceLens) }.buttonStyle(PrimaryButtonStyle()) }
        case .mapping: HubProgress(progress: model.progress, showsBytes: true) { Button("Stop") { model.cancel() }.buttonStyle(GhostButtonStyle(compact: true)) }
        case .failed: HubMessage(symbol: "exclamationmark.triangle", title: "Could not map it") { Button("Try again") { app.startScan(.spaceLens) }.buttonStyle(PrimaryButtonStyle()) }
        case .working: HubProgress(progress: model.progress, showsBytes: false) { EmptyView() }
        case .done: HubDone(outcome: model.outcome) { model.finish() }
        case .browsing:
            let lit = model.children.first { $0.id == hovered }, b = lit?.bytes ?? model.children.reduce(0) { $0 + $1.bytes }, t = ByteParts(b)
            VStack(spacing: 4) {
                HubNumber(text: t.number, unit: t.unit, value: Double(b), size: 36)
                Text(lit?.name ?? model.current?.name ?? "").font(.system(size: 13)).foregroundStyle(p.dim.color).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                if model.trail.count > 1 { Button { Task { await model.goUp() } } label: { Label("Up one folder", systemImage: "chevron.up") }.buttonStyle(GhostButtonStyle(compact: true)).keyboardShortcut(.upArrow, modifiers: .command).padding(.top, 8) }
            }
        }
    }
    @ViewBuilder private var below: some View {
        switch model.phase {
        case .idle: VStack(spacing: 12) { picker; Text("Nothing is changed until you review it.").font(.system(size: 12.5)).foregroundStyle(p.dim.color) }.frame(minHeight: 64, alignment: .top)
        case .mapping, .working: PathTicker(path: model.progress.currentPath)
        case .failed(let why): Text(why).font(OrbitFont.body).foregroundStyle(p.dim.color).multilineTextAlignment(.center).frame(maxWidth: 420, minHeight: 50, alignment: .top)
        case .done: DoneNotes(outcome: model.outcome, canUndo: model.canUndo) { Task { await model.undo() } }
        case .browsing: EmptyView()
        }
    }

    // MARK: Path and list

    /// The full path of the folder on screen. Mapped folders are buttons.
    private var crumbs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 3) {
                ForEach(Array(model.trail.enumerated()), id: \.element.id) { i, n in
                    if i > 0 { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(p.dim.color.opacity(0.7)).accessibilityHidden(true) }
                    let last = i == model.trail.count - 1
                    Button(i == 0 ? n.url.path : n.name) { Task { await model.goBack(to: i) } }.buttonStyle(LinkPill()).font(.system(size: 12.5, weight: last ? .semibold : .medium)).opacity(last ? 1 : 0.8).disabled(last)
                }
                if let c = model.current { SymbolButton(symbol: "magnifyingglass.circle", label: "Show in Finder", size: 24) { app.reveal(c.url) } }
            }
        }
        .scrollIndicators(.hidden).defaultScrollAnchor(.trailing, for: .sizeChanges).frame(height: 26).padding(.leading, -8).accessibilityElement(children: .contain).accessibilityLabel("Folder path")
    }

    private var list: some View {
        let top = max(model.children.first?.bytes ?? 1, 1)
        return VStack(spacing: 0) {
            if model.children.isEmpty, !model.isLoadingChildren { ListMessage(symbol: "folder", title: "This folder is empty", detail: "Nothing in it takes any space.") }
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.children.enumerated()), id: \.element.id) { i, n in
                            LensRow(node: n, color: OrbitColor.segment(i), share: Double(n.bytes) / Double(top), isTicked: model.isSelected(n), isLit: hovered == n.id,
                                    blocked: model.blockReason(n) ?? model.coveringFolder(n).map { "Included with \($0.name)" }, onToggle: { model.toggle(n) }, onOpen: { Task { await model.open(n) } }, onReveal: { app.reveal(n.url) })
                                .onHover { h in withAnimation(OrbitMotion.quick) { if h { hovered = n.id } else if hovered == n.id { hovered = nil } } }
                                .modifier(RowKeys(id: n.id, focus: $focus, order: { model.children.map(\.id) }, onSpace: { model.toggle(n) }, onOpen: { go in Task { if go { await model.open(n) } else { await model.goUp() } } }))
                        }
                    }
                    .padding(6)
                }
            }
            let n = model.selection.count
            ActionFooter(text: n == 0 ? countText(model.children.count, "item") : "\(countText(n, "item")) selected, \(ByteText.string(model.selectedBytes))") {
                if n > 0 { Button("Clear") { model.clearSelection() }.buttonStyle(GhostButtonStyle(compact: true)) }
                Button("Move to Trash") { app.reviewSpaceLens() }.buttonStyle(PrimaryButtonStyle(.compact)).disabled(n == 0)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }
}

struct LensRow: View {
    let node: FolderNode, color: RGB, share: Double, isTicked: Bool, isLit: Bool, blocked: String?
    let onToggle: () -> Void, onOpen: () -> Void, onReveal: () -> Void
    @Environment(\.palette) private var p
    private var detail: String {
        if node.isUnreadable { return "Needs Full Disk Access" }
        var s = node.itemCount > 0 ? [countText(node.itemCount, "item")] : []
        if let blocked, isLit { s.append(blocked) }
        return s.joined(separator: "  ·  ")
    }
    var body: some View {
        HStack(spacing: 8) {
            CheckButton(state: isTicked ? .all : .none, label: node.name, size: 17, disabledReason: node.isUnreadable ? "Needs Full Disk Access" : blocked, action: onToggle)
            Button(action: node.isDirectory && !node.isUnreadable ? onOpen : onToggle) {
                HStack(spacing: 11) {
                    ItemIcon(url: nil, symbol: node.isUnreadable ? "lock" : node.isDirectory ? "folder.fill" : "doc.fill", size: 30, tint: color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle)
                        if !detail.isEmpty { Text(detail).font(.system(size: 11.5)).foregroundStyle(p.dim.color).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(node.isUnreadable ? "Unknown" : ByteText.string(node.bytes)).font(OrbitFont.number(13.5, .semibold)).foregroundStyle(p.ink.color)
                        ShareBar(share: share, color: color)
                    }
                    Chevron(open: false).opacity(node.isDirectory && !node.isUnreadable ? 1 : 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 5).padding(.trailing, 6).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(isTicked ? OrbitColor.button.color.opacity(p.isDark ? 0.1 : 0.2) : isLit ? p.hover : .clear))
        .contextMenu {
            if node.isDirectory { Button("Open Here", action: onOpen) }
            Button("Show in Finder", action: onReveal)
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(node.url.path, forType: .string) }
        }
    }
}
