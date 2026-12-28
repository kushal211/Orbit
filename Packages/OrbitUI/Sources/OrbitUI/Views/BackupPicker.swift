import OrbitCore
import SwiftUI
import UniformTypeIdentifiers

/// A small text button inside lists and headings.
struct LinkButton: View {
    let title: String
    var label: String?
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        Button(action: action) { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(p.accent.color).underline(hover).fixedSize().contentShape(Rectangle()) }
            .buttonStyle(PressStyle()).onHover { hover = $0 }.accessibilityLabel(label ?? title)
    }
}

extension ItemIcon {
    /// The app it belongs to, the folder itself, or its symbol.
    init(_ i: BackupItem, size: CGFloat) { self.init(url: (i.iconPath ?? (i.kind == .folder ? i.paths.first : nil)).map { URL(fileURLWithPath: $0) }, symbol: i.symbol, size: size) }
}

extension OrbitAppModel {
    /// The drive that holds a path. Nil when that drive is not connected.
    func volume(of path: String) -> VolumeInfo? {
        let v = lens.volumes.filter { path == $0.url.path || path.hasPrefix($0.url.path == "/" ? "/" : $0.url.path + "/") }.max { $0.url.path.count < $1.url.path.count }
        return v?.url.path == "/" && path.hasPrefix("/Volumes/") ? nil : v
    }
    var hasVolumes: Bool { !lens.volumes.isEmpty }
    var otherDrives: [VolumeInfo] { lens.volumes.filter { $0.url.path != "/" } }
}

// MARK: From here to there

/// What is saved, and where to.
struct RoutePanel: View {
    struct Share: Identifiable { let id: String, title: String, bytes: Int64 }
    let app: OrbitAppModel, model: BackupModel, shares: [Share]
    var isMeasuring = false
    /// The exact size, when it is known to be less than all shares together.
    var exact: Int64?
    @Environment(\.palette) private var p
    @State private var isPicking = false

    private var total: Int64 { exact ?? shares.reduce(0) { $0 + $1.bytes } }
    private var sorted: [Share] { shares.sorted { $0.bytes > $1.bytes } }

    var body: some View {
        HStack(spacing: 14) {
            from.frame(maxWidth: .infinity)
            Image(systemName: "arrow.right").font(.system(size: 14, weight: .bold)).foregroundStyle(shares.isEmpty ? p.dim.color : OrbitColor.onButton.color).frame(width: 36, height: 36)
                .background(Circle().fill(shares.isEmpty ? AnyShapeStyle(p.fill) : AnyShapeStyle(OrbitColor.button.color))).accessibilityHidden(true)
            to.frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 18).padding(.vertical, 13).panel(p)
    }
    private var from: some View {
        HStack(spacing: 14) {
            Image(systemName: "laptopcomputer").font(.system(size: 27, weight: .regular)).foregroundStyle(p.accent.color).frame(width: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("From this Mac").font(OrbitFont.caption).foregroundStyle(p.dim.color)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(shares.isEmpty ? "Nothing ticked" : isMeasuring && total == 0 ? "Measuring" : ByteText.string(total)).font(OrbitFont.number(21)).foregroundStyle(p.ink.color).contentTransition(.numericText()).lineLimit(1)
                    if isMeasuring, total > 0 { Text("measuring").font(OrbitFont.caption).foregroundStyle(p.dim.color) }
                }
                bar
                Text(shares.isEmpty ? "Tick what to save, or drop files here" : sorted.map(\.title).joined(separator: ", ")).font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.tail)
            }
            .animation(OrbitMotion.screen, value: total)
        }
        .help(sorted.map(\.title).joined(separator: "\n")).accessibilityElement(children: .combine)
    }
    private var bar: some View {
        GeometryReader { g in
            // A share too small to see is still in the names below.
            let seen = sorted.filter { total > 0 && Double($0.bytes) / Double(total) > 0.012 }, room = g.size.width - CGFloat(max(seen.count - 1, 0)) * 2, sum = Double(max(seen.reduce(0) { $0 + $1.bytes }, 1))
            HStack(spacing: 2) { ForEach(Array(seen.enumerated()), id: \.element.id) { n, s in Rectangle().fill(OrbitColor.segments[n % OrbitColor.segments.count].color).frame(width: max(room * Double(s.bytes) / sum, 0)) } }
                .frame(width: g.size.width, height: g.size.height, alignment: .leading).background(p.track)
        }
        .frame(height: 7).clipShape(Capsule(style: .circular)).accessibilityHidden(true)
    }
    private var to: some View {
        let folder = model.choices.folder, drive = folder.flatMap(app.volume)
        return HStack(spacing: 14) {
            FileIcon(url: drive?.url ?? URL(fileURLWithPath: "/"), size: 42).opacity(folder == nil ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("To").font(OrbitFont.caption).foregroundStyle(p.dim.color)
                        Text(folder.map(model.tilde) ?? "No folder chosen").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle).frame(height: 21).help(folder ?? "")
                    }
                    Spacer(minLength: 0)
                    change
                }
                GeometryReader { g in
                    let part = drive.map { $0.freeBytes > 0 ? min(Double(total) / Double($0.freeBytes), 1) : 1 } ?? 0
                    Capsule(style: .circular).fill(p.track).overlay(alignment: .leading) { Capsule(style: .circular).fill(part >= 1 ? OrbitColor.danger.color : p.accent.color).frame(width: total > 0 ? max(g.size.width * part, 7) : 0) }
                }
                .frame(height: 7).accessibilityHidden(true)
                Text(drive.map { total > 0 ? "Uses up to \(ByteText.string(total)) of \(ByteText.string($0.freeBytes)) free" : "\(ByteText.string($0.freeBytes)) free on \($0.name)" } ?? (folder == nil || !app.hasVolumes ? "An external drive is safest" : "This drive is not connected")).font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(1)
            }
        }
        .accessibilityElement(children: .contain)
    }
    private var change: some View {
        PillMenu(title: model.choices.folder == nil ? "Choose" : "Change", symbol: nil, label: "Folder to save in") {
            let known = model.choices.recentFolders.filter { $0 != model.choices.folder }
            ForEach(known, id: \.self) { f in Button(model.tilde(f)) { model.setSaveFolder(URL(fileURLWithPath: f)) } }
            ForEach(app.otherDrives.filter { $0.url.path != model.choices.folder && !known.contains($0.url.path) }) { v in Button("\(v.name), \(ByteText.string(v.freeBytes)) free") { model.setSaveFolder(v.url) } }
            Divider()
            Button("Choose another folder") { isPicking = true }
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { if let u = try? $0.get() { model.setSaveFolder(u) } }
    }
}

// MARK: Suggestions

/// A group that is ticked with one click.
private struct SuggestionCard: View {
    let symbol: String, title: String, detail: String, help: String, state: ScanItem.Selection
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            HStack(spacing: 9) {
                ViewThatFits(in: .horizontal) { HStack(spacing: 9) { ItemIcon(url: nil, symbol: symbol, size: 32); text }; text }
                Spacer(minLength: 0)
                CheckMark(state: state, size: 17).frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(10).frame(height: 54)
            .background(shape.fill(state == .all ? OrbitColor.button.color.opacity(p.isDark ? 0.16 : 0.2) : hover ? p.hover : p.fill))
            .overlay(shape.strokeBorder(state == .all ? OrbitColor.button.mixed(.black, p.isDark ? 0 : 0.18).color : p.line, lineWidth: 1)).contentShape(shape)
        }
        .buttonStyle(PressStyle()).onHover { hover = $0 }.help(help)
        .accessibilityLabel(title).accessibilityValue("\(state.spoken), \(detail)")
    }
    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).fixedSize()
            // Only the title decides if the symbol fits.
            Text(detail).font(.system(size: 11.5)).foregroundStyle(p.dim.color).lineLimit(1).frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension ScanItem.Selection { var spoken: String { switch self { case .all: "Selected"; case .some: "Partly selected"; case .none: "Not selected" } } }

// MARK: The picker

struct BackupPicker: View {
    let app: OrbitAppModel
    @Bindable var model: BackupModel
    @Environment(\.palette) private var p
    @State private var isTargeted = false
    @State private var isPicking = false

    var body: some View {
        let chosen = model.chosen
        VStack(alignment: .leading, spacing: 10) {
            if let t = model.problem { NoticeBar(symbol: "exclamationmark.circle", text: t, tint: OrbitColor.danger, onClose: { model.problem = nil }) }
            if let u = model.leftovers.first {
                NoticeBar(symbol: "doc.badge.clock", text: "\(countText(model.leftovers.count, "unfinished item")) from an earlier backup or restore \(model.leftovers.count == 1 ? "is" : "are") still there: \(model.leftovers.prefix(3).map { model.tilde($0.path) }.joined(separator: ", "))", action: ("Show in Finder", { app.reveal(u) }))
            }
            if !app.hasFullDiskAccess { NoticeBar(symbol: "lock", text: "Full Disk Access is off, so some folders cannot be read and sizes appear only for what you tick.", action: ("Turn it on", { app.isShowingOnboarding = true })) }
            RoutePanel(app: app, model: model, shares: chosen.map { .init(id: $0.id, title: $0.title, bytes: $0.bytes ?? 0) }, isMeasuring: model.isMeasuring)
            ListTitle(text: "Suggested").padding(.leading, 4).padding(.bottom, -4)
            suggested
            if let c = chosen.first(where: { $0.id == model.viewing }) { BackupContents(app: app, model: model, item: c) } else { list }
            footer(chosen.isEmpty)
        }
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OrbitColor.segments[3].color, lineWidth: 2).padding(-6).opacity(isTargeted ? 1 : 0).allowsHitTesting(false))
        .dropDestination(for: URL.self) { u, _ in model.add(u); return !u.isEmpty } isTargeted: { isTargeted = $0 }
    }

    // MARK: Suggested

    private var suggested: some View {
        HStack(spacing: 8) {
            if !model.homeFolders.isEmpty {
                let n = model.homeFolders.filter { model.homeStateCounts($0) }.count
                SuggestionCard(symbol: "house", title: "All Home folders", detail: n > 0 ? "\(n) of \(model.homeFolders.count) ticked" : size("\(countText(model.homeFolders.count, "folder"))", model.homeBytes),
                               help: model.homeFolders.map(\.name).joined(separator: ", ") + "\n\nHidden folders such as Library, and files directly in Home, are not included.", state: model.homeState) { model.toggleHome() }
            }
            group("sparkles", "AI agents", model.agents, size(countText(model.agents.count, "tool"), model.agentBytes))
            group("key", "Signing files", model.signing, "Certificates, profiles")
            if let last = model.choices.last {
                let n = last.count
                SuggestionCard(symbol: "clock.arrow.circlepath", title: "Last backup", detail: n == 1 ? "Same item" : "Same \(n) items", help: model.lastNames.joined(separator: ", ") + "\n\nReplaces what is ticked now. What you left out last time is left out again.", state: model.isLast ? .all : .none) { model.toggleLast() }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Suggested")
    }
    @ViewBuilder private func group(_ symbol: String, _ title: String, _ items: [BackupItem], _ detail: String) -> some View {
        if !items.isEmpty {
            let n = items.filter { model.choices.groups.contains($0.id) }.count
            SuggestionCard(symbol: symbol, title: title, detail: n > 0 ? "\(n) of \(items.count) ticked" : detail, help: items.map(\.title).joined(separator: ", "), state: model.state(items)) { model.toggle(items) }
        }
    }
    private func size(_ t: String, _ b: Int64?) -> String { b.map { "\(t), \(ByteText.string($0))" } ?? t }

    // MARK: The list

    private var tabs: [(value: String, title: String)] { [(model.home, "Home"), ("/", app.lens.systemVolume?.name ?? "Macintosh HD")] + app.otherDrives.map { ($0.url.path, $0.name) } }
    private var tab: Binding<String> {
        Binding(get: { model.folder == model.home || model.folder.hasPrefix(model.home + "/") ? model.home : app.volume(of: model.folder)?.url.path ?? "/" }, set: { t in Task { await model.open(t) } })
    }
    private var mode: Binding<Bool> { Binding(get: { model.choices.showsList }, set: { model.setShowsList($0) }) }

    private func bar(tabsShown: Bool, label: Bool) -> some View {
        HStack(spacing: 9) {
            if tabsShown { Segments(options: tabs, selection: tab, symbols: Dictionary(uniqueKeysWithValues: tabs.map { ($0.value, $0.value == model.home ? "house" : $0.value == "/" ? "internaldrive" : "externaldrive") })) }
            else { PillMenu(title: tabs.first { $0.value == tab.wrappedValue }?.title ?? "Home", symbol: "internaldrive", label: "Place") { ForEach(tabs, id: \.value) { t in Button(t.title) { tab.wrappedValue = t.value } } } }
            Button { isPicking = true } label: { Label("From Finder", systemImage: "plus") }.buttonStyle(GhostButtonStyle(compact: true)).help("Choose files and folders in a window of macOS. You can also drag them here.").fixedSize()
            Spacer(minLength: 0)
            if !model.choices.isEmpty { Button("Clear") { model.clear() }.buttonStyle(GhostButtonStyle(compact: true)).help("Untick everything").fixedSize() }
            HStack(spacing: 6) {
                Toggle("Hidden files", isOn: Binding(get: { model.choices.showsHidden }, set: { model.setShowsHidden($0) })).toggleStyle(OrbitSwitch()).labelsHidden().help("Show hidden files")
                if label { Text("Hidden files").font(.system(size: 12)).foregroundStyle(p.dim.color).fixedSize().accessibilityHidden(true) }
                else { Image(systemName: "eye").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim.color).help("Show hidden files").accessibilityHidden(true) }
            }
            Segments(options: [(false, "Icons"), (true, "List")], selection: mode, symbols: [false: "square.grid.3x2", true: "list.bullet"], showsTitles: false)
        }
    }
    private var list: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) { bar(tabsShown: true, label: true); bar(tabsShown: true, label: false); bar(tabsShown: false, label: false) }.padding(.horizontal, 10).frame(height: 46)
            Rectangle().fill(p.line).frame(height: 1)
            if model.folder != tab.wrappedValue { trail }
            Group {
                let sections = model.sections
                if !model.isAtHome, model.entries == nil { ListMessage(symbol: "lock", title: "This folder cannot be read", detail: "macOS did not let Orbit look inside. Full Disk Access may help.") }
                else if sections.allSatisfy({ $0.rows.isEmpty }) { ListMessage(symbol: model.hasLoaded ? "folder" : nil, title: model.hasLoaded ? "Nothing here" : "Reading the folder", detail: model.hasLoaded ? "Hidden files are shown only when the switch is on." : "") }
                else { ScrollView { VStack(alignment: .leading, spacing: 12) { ForEach(sections) { section($0) } }.padding(10) }.id(model.folder).modifier(EdgeFade()) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { if let u = try? $0.get() { model.add(u) } }
        .accessibilityElement(children: .contain).accessibilityLabel("Files on this Mac")
    }
    private var trail: some View {
        HStack(spacing: 5) {
            let t = model.trail
            ForEach(Array(t.enumerated()), id: \.element.path) { n, t0 in
                if n > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(p.dim.color).accessibilityHidden(true) }
                Button { Task { await model.open(t0.path) } } label: { Text(t0.path == "/" ? app.lens.systemVolume?.name ?? t0.name : t0.name).font(.system(size: 12.5, weight: n == t.count - 1 ? .semibold : .medium)).foregroundStyle(n == t.count - 1 ? p.ink.color : p.dim.color).lineLimit(1).truncationMode(.middle) }.buttonStyle(PressStyle()).help(t0.path)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.top, 9)
    }
    @ViewBuilder private func section(_ s: BackupModel.PickSection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !s.title.isEmpty {
                HStack(spacing: 11) {
                    ListTitle(text: s.title)
                    if model.canToggle(s) { let all = model.state(s) == .all; LinkButton(title: all ? "Untick all" : "Select all", label: "\(all ? "Untick all" : "Select all"), \(s.title)") { model.toggle(s) } }
                }
                .padding(.leading, 6)
            }
            if model.choices.showsList {
                let top = s.rows.compactMap(\.bytes).max() ?? 0
                LazyVStack(spacing: 1) { ForEach(s.rows) { PickLine(app: app, model: model, row: $0, share: top > 0 ? Double($0.bytes ?? 0) / Double(top) : 0) } }
            } else { LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 4)], alignment: .leading, spacing: 4) { ForEach(s.rows) { PickTile(app: app, model: model, row: $0) } } }
            if s.id == "agents" {
                Text("Is a tool missing? Turn on Hidden files and tick its folder. Logins kept in the macOS keychain are not included, so you may have to sign in again after a restore.")
                    .font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6).padding(.top, 5)
            }
        }
    }

    private func footer(_ isEmpty: Bool) -> some View {
        let folder = model.choices.folder
        return HStack(spacing: 10) {
            Group {
                if folder == nil { Text("Choose where to save first.").foregroundStyle(p.status(OrbitColor.button)) }
                else if app.hasVolumes, app.volume(of: folder!) == nil { Text("The drive to save on is not connected.").foregroundStyle(p.status(OrbitColor.button)) }
                else if app.volume(of: folder!)?.url.path == "/" { Text("\(Text("This saves on the same disk as your files.").fontWeight(.semibold).foregroundStyle(p.status(OrbitColor.button))) An external drive is safer.").foregroundStyle(p.dim.color) }
                else { Text("Nothing is written before you confirm.").foregroundStyle(p.dim.color) }
            }
            .font(.system(size: 12.5)).lineLimit(2)
            Spacer(minLength: 8)
            Button("Review and back up") { model.prepare() }.buttonStyle(PrimaryButtonStyle()).disabled(isEmpty || folder == nil).help(folder == nil ? "Choose where to save first" : isEmpty ? "Tick something first" : "Nothing is written before you confirm").fixedSize()
        }
    }
}

// MARK: One thing to tick

extension BackupModel.PickRow {
    fileprivate var icon: URL? { iconPath.map { URL(fileURLWithPath: $0) } }
    /// Shown for what is ticked or cannot be ticked, and otherwise under the pointer.
    fileprivate func link(hover: Bool, always: Bool) -> String? {
        guard let inside else { return nil }
        if leftOut > 0 { return "\(leftOut) left out" }
        return inside == .choose ? (state != .none || hover ? "Choose files" : nil) : always || hover || locked != nil || state == .some ? "Open" : nil
    }
    fileprivate var spoken: String { [locked ?? state.spoken, bytes.map(ByteText.string), leftOut > 0 ? "\(leftOut) left out" : nil, note].compactMap { $0 }.joined(separator: ", ") }
}

private struct PickActions: ViewModifier {
    let app: OrbitAppModel, model: BackupModel, row: BackupModel.PickRow
    private var inside: String { row.inside == .choose ? "Choose files" : "Open" }
    func body(content: Content) -> some View {
        content
            .contextMenu { if row.inside != nil { Button(inside) { model.look(row) } }; if let q = row.path { Button("Show in Finder") { app.reveal(URL(fileURLWithPath: q)) } } }
            .accessibilityActions { if row.inside != nil { Button(inside) { model.look(row) } } }
    }
}

private struct TileName: View {
    let title: String
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        Button(action: action) { Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(p.ink.color).underline(hover).lineLimit(1).truncationMode(.middle).contentShape(Rectangle()) }
            .buttonStyle(.plain).onHover { hover = $0 }.help("Open \(title)").accessibilityLabel("Open \(title)")
    }
}

private struct PickTile: View {
    let app: OrbitAppModel, model: BackupModel, row: BackupModel.PickRow
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        let opens = row.path != nil && row.inside != nil, on = row.state == .all && row.locked == nil, shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        Button { if row.locked != nil { model.look(row) } else { model.toggle(row) } } label: {
            VStack(spacing: 3) {
                ItemIcon(url: row.icon, symbol: row.symbol, size: 42).padding(.bottom, 2)
                Text(row.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle).opacity(opens ? 0 : 1)
                Text(second).font(OrbitFont.number(11.5, .medium)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle)
                Color.clear.frame(height: 15)
            }
            .frame(maxWidth: .infinity).padding(.horizontal, 5).padding(.top, 10).padding(.bottom, 6)
            .background(shape.fill(on ? OrbitColor.button.color.opacity(p.isDark ? 0.15 : 0.2) : hover ? p.hover : .clear))
            .overlay(shape.strokeBorder(on ? OrbitColor.button.mixed(.black, p.isDark ? 0 : 0.18).color : .clear, lineWidth: 1))
            .overlay(alignment: .topTrailing) { if row.locked == nil, hover || row.state != .none { CheckMark(state: row.state, size: 17).padding(7) } }
            .contentShape(shape)
        }
        .buttonStyle(PressStyle()).help([row.help, row.note, row.locked].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityLabel(row.title).accessibilityValue(row.spoken)
        .modifier(PickActions(app: app, model: model, row: row))
        // The name of a folder opens it; the rest of the tile ticks it.
        .overlay(alignment: .top) { if opens { TileName(title: row.title) { model.click(row) }.padding(.horizontal, 5).padding(.top, 57) } }
        .overlay(alignment: .bottom) { if let t = row.link(hover: hover, always: !model.isAtHome) { LinkButton(title: t, label: "\(t), \(row.title)") { model.look(row) }.padding(.bottom, 6) } }
        .onHover { hover = $0 }
    }
    private var second: String { row.locked.map { $0.hasPrefix("Included") || $0.hasPrefix("Left out") ? $0 : "Open to choose" } ?? row.bytes.map(ByteText.string) ?? (row.id == "certificates" ? "Keychain" : row.state != .none ? "Measuring" : " ") }
}

private struct PickLine: View {
    let app: OrbitAppModel, model: BackupModel, row: BackupModel.PickRow, share: Double
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        let on = row.state == .all && row.locked == nil
        HStack(spacing: 6) {
            CheckButton(state: row.state, label: row.title, size: 16, disabledReason: row.locked) { model.toggle(row) }.modifier(PickActions(app: app, model: model, row: row))
            Button { model.click(row) } label: {
                HStack(spacing: 9) {
                    ItemIcon(url: row.icon, symbol: row.symbol, size: 24)
                    Text(row.title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle)
                    if let t = row.locked ?? row.note { Text(t).font(.system(size: 11.5)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle) }
                    Spacer(minLength: 6)
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help([row.help, row.note, row.locked].compactMap { $0 }.joined(separator: "\n")).accessibilityHidden(true)
            if let t = row.link(hover: hover, always: !model.isAtHome) { LinkButton(title: t, label: "\(t), \(row.title)") { model.look(row) }.padding(.trailing, 6) }
            ShareBar(share: share, color: p.accent)
            Text(row.bytes.map(ByteText.string) ?? (row.id == "certificates" ? "Keychain" : row.state != .none && row.locked == nil ? "Measuring" : "")).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).frame(width: 72, alignment: .trailing)
        }
        .padding(.leading, 4).padding(.trailing, 10).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? OrbitColor.button.color.opacity(p.isDark ? 0.15 : 0.2) : hover ? p.hover : .clear)).onHover { hover = $0 }
    }
}
