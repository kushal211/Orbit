import SwiftUI
import OrbitCore

struct StartupScreen: View {
    let app: OrbitAppModel
    @Bindable var model: StartupModel
    @Environment(\.palette) private var p
    init(app: OrbitAppModel) { self.app = app; model = app.startup }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: SectionID.startup.title, subtitle: SectionID.startup.subtitle) { EmptyView() }
            NoticeBar(symbol: "info.circle", text: "Apps added under Open at Login are kept by macOS and can only be seen in System Settings.", tint: OrbitColor.segments[3], action: ("Open", { app.openLoginItems() }))
            HStack(spacing: 10) {
                Segments(options: [(.all, "All \(model.count(.all))"), (.on, "On \(model.count(.on))"), (.off, "Off \(model.count(.off))")], selection: $model.tab)
                Spacer(minLength: 4)
                SearchField(text: $model.query, prompt: "Search startup programs", request: app.searchRequest).frame(minWidth: 120, maxWidth: 220)
                SymbolButton(symbol: "arrow.clockwise", label: "Look again", size: 28) { model.reload() }
            }
            VStack(spacing: 0) { list.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
        }
        .onAppear { model.loadIfNeeded() }
    }

    @ViewBuilder private var list: some View {
        if model.state == .failed { ListMessage(symbol: "exclamationmark.triangle", title: "The list could not be read", detail: "macOS did not answer. Try again in a moment.") }
        else if model.items.isEmpty, model.state != .loaded { ListMessage(symbol: nil, title: "Looking for startup programs", detail: "Checking login items and background items.") }
        else if model.visible.isEmpty {
            ListMessage(symbol: model.query.isEmpty ? "checkmark.circle" : "magnifyingglass", title: model.query.isEmpty ? "Nothing here" : "No match for “\(model.query)”", detail: model.query.isEmpty ? "No startup programs are in this list." : "Search looks at names and identifiers.")
        } else {
            ScrollView { LazyVStack(spacing: 0) { ForEach(model.visible) { StartupRow(app: app, model: model, item: $0) } }.padding(6) }
        }
    }
}

struct StartupRow: View {
    let app: OrbitAppModel, model: StartupModel, item: StartupItem
    @Environment(\.palette) private var p
    @State private var hover = false

    var body: some View {
        let open = model.expanded.contains(item.id)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { withAnimation(OrbitMotion.quick) { model.toggleExpanded(item.id) } } label: {
                    HStack(spacing: 12) {
                        if let u = item.iconURL { FileIcon(url: u, size: 38) } else {
                            Image(systemName: "gearshape.2").font(.system(size: 16, weight: .medium)).foregroundStyle(p.dim.color).frame(width: 38, height: 38).background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.fill))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle)
                            Text(item.title == item.label ? item.kind : "\(item.kind)  ·  \(item.label)").font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle)
                            if let f = model.failures[item.id] { Text(f).font(OrbitFont.caption).foregroundStyle(p.status(OrbitColor.danger)) }
                        }
                        Spacer(minLength: 8)
                        Chevron(open: open)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint(open ? "Hides its files" : "Shows its files")
                control.frame(width: 92, alignment: .trailing)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? p.hover : .clear)).onHover { hover = $0 }
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    if let why { Text(why).font(OrbitFont.caption).foregroundStyle(p.dim.color).padding(.leading, 6) }
                    ForEach(item.paths) { e in PathRowView(entry: e, showsCheckbox: false, onToggle: {}, onReveal: { app.reveal(e.url) }) }
                }
                .padding(.leading, 54).padding(.bottom, 10).transition(.opacity)
            }
        }
    }

    private var why: String? { switch item.control { case .toggle: item.paths.isEmpty ? "No file on this Mac explains this item." : nil; case .settings(let r), .locked(let r): r } }

    @ViewBuilder private var control: some View {
        switch item.control {
        case .toggle:
            if model.changing.contains(item.id) { ProgressView().controlSize(.small) } else {
                Toggle(item.title, isOn: Binding(get: { item.isOn }, set: { on in Task { if let t = await model.set(item, on: on) { app.say(t) } } })).toggleStyle(OrbitSwitch()).labelsHidden()
                    .help(item.isOn ? "Turn off" : "Turn on")
            }
        case .settings(let r):
            HStack(spacing: 6) {
                Text(item.isOn ? "On" : "Off").font(OrbitFont.caption).foregroundStyle(p.dim.color)
                SymbolButton(symbol: "gearshape", label: "Change \(item.title) in System Settings", size: 28) { app.openLoginItems() }.help(r)
            }
        case .locked(let r):
            HStack(spacing: 6) { Text(item.isOn ? "On" : "Off").font(OrbitFont.caption); Image(systemName: "lock").font(.system(size: 12, weight: .medium)).frame(width: 28) }.foregroundStyle(p.dim.color).help(r)
        }
    }
}
