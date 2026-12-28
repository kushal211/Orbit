import SwiftUI
import OrbitCore

/// Cleanup, Protection, Performance and My Clutter. One ring stays on screen and changes with the state.
struct SectionScreen: View {
    let app: OrbitAppModel, model: SectionModel
    @State private var hovered: String?
    @Environment(\.palette) private var p

    private var reviewing: Bool { model.phase == .results && model.openGroupID != nil }
    private var listing: Bool { model.phase == .results && !model.isEmptyResult }
    private var failures: [ActionFailure] { model.phase == .done ? model.outcome?.failures ?? [] : [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: model.section.title, subtitle: model.section.subtitle) {
                if model.section == .protection, let d = app.deepScan, model.phase != .working { ProtectionTabs(deep: d) }
                if listing, !reviewing { Button("Scan again") { app.startScan(model.section) }.buttonStyle(GhostButtonStyle()).transition(.opacity) }
            }
            notices
            GeometryReader { geo in
                let side = listing || !failures.isEmpty
                // Past a comfortable width the ring and its list stay together in the middle.
                let width = reviewing ? geo.size.width : min(geo.size.width, OrbitSize.content)
                let ring = reviewing ? min(width * 0.29, 280) : side ? min(width * 0.44, geo.size.height - 50, OrbitSize.ring) : min(geo.size.height - 104, width, OrbitSize.ring)
                HStack(alignment: reviewing ? .top : .center, spacing: reviewing ? 24 : 34) {
                    VStack(spacing: reviewing ? 14 : 20) {
                        OrbitRing(segments: segments, mode: mode, highlighted: $hovered, onSelect: { id in
                            withAnimation(OrbitMotion.screen) { if reviewing { if model.itemColors[id] != nil, !model.expanded.contains(id) { model.toggleExpanded(id) } } else { model.openGroupID = id == "rest" ? nil : id } }
                        }) { center }
                            .frame(width: ring, height: ring)
                        below
                    }
                    .frame(width: side ? ring : width)
                    .padding(.top, reviewing ? 6 : 0)
                    if side {
                        Group {
                            if !failures.isEmpty { FailureList(title: "\(countText(failures.count, "item")) could not be handled", failures: failures) }
                            else if reviewing { ReviewList(app: app, model: model, hovered: $hovered) }
                            else { groupList }
                        }
                        .frame(maxWidth: .infinity, maxHeight: reviewing ? .infinity : nil)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 18)), removal: .opacity))
                    }
                }
                .frame(width: width, height: geo.size.height, alignment: reviewing ? .top : .center).frame(width: geo.size.width)
            }
        }
        .animation(OrbitMotion.screen, value: model.phase)
        .animation(OrbitMotion.screen, value: model.openGroupID)
    }

    // MARK: Ring

    private var segments: [RingSegment] {
        switch model.phase {
        case .scanning:
            RingSegment.from(model.scanOrder, id: \.self, value: { Double(model.progress.groupBytes[$0] ?? 0) }, label: { id in model.groups.first { $0.id == id }?.title ?? id })
        case .results: reviewing ? model.itemSegments : model.groupSegments
        default: []
        }
    }
    private var mode: RingMode {
        switch model.phase {
        case .idle, .unavailable, .failed: .idle
        case .scanning: !segments.contains { $0.value > 0 } ? .scanning(0) : .scanning(model.progress.fraction)
        case .results: model.isEmptyResult ? .complete(OrbitColor.good) : .share
        case .working: .scanning(model.progress.fraction)
        case .done: model.outcome.map { $0.trashed.isEmpty && $0.completedTasks.isEmpty && !$0.failures.isEmpty } == true ? .idle : .complete(OrbitColor.good)
        }
    }

    @ViewBuilder private var center: some View {
        switch model.phase {
        case .unavailable: HubMessage(symbol: "nosign", title: "Not available", detail: "This part is missing from the build.")
        case .idle: HubMessage(symbol: model.section.symbol, title: "Ready") { Button("Scan") { app.startScan(model.section) }.buttonStyle(PrimaryButtonStyle()) }
        case .scanning:
            HubProgress(progress: model.progress, showsBytes: !model.countsItems) { Button("Stop") { model.cancelScan() }.buttonStyle(GhostButtonStyle(compact: true)) }
        case .working: HubProgress(progress: model.progress, showsBytes: false) { EmptyView() }
        case .failed: HubMessage(symbol: "exclamationmark.triangle", title: "Scan stopped") { Button("Try again") { app.startScan(model.section) }.buttonStyle(PrimaryButtonStyle()) }
        case .results:
            if model.isEmptyResult { HubMessage(symbol: "checkmark", title: emptyTitle) { Button("Scan again") { app.startScan(model.section) }.buttonStyle(GhostButtonStyle()) } }
            else if reviewing { reviewCenter } else { resultCenter }
        case .done: HubDone(outcome: model.outcome, deletedBytes: model.deletedBytes) { model.finish() }
        }
    }
    private var emptyTitle: String {
        switch model.section { case .protection: "No known threats found"; case .performance: "Nothing to do"; case .clutter: "No clutter found"; default: "Nothing to clean" }
    }

    @ViewBuilder private var resultCenter: some View {
        let any = model.selectedPathCount + model.selectedTaskCount > 0
        if model.section == .protection, !any, model.threatCount == 0 {
            HubMessage(symbol: "checkmark", title: "No known threats found", detail: "\(countText(model.groups.reduce(0) { $0 + $1.items.count }, "item")) to look over") {
                Button("Look through") { model.openGroupID = model.groups.first { !$0.items.isEmpty }?.id }.buttonStyle(PrimaryButtonStyle())
            }
        } else {
        VStack(spacing: 4) {
            if model.countsItems {
                let n = any ? model.selectedItems.count : model.groups.reduce(0) { $0 + $1.items.count }
                HubNumber(text: "\(n)", unit: "", value: Double(n), size: 50)
                Text((n == 1 ? "item " : "items ") + (any ? "selected" : "to look over")).font(.system(size: 13)).foregroundStyle(p.dim.color)
            } else {
                let b = any && model.selectedBytes > 0 ? model.selectedBytes : model.totalBytes, t = ByteParts(b)
                HubNumber(text: t.number, unit: t.unit, value: Double(b), size: 44)
                Text(any && model.selectedBytes > 0 ? "selected" : "found, nothing selected").font(.system(size: 13)).foregroundStyle(p.dim.color)
            }
            Button(any ? verb : "Look through") {
                if any { app.reviewSection(model.section) } else { model.openGroupID = model.groups.first { !$0.items.isEmpty }?.id }
            }
            .buttonStyle(PrimaryButtonStyle()).padding(.top, 10)
        }
        }
    }
    private var verb: String {
        switch model.section {
        case .performance: "Run \(countText(model.selectedTaskCount, "task"))"
        case .cleanup: "Review and clean"
        default: "Review and remove"
        }
    }
    @ViewBuilder private var reviewCenter: some View {
        if let g = model.openGroup {
            VStack(spacing: 2) {
                if model.countsItems || g.totalBytes == 0 { HubNumber(text: "\(g.selectedCount)", unit: "", value: Double(g.selectedCount), size: 36) }
                else { let t = ByteParts(g.selectedBytes); HubNumber(text: t.number, unit: t.unit, value: Double(g.selectedBytes), size: 31) }
                Text(g.selectedBytes > 0 && !model.countsItems ? "of \(ByteText.string(g.totalBytes))" : "selected").font(.system(size: 12)).foregroundStyle(p.dim.color)
            }
        }
    }

    @ViewBuilder private var below: some View {
        switch model.phase {
        case .idle: CoverChips(section: model.section)
        case .scanning, .working: PathTicker(path: model.progress.currentPath)
        case .failed(let why): Text(why).font(OrbitFont.body).foregroundStyle(p.dim.color).multilineTextAlignment(.center).frame(maxWidth: 420, minHeight: 50, alignment: .top)
        case .done: DoneNotes(outcome: model.outcome, canUndo: model.canUndo, isRestoring: model.isRestoring) { Task { await model.undo() } }
        case .results where reviewing:
            GroupSwitcher(model: model)
        default: EmptyView()
        }
    }

    @ViewBuilder private var notices: some View {
        let needsAccess = !app.hasFullDiskAccess && [.cleanup, .protection, .clutter].contains(model.section) && (model.phase == .idle || model.phase == .results)
        // The bar about access already says why folders were skipped; anything else the scan reports is still shown.
        let others = needsAccess ? model.notices.filter { !$0.contains("Full Disk Access") } : model.notices
        if needsAccess && !reviewing {
            NoticeBar(symbol: "lock", text: "Full Disk Access is off, so some folders are skipped.", action: ("Turn it on", { app.isShowingOnboarding = true }))
        }
        if model.phase == .results, !reviewing, !others.isEmpty {
            NoticeBar(symbol: "info.circle", text: others.joined(separator: " "), tint: OrbitColor.segments[3])
        }
        if !model.restoreFailures.isEmpty {
            NoticeBar(symbol: "exclamationmark.circle", text: "\(countText(model.restoreFailures.count, "item")) could not be put back. \(model.restoreFailures[0].reason)", tint: OrbitColor.danger, onClose: { model.dismissRestoreFailures() })
        }
    }

    // MARK: Groups

    private var groupList: some View {
        ViewThatFits(in: .vertical) {
            groupRows
            ScrollView { groupRows }.modifier(EdgeFade())
        }
    }
    private var groupRows: some View {
            VStack(spacing: 2) {
                ForEach(Array(model.groups.enumerated()), id: \.element.id) { i, g in
                    GroupRow(title: g.title, detail: g.subtitle, value: value(g), note: note(g), symbol: g.symbol, color: OrbitColor.segment(i), isLit: hovered == g.id, isEnabled: !g.items.isEmpty) { model.openGroupID = g.id }
                        .onHover { h in withAnimation(OrbitMotion.quick) { hovered = h ? g.id : hovered == g.id ? nil : hovered } }
                }
            }
            .padding(.vertical, 2)
    }
    private func value(_ g: ScanGroup) -> String {
        if g.items.isEmpty { return "None" }
        return model.countsItems || g.unit == .count || g.totalBytes == 0 ? countText(g.items.count, g.id == "maintenance" ? "task" : "item") : ByteText.string(g.totalBytes)
    }
    private func note(_ g: ScanGroup) -> String {
        g.items.allSatisfy { $0.protectedReason != nil } ? "" : g.selectedCount == 0 ? "None selected" : g.selectedCount == g.items.count ? "All selected" : "\(g.selectedCount) of \(g.items.count) selected"
    }
}

/// The other groups, one click away while reviewing.
struct GroupSwitcher: View {
    let model: SectionModel
    @Environment(\.palette) private var p
    @State private var hovered: String?
    var body: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(model.groups) { g in
                    let on = g.id == model.openGroupID
                    Button { model.openGroupID = g.id } label: {
                        HStack(spacing: 9) {
                            // No swatch: the ring above shows the items of the open group, not the groups.
                            Image(systemName: g.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(on ? p.accent.color : p.dim.color).frame(width: 18).accessibilityHidden(true)
                            Text(g.title).font(.system(size: 12.5, weight: on ? .semibold : .medium)).foregroundStyle(on ? p.ink.color : p.dim.color).lineLimit(1).minimumScaleFactor(0.86).help(g.title)
                            Spacer(minLength: 4)
                            Text(model.countsItems || g.totalBytes == 0 ? g.items.count.formatted() : ByteText.string(g.totalBytes)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color)
                        }
                        .padding(.leading, 8).padding(.trailing, 10).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? p.hover : hovered == g.id ? p.fill : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).disabled(g.items.isEmpty).onHover { hovered = $0 ? g.id : nil }.accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize).modifier(EdgeFade())
    }
}

struct GroupRow: View {
    let title: String, detail: String, value: String
    var note = ""
    let symbol: String, color: RGB, isLit: Bool
    var isEnabled = true, isBusy = false, needsAttention = false
    let action: () -> Void
    @Environment(\.palette) private var p
    @Environment(\.isStill) private var isStill
    @FocusState private var focused: Bool
    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                ItemIcon(url: nil, symbol: symbol, size: 38, tint: color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(p.ink.color)
                    Text(detail).font(.system(size: 12.5, weight: needsAttention ? .medium : .regular)).foregroundStyle(needsAttention ? p.status(OrbitColor.danger) : p.dim.color).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    if !value.isEmpty { Text(value).font(OrbitFont.number(15.5, .semibold)).foregroundStyle(p.ink.color).contentTransition(.numericText()) }
                    if !note.isEmpty { Text(note).font(.system(size: 11.5)).foregroundStyle(p.dim.color) }
                }
                .fixedSize()
                if isBusy { if isStill { Image(systemName: "progress.indicator").foregroundStyle(p.dim.color).frame(width: 22) } else { ProgressView().controlSize(.small).frame(width: 22) } }
                else { Chevron(open: false).opacity(isEnabled ? 1 : 0) }
            }
            .padding(.leading, 11).padding(.trailing, 7).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(isLit && isEnabled ? p.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).disabled(!isEnabled).focused($focused).focusEffectDisabled().focusOutline(focused, radius: 15)
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityLabel([title, detail, value, note].filter { !$0.isEmpty }.joined(separator: ", ")).accessibilityAction(.default, action)
    }
}
struct PressStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { c.label.scaleEffect(c.isPressed ? 0.985 : 1).opacity(c.isPressed ? 0.85 : 1).animation(OrbitMotion.quick, value: c.isPressed) }
}

// MARK: Hub contents

struct HubMessage<Action: View>: View {
    let symbol: String, title: String
    var detail: String?
    @ViewBuilder var action: Action
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 27, weight: .medium)).foregroundStyle(symbol == "checkmark" ? p.status(OrbitColor.good) : symbol.hasPrefix("excl") ? p.status(OrbitColor.danger) : p.accent.color).frame(height: 32).accessibilityHidden(true)
            Text(title).font(.system(size: title.count > 16 ? 17 : 23, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color).multilineTextAlignment(.center)
            if let detail { Text(detail).font(OrbitFont.caption).foregroundStyle(p.dim.color).multilineTextAlignment(.center) }
            action.padding(.top, 5)
        }
        .transition(.opacity)
    }
}
extension HubMessage where Action == EmptyView {
    init(symbol: String, title: String, detail: String? = nil) { self.init(symbol: symbol, title: title, detail: detail) { EmptyView() } }
}

struct HubProgress<Action: View>: View {
    let progress: ScanProgress, showsBytes: Bool
    @ViewBuilder var action: Action
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 4) {
            if showsBytes, progress.bytesFound > 0 {
                let t = ByteParts(progress.bytesFound)
                HubNumber(text: t.number, unit: t.unit, value: Double(progress.bytesFound), size: 40)
            } else if let f = progress.fraction { HubNumber(text: "\(Int(min(max(f, 0), 1) * 100))", unit: "%", value: f, size: 44) }
            else { Text("Scanning").font(.system(size: 23, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color) }
            Text(progress.step).font(.system(size: 13)).foregroundStyle(p.dim.color).lineLimit(2).multilineTextAlignment(.center).frame(minHeight: 18)
            action.padding(.top, 9)
        }
    }
}

struct HubDone: View {
    let outcome: ActionOutcome?
    var title: String?, deletedBytes: Int64 = 0
    let onDone: () -> Void
    @Environment(\.palette) private var p
    private var line: String {
        guard let o = outcome else { return "" }
        if o.wasDryRun { return "Test run, nothing was changed" }
        if let title { return title }
        if deletedBytes > 0 {
            if o.trashed.isEmpty { return "deleted from the Trash" }
            return "moved to Trash, \(ByteText.string(deletedBytes)) deleted for good"
        }
        let tasks = o.completedTasks.count
        if o.trashed.isEmpty { return tasks == 0 ? "Nothing was changed" : (tasks == 1 ? "task finished" : "tasks finished") }
        return "moved to Trash" + (tasks > 0 ? ", \(countText(tasks, "task")) finished" : "")
    }
    var body: some View {
        let o = outcome ?? ActionOutcome()
        VStack(spacing: 4) {
            if o.bytes > 0, !o.wasDryRun, !o.trashed.isEmpty { let t = ByteParts(o.bytes); HubNumber(text: t.number, unit: t.unit, value: Double(o.bytes), size: 40) }
            else if deletedBytes > 0 { let t = ByteParts(deletedBytes); HubNumber(text: t.number, unit: t.unit, value: Double(deletedBytes), size: 40) }
            else if o.trashed.isEmpty, !o.completedTasks.isEmpty, !o.wasDryRun { HubNumber(text: "\(o.completedTasks.count)", unit: "", value: Double(o.completedTasks.count), size: 46) }
            else { Image(systemName: o.trashed.isEmpty ? "circle.dotted" : "checkmark").font(.system(size: 27, weight: .semibold)).foregroundStyle(p.status(OrbitColor.good)).padding(.bottom, 4) }
            Text(line).font(.system(size: 13)).foregroundStyle(p.dim.color).multilineTextAlignment(.center)
            Button("Done", action: onDone).buttonStyle(PrimaryButtonStyle()).padding(.top, 10)
        }
    }
}

struct DoneNotes: View {
    let outcome: ActionOutcome?, canUndo: Bool
    var isRestoring = false
    let onUndo: () -> Void
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 11) {
            if canUndo {
                Button(isRestoring ? "Putting files back" : "Put everything back", action: onUndo).buttonStyle(GhostButtonStyle()).disabled(isRestoring).keyboardShortcut("z", modifiers: .command)
                Text("The space is free once you empty the Trash.").font(.system(size: 12.5)).foregroundStyle(p.dim.color)
            }
        }
        .frame(minHeight: 64, alignment: .top)
    }
}

struct PathTicker: View {
    let path: String?
    @Environment(\.palette) private var p
    var body: some View {
        Text(path ?? " ").font(.system(size: 12.5)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle).frame(maxWidth: 460, minHeight: 64, alignment: .top)
            .accessibilityLabel(path.map { "Checking \($0)" } ?? "")
    }
}

struct CoverChips: View {
    let section: SectionID
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 18) {
                ForEach(section.covers, id: \.text) { c in
                    HStack(spacing: 6) { Image(systemName: c.symbol).font(.system(size: 12, weight: .medium)); Text(c.text).font(.system(size: 12.5, weight: .medium)) }.foregroundStyle(p.ink.color.opacity(0.86))
                }
            }
            Text("Nothing is changed until you review it.").font(.system(size: 12.5)).foregroundStyle(p.dim.color)
        }
        .lineLimit(1).fixedSize().frame(minHeight: 64, alignment: .top)
    }
}
