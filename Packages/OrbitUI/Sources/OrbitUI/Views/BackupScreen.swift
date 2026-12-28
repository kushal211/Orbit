import OrbitCore
import SwiftUI
import UniformTypeIdentifiers

struct BackupScreen: View {
    let app: OrbitAppModel
    @Bindable var backup: BackupModel
    let restore: RestoreModel
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: SectionID.backup.title, subtitle: backup.isShowingRestore ? "Bring files back from a .tar.gz archive." : SectionID.backup.subtitle) {
                Segments(options: [(false, "Back up"), (true, "Restore")], selection: $backup.isShowingRestore)
            }
            if backup.isShowingRestore { RestorePane(app: app, model: restore) } else { pane }
        }
        .task { await backup.load(measuresAll: app.hasFullDiskAccess) }
    }

    @ViewBuilder private var pane: some View {
        switch backup.phase {
        case .picking: BackupPicker(app: app, model: backup)
        case .preparing: StepRing(progress: ScanProgress(step: "Looking at every file"), title: "Checking", path: nil, note: "Nothing is written yet.", stop: ("Cancel", { backup.back() }))
        case .review: if let plan = backup.plan { BackupReview(app: app, model: backup, plan: plan) }
        case .running(let r):
            StepRing(progress: ScanProgress(fraction: r.fraction, step: r.title.isEmpty ? "Starting" : "\(r.title), \(r.index) of \(r.count)"), title: nil, path: backup.isFinishing ? nil : line(r), note: backup.isFinishing ? "Every archive was read back and checked." : "You can use the rest of Orbit or close the window. The backup goes on.", isFinished: backup.isFinishing, stop: ("Stop", { backup.stop() }))
        case .done(let r): BackupDone(app: app, model: backup, report: r)
        }
    }
    private func line(_ r: BackupProgress) -> String {
        switch r.step {
        case .listing: "Listing the files"; case .checking: "Reading the archive back to check it"; case .exporting: "macOS may ask for your login password, once for each key"
        case .writing: r.path.map(backup.tilde) ?? "Writing"
        }
    }
}

/// A ring with one running step.
struct StepRing: View {
    let progress: ScanProgress, title: String?, path: String?, note: String
    var isFinished = false
    let stop: (title: String, run: () -> Void)
    @Environment(\.palette) private var p
    var body: some View {
        GeometryReader { g in
            VStack(spacing: 16) {
                OrbitRing(mode: .progress(progress.fraction)) {
                    if isFinished { HubMessage(symbol: "checkmark", title: "Done") }
                    else if let title { HubMessage(symbol: "magnifyingglass", title: title, detail: progress.step) { Button(stop.title, action: stop.run).buttonStyle(GhostButtonStyle(compact: true)) } }
                    else { HubProgress(progress: ScanProgress(fraction: progress.fraction ?? 0, step: progress.step), showsBytes: false) { Button(stop.title, action: stop.run).buttonStyle(GhostButtonStyle(compact: true)) } }
                }
                .background { if isFinished { FinishWave() } }
                .frame(width: min(g.size.height - 90, g.size.width, OrbitSize.ring), height: min(g.size.height - 90, g.size.width, OrbitSize.ring))
                VStack(spacing: 4) {
                    if let path { Text(path).font(.system(size: 12.5)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle).frame(maxWidth: 460) }
                    Text(note).font(OrbitFont.caption).foregroundStyle(p.dim.color)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// A small heading over a list.
struct ListTitle: View {
    let text: String
    @Environment(\.palette) private var p
    var body: some View { Text(text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(p.dim.color).accessibilityAddTraits(.isHeader) }
}

// MARK: Picking

private struct BackupPicker: View {
    let app: OrbitAppModel
    @Bindable var model: BackupModel
    @Environment(\.palette) private var p
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = model.problem { NoticeBar(symbol: "exclamationmark.circle", text: t, tint: OrbitColor.danger, onClose: { model.problem = nil }) }
            if let u = model.leftovers.first {
                NoticeBar(symbol: "doc.badge.clock", text: "\(countText(model.leftovers.count, "unfinished item")) from an earlier backup or restore \(model.leftovers.count == 1 ? "is" : "are") still there: \(model.leftovers.prefix(3).map { model.tilde($0.path) }.joined(separator: ", "))", action: ("Show in Finder", { app.reveal(u) }))
            }
            if !app.hasFullDiskAccess { NoticeBar(symbol: "lock", text: "Full Disk Access is off, so some folders cannot be read and sizes appear only for what you tick.", action: ("Turn it on", { app.isShowingOnboarding = true })) }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    ListTitle(text: "Suggested")
                    VStack(spacing: 6) {
                        if !model.homeFolders.isEmpty {
                            let names = model.homeFolders.map(\.name).joined(separator: ", ")
                            WideTile(title: "All Home folders", symbol: "house", names: names, help: names + "\n\nHidden folders such as Library, and files directly in Home, are not included. Tick those below.", state: model.homeState, bytes: model.homeBytes) { model.toggleHome() }
                        }
                        if !model.agents.isEmpty {
                            let names = model.agents.map(\.title).joined(separator: ", ")
                            WideTile(title: "All AI agents", symbol: "sparkles", names: names, help: names, state: model.agentState, bytes: model.agentBytes, more: (model.isShowingAgents && model.viewing == nil ? "Show files" : "Choose", { if model.viewing != nil { model.view(nil); model.isShowingAgents = true } else { model.isShowingAgents.toggle() } })) { model.toggleAgents() }
                        }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) { ForEach(model.otherSuggestions) { SuggestionTile(model: model, item: $0) } }
                    }
                    if let c = model.chosen.first(where: { $0.id == model.viewing }) { BackupContents(app: app, model: model, item: c) } else if model.isShowingAgents { agents } else { browser }
                }
                side.frame(width: 268)
            }
        }
    }

    private var agents: some View {
        VStack(spacing: 0) {
            HStack { Text("AI agents on this Mac").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(p.ink.color).accessibilityAddTraits(.isHeader); Spacer(); Text(countText(model.agents.count, "tool") + " found").font(.system(size: 12)).foregroundStyle(p.dim.color) }
                .padding(.horizontal, 14).frame(height: 44)
            Rectangle().fill(p.line).frame(height: 1)
            AgentList(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }
    private var browser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Array(model.trail.enumerated()), id: \.element.path) { n, t in
                    if n > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(p.dim.color).accessibilityHidden(true) }
                    Button { Task { await model.open(t.path) } } label: { Text(t.name).font(.system(size: 12.5, weight: n == model.trail.count - 1 ? .semibold : .medium)).foregroundStyle(n == model.trail.count - 1 ? p.ink.color : p.dim.color).lineLimit(1).truncationMode(.middle) }.buttonStyle(PressStyle()).help(t.path)
                }
                Spacer(minLength: 8)
                PillMenu(title: "Go to", symbol: nil, label: "Go to") {
                    Button("Home") { Task { await model.open(model.home) } }
                    ForEach(app.lens.volumes) { v in Button(v.name) { Task { await model.open(v.url.path) } } }
                }
                Toggle("Show hidden files", isOn: Binding(get: { model.choices.showsHidden }, set: { model.setShowsHidden($0) })).toggleStyle(OrbitSwitch()).labelsHidden().help("Show hidden files")
                Text("Hidden files").font(.system(size: 12)).foregroundStyle(p.dim.color).fixedSize().accessibilityHidden(true)
            }
            .padding(.leading, 14).padding(.trailing, 12).frame(height: 44)
            Rectangle().fill(p.line).frame(height: 1)
            Group {
                if let e = model.entries {
                    if e.isEmpty { ListMessage(symbol: "folder", title: model.hasLoaded ? "Nothing here" : "Reading the folder", detail: model.hasLoaded ? "Hidden files are shown only when the switch is on." : "") }
                    else { ScrollView { LazyVStack(spacing: 0) { ForEach(e) { BrowserRow(model: model, entry: $0) } }.padding(6) }.id(model.folder) }
                } else { ListMessage(symbol: "lock", title: "This folder cannot be read", detail: "macOS did not let Orbit look inside. Full Disk Access may help.") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OrbitColor.segments[3].color, lineWidth: 2).opacity(isTargeted ? 1 : 0).allowsHitTesting(false))
        .dropDestination(for: URL.self) { u, _ in model.add(u); return !u.isEmpty } isTargeted: { isTargeted = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel("Files on this Mac")
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack { ListTitle(text: "Save to"); Spacer(); PickButton(title: model.choices.folder == nil ? "Choose" : "Change", types: [.folder]) { model.setSaveFolder($0) } }
                if let f = model.choices.folder {
                    Text(PathText.breakable(model.tilde(f))).font(.system(size: 12.5)).foregroundStyle(p.ink.color).lineLimit(3).help(f)
                    if let v = volume(f) { Text("\(ByteText.string(v.freeBytes)) free on \(v.name)").font(OrbitFont.caption).foregroundStyle(p.dim.color) }
                } else { Text("No folder chosen yet. An external drive is safest.").font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(14)
            Rectangle().fill(p.line).frame(height: 1)
            if model.chosen.isEmpty { ListMessage(symbol: "checklist", title: "Nothing ticked", detail: "Tick suggested items, or files and folders below them. You can also drag them in from Finder.") }
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.chosen) { c in ChosenRow(model: model, item: c) }
                    }
                    .padding(.vertical, 4)
                }
                .modifier(EdgeFade())
            }
            VStack(alignment: .leading, spacing: 9) {
                Text(model.isMeasuring ? "Measuring the size" : model.chosen.isEmpty ? " " : "\(ByteText.string(model.chosenBytes)) before compression").font(OrbitFont.number(12.5, .semibold)).foregroundStyle(p.ink.color)
                Button { model.prepare() } label: { Text("Review and back up").frame(maxWidth: .infinity) }.buttonStyle(PrimaryButtonStyle()).disabled(model.chosen.isEmpty || model.choices.folder == nil)
                    .help(model.choices.folder == nil ? "Choose where to save first" : "Nothing is written before you confirm")
            }
            .padding(14).background(p.isDark ? Color.black.opacity(0.17) : p.fill).overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
        }
        .frame(maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }
    private func volume(_ path: String) -> VolumeInfo? { app.lens.volumes.filter { path == $0.url.path || path.hasPrefix($0.url.path == "/" ? "/" : $0.url.path + "/") }.max { $0.url.path.count < $1.url.path.count } }
}

/// One box for many things, as wide as the list.
private struct WideTile: View {
    let title: String, symbol: String, names: String, help: String, state: ScanItem.Selection, bytes: Int64?
    var more: (title: String, run: () -> Void)?
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        HStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 9) {
                    CheckMark(state: state, size: 16)
                    Image(systemName: symbol).font(.system(size: 12.5, weight: .medium)).foregroundStyle(p.dim.color).frame(width: 20)
                    Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).fixedSize()
                    Text(names).font(.system(size: 11.5)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let bytes { Text(ByteText.string(bytes)).font(OrbitFont.number(11.5, .medium)).foregroundStyle(p.dim.color).fixedSize() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle()).help(help)
            .accessibilityLabel(title).accessibilityValue(state == .all ? "Selected" : state == .some ? "Partly selected" : "Not selected").accessibilityHint(names)
            if let more { Button(more.title, action: more.run).buttonStyle(GhostButtonStyle(compact: true)).fixedSize() }
        }
        .padding(.leading, 11).padding(.trailing, more == nil ? 11 : 5).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? p.hover : p.fill)).overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.line, lineWidth: 1))
        .onHover { hover = $0 }
    }
}

/// Every AI tool that was found, with its places.
private struct AgentList: View {
    let model: BackupModel
    @Environment(\.palette) private var p
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.agents) { a in
                    HStack(alignment: .top, spacing: 6) {
                        CheckButton(state: model.isTicked(a), label: a.title, size: 16) { model.toggle(a) }
                        Button { model.toggle(a) } label: {
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: a.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(p.dim.color).frame(width: 22, height: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(a.title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color)
                                    if let n = a.note { Text(n).font(.system(size: 11.5)).foregroundStyle(p.ink.color.opacity(0.85)).fixedSize(horizontal: false, vertical: true) }
                                    ForEach(a.paths, id: \.self) { Text(PathText.breakable(model.tilde($0))).font(.system(size: 11.5)).foregroundStyle(p.dim.color).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true) }
                                }
                                Spacer(minLength: 6)
                                if let b = model.size(a) { Text(ByteText.string(b)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).fixedSize() }
                            }
                            .padding(.top, 5).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityHidden(true)
                    }
                    .padding(.leading, 4).padding(.trailing, 12).padding(.bottom, 7)
                }
                Text("A tool is missing? Tick its folder in the file list. Hidden folders appear with the Hidden files switch. Logins kept in the macOS keychain are not included, so you may have to sign in again after a restore.")
                    .font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8)
            }
            .padding(6)
        }
    }
}

private struct SuggestionTile: View {
    let model: BackupModel, item: BackupItem
    @Environment(\.palette) var p
    @State private var hover = false
    var body: some View {
        let state = model.isTicked(item)
        Button { model.toggle(item) } label: {
            HStack(spacing: 9) {
                CheckMark(state: state, size: 16)
                // In a narrow window the size goes first, then the symbol. The name always stays whole.
                ViewThatFits(in: .horizontal) { label(symbol: true, size: true); label(symbol: true, size: false); label(symbol: false, size: false) }
            }
            .padding(.horizontal, 11).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? p.hover : p.fill)).overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).onHover { hover = $0 }.help(item.kind == .certificates ? "Certificates of the login keychain" : item.paths.map(model.tilde).joined(separator: "\n"))
        .accessibilityLabel(item.title).accessibilityValue(state == .all ? "Selected" : state == .some ? "Partly selected" : "Not selected")
    }
}

private extension SuggestionTile {
    func label(symbol: Bool, size: Bool) -> some View {
        HStack(spacing: 9) {
            if symbol { Image(systemName: item.symbol).font(.system(size: 12.5, weight: .medium)).foregroundStyle(p.dim.color).frame(width: 20) }
            Text(item.title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            if size, item.kind != .certificates, let b = model.size(item) { Text(ByteText.string(b)).font(OrbitFont.number(11.5, .medium)).foregroundStyle(p.dim.color).fixedSize() }
        }
    }
}

private struct BrowserRow: View {
    let model: BackupModel, entry: BrowserEntry
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        let group = model.coveredBy(entry.path), state = group != nil ? .all : model.choices.state(entry.path)
        let place = group.map { model.choices.partState(entry.path) == .none ? "Left out of \($0)" : "Included in \($0)" }
        HStack(spacing: 6) {
            CheckButton(state: state, label: entry.name, size: 16, disabledReason: entry.lockedReason ?? place) { model.toggle(entry) }
            Button { if entry.isFolder { Task { await model.open(entry.path) } } else { model.toggle(entry) } } label: {
                HStack(spacing: 9) {
                    FileIcon(url: URL(fileURLWithPath: entry.path), size: 22)
                    Text(entry.name).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle)
                    if let place { Text(place).font(.system(size: 11.5)).foregroundStyle(p.dim.color).lineLimit(1) }
                    Spacer(minLength: 6)
                    if let b = model.sizes[entry.path] { Text(ByteText.string(b)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).fixedSize() }
                    if entry.isFolder { Chevron(open: false) } else { Color.clear.frame(width: 22, height: 1) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint(entry.isFolder ? "Opens the folder" : "Ticks the file")
        }
        .padding(.leading, 4).padding(.trailing, 6).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? p.hover : .clear)).onHover { hover = $0 }
    }
}

// MARK: Review

private struct BackupReview: View {
    let app: OrbitAppModel
    @Bindable var model: BackupModel
    let plan: BackupPlan
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 11) {
                        ItemIcon(url: nil, symbol: "externaldrive", size: 34, tint: OrbitColor.segments[3])
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PathText.breakable(model.tilde(plan.folder.path))).font(OrbitFont.headline).foregroundStyle(p.ink.color)
                            Text("\(ByteText.string(plan.freeBytes)) free" + (plan.volumeName.isEmpty ? "" : " on \(plan.volumeName)")).font(OrbitFont.caption).foregroundStyle(p.dim.color)
                        }
                    }
                    ForEach(notices, id: \.text) { n in NoticeBar(symbol: n.symbol, text: n.text, tint: n.isSerious ? OrbitColor.danger : OrbitColor.button, action: n.action) }
                    if plan.needsPassword { password }
                    if plan.cloudFiles > 0 { choice("Leave out files that are only in iCloud", "\(countText(plan.cloudFiles, "file")), \(ByteText.string(plan.cloudBytes)). Otherwise macOS downloads them first, and \(ByteText.string(plan.macFreeBytes)) is free on this Mac.", plan.leavesOutCloudFiles) { model.plan?.leavesOutCloudFiles.toggle() } }
                    if !plan.earlier.isEmpty { earlier }
                    HStack(alignment: .firstTextBaseline) { ListTitle(text: "What is backed up"); Spacer(); Text("Open an item to untick files, or take it out with the cross.").font(OrbitFont.caption).foregroundStyle(p.dim.color) }.padding(.top, 2)
                    ForEach(plan.items) { item($0) }
                }
                .padding(16)
            }
            .modifier(EdgeFade())
            if let r = model.lastRemoval { NoticeBar(symbol: "minus.circle", text: "\(r.title) is not in this backup any more. The files stay where they are.", action: ("Undo", { model.undoRemoval() }), onClose: { model.dismissRemoval() }).padding(.horizontal, 12).padding(.bottom, 10) }
            ActionFooter(text: model.isUpdating ? "Checking the files again" : "\(countText(plan.items.count, "archive")), \(ByteText.string(plan.bytes)) before compression") {
                if let why = model.blockedBecause { Text(why).font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(1) }
                Button("Back") { model.back() }.buttonStyle(GhostButtonStyle())
                Button("Back up now") { model.start() }.buttonStyle(PrimaryButtonStyle(.compact)).disabled(model.blockedBecause != nil)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }

    private struct Notice { var symbol = "exclamationmark.circle", text: String, isSerious = false, action: (title: String, run: () -> Void)? = nil }
    private var notices: [Notice] {
        var n: [Notice] = []
        if plan.isSameDisk { n.append(Notice(symbol: "internaldrive", text: "This saves on the same disk as your files. If that disk fails, both are lost. Copy the backup to another drive as well.")) }
        if plan.freeBytes < plan.bytes { n.append(Notice(text: "The files are larger than the free space. It may still fit after compression. If not, the backup stops and says so.", isSerious: true)) }
        if let m = plan.maxFileBytes, plan.items.contains(where: { $0.bytes > m }) { n.append(Notice(text: "This drive cannot hold a file over \(ByteText.string(m)), so a larger archive will fail. Choose another drive or tick smaller folders.", isSerious: true)) }
        if !app.hasFullDiskAccess { n.append(Notice(symbol: "lock", text: "Full Disk Access is off, so some files may be missed.", action: ("Turn it on", { app.isShowingOnboarding = true }))) }
        let locked = plan.items.reduce(0) { $0 + $1.unreadable.count }
        if locked > 0 { n.append(Notice(symbol: "lock", text: "\(countText(locked, "file or folder", "files or folders")) cannot be read and will be missed. They are listed below.", isSerious: true)) }
        if !plan.openApps.isEmpty { n.append(Notice(symbol: "app.badge", text: "\(plan.openApps.joined(separator: " and ")) is open. Files that change during the backup are listed at the end. Quit it first for a clean copy.")) }
        let secret = plan.items.filter { $0.item.holdsSecrets && $0.item.kind != .certificates }.map(\.item.title)
        if !secret.isEmpty { n.append(Notice(symbol: "key", text: "\(secret.joined(separator: ", ")) can contain keys and logins, and a .tar.gz file is not encrypted." + (plan.isOpenToAll ? " Anyone who has this drive can read it." : ""))) }
        else if plan.isOpenToAll { n.append(Notice(symbol: "person.2", text: "Anyone who has this drive can read the archives.")) }
        let drives = plan.items.flatMap(\.otherDrives), own = plan.items.flatMap(\.ownBackups)
        if !drives.isEmpty { n.append(Notice(symbol: "externaldrive.badge.xmark", text: "Another drive is connected inside a chosen folder. Its files are not backed up: \(drives.map(model.tilde).joined(separator: ", "))", isSerious: true)) }
        if !own.isEmpty { n.append(Notice(symbol: "archivebox", text: "\(countText(own.count, "earlier backup")) in the folder to save in \(own.count == 1 ? "is" : "are") not backed up again. The \(own.count == 1 ? "path is" : "paths are") listed below.")) }
        if !plan.gone.isEmpty { n.append(Notice(symbol: "questionmark.folder", text: "No longer there, so not backed up: \(plan.gone.map(model.tilde).joined(separator: ", "))")) }
        return n
    }

    private var password: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Password for the certificates").font(OrbitFont.headline).foregroundStyle(p.ink.color)
            Text("You need it to import the .p12 file later. Orbit does not keep it, so save it in your password manager. macOS may also ask for your login password, once for each key.").font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { field("Password", $model.password); field("The same password again", $model.passwordAgain) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(13).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.fill)).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 1))
    }
    private func field(_ title: String, _ text: Binding<String>) -> some View {
        SecureField("", text: text, prompt: Text(title).foregroundStyle(p.dim.color)).textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 11).frame(maxWidth: 260, minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.fill)).overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.line, lineWidth: 1)).accessibilityLabel(title)
    }
    private func choice(_ title: String, _ detail: String, _ on: Bool, _ toggle: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 6) {
            CheckButton(state: on ? .all : .none, label: title, size: 16, action: toggle)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color); Text(detail).font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true) }.padding(.top, 5)
        }
    }
    private var earlier: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Earlier backups inside these folders").font(OrbitFont.headline).foregroundStyle(p.ink.color)
                Spacer()
                let all = plan.leftOut.count == plan.earlier.count
                Button(all ? "Include all" : "Leave all out") { model.leaveOutAllEarlier(!all) }.buttonStyle(GhostButtonStyle(compact: true))
            }
            Text("Tick the ones to leave out. They make this backup larger.").font(OrbitFont.caption).foregroundStyle(p.dim.color)
            LazyVStack(spacing: 0) {
                ForEach(plan.earlier) { e in
                    HStack(spacing: 4) {
                        CheckButton(state: plan.leftOut.contains(e.path) ? .all : .none, label: "Leave out \((e.path as NSString).lastPathComponent)", size: 15) { model.toggleLeftOut(e) }
                        Text(PathText.breakable(model.tilde(e.path))).font(.system(size: 12.5)).foregroundStyle(p.ink.color).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Text(ByteText.string(e.bytes)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).fixedSize()
                    }
                }
            }
        }
        .padding(13).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.fill)).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 1))
    }
    private func item(_ i: BackupPlanItem) -> some View {
        let id = model.chosenID(i), canOpen = model.canLookInside(id), open = canOpen && model.opened.contains(id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Button { withAnimation(OrbitMotion.quick) { model.toggleOpened(id) } } label: {
                    HStack(alignment: .top, spacing: 11) {
                        ItemIcon(url: nil, symbol: i.item.symbol, size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) { Text(i.item.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color); if canOpen { Chevron(open: open).frame(height: 16) }; Spacer(minLength: 8)
                                Text(i.item.kind == .certificates ? countText(i.files, "certificate") : "\(countText(i.files, "file")), \(ByteText.string(i.bytes))").font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).opacity(model.isUpdating ? 0.45 : 1) }
                            if !open {
                                ForEach(i.item.paths, id: \.self) { q in Text(PathText.breakable(model.tilde(q)) + (i.links[q].map { ", a link to \(model.tilde($0)), which is included" } ?? "")).font(.system(size: 12.5)).foregroundStyle(p.ink.color.opacity(0.9)).fixedSize(horizontal: false, vertical: true) }
                                ForEach(i.excluded.prefix(20), id: \.self) { q in note("Left out: \(model.tilde(q))") }
                                if i.excluded.count > 20 { note("and \(i.excluded.count - 20) more left out") }
                            }
                            ForEach(i.ownBackups, id: \.self) { q in note("Not backed up again: \(model.tilde(q))") }
                            ForEach(i.otherDrives, id: \.self) { q in note("Another drive, not backed up: \(model.tilde(q))", serious: true) }
                            ForEach(i.unreadable.prefix(20), id: \.self) { q in note("Cannot be read: \(model.tilde(q))", serious: true) }
                            if i.unreadable.count > 20 { note("and \(i.unreadable.count - 20) more that cannot be read", serious: true) }
                            note((i.item.kind == .certificates ? "Folder: " : "File: ") + i.outputName)
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).allowsHitTesting(canOpen).accessibilityElement(children: .combine).accessibilityHint(!canOpen ? "" : open ? "Hides its files" : "Shows its files")
                SymbolButton(symbol: "xmark", label: "Take \(i.item.title) out of this backup", size: 24) { withAnimation(OrbitMotion.quick) { model.removeFromReview(i) } }
            }
            if open {
                PartList(app: app, model: model, id: id).padding(6)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.fill)).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 1)).padding(.leading, 43).padding(.bottom, 6)
            }
        }
    }
    private func note(_ t: String, serious: Bool = false) -> some View { Text(PathText.breakable(t)).font(.system(size: 11.5)).foregroundStyle(serious ? p.status(OrbitColor.danger) : p.dim.color).fixedSize(horizontal: false, vertical: true) }
}

// MARK: Result

private struct BackupDone: View {
    let app: OrbitAppModel, model: BackupModel, report: BackupReport
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ResultHead(good: report.isComplete, title: title, detail: detail)
                    ForEach(report.leftovers, id: \.self) { u in NoticeBar(symbol: "doc.badge.clock", text: "An unfinished file could not be moved to the Trash: \(model.tilde(u.path))", tint: OrbitColor.danger, action: ("Show in Finder", { app.reveal(u) })) }
                    ForEach(report.results) { row($0) }
                    if report.isComplete { Text("Keep a copy on another drive, and try a restore to another place once in a while.").font(OrbitFont.caption).foregroundStyle(p.dim.color) }
                }
                .padding(18)
            }
            .modifier(EdgeFade())
            ActionFooter(text: " ") {
                if let u = report.results.compactMap(\.output).first { Button("Show in Finder") { app.reveal(u) }.buttonStyle(GhostButtonStyle()) }
                Button("Done") { model.back() }.buttonStyle(PrimaryButtonStyle(.compact))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }
    private var saved: Int { report.results.filter { $0.output != nil }.count }
    private var title: String { report.wasDryRun ? "Test run, nothing was written" : report.isComplete ? "Backup complete" : report.wasStopped ? "Backup stopped" : "Backup not complete" }
    private var detail: String {
        if report.wasDryRun { return "Orbit runs in test mode." }
        let size = ByteText.string(report.results.reduce(0) { $0 + $1.bytes })
        return "\(saved) of \(report.results.count) saved, \(size). " + (report.isComplete ? "Every archive was read back and checked." : "Look at the notes below.")
    }
    private func row(_ r: BackupResult) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: r.isComplete ? "checkmark.circle.fill" : r.output == nil ? "xmark.circle.fill" : "exclamationmark.circle.fill").font(.system(size: 16, weight: .semibold))
                .foregroundStyle(p.status(r.isComplete ? OrbitColor.good : r.output == nil ? OrbitColor.danger : OrbitColor.button)).frame(width: 24).padding(.top, 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack { Text(r.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color); Spacer(minLength: 8); if r.output != nil { Text(ByteText.string(r.bytes)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color) } }
                Text(status(r)).font(.system(size: 12.5)).foregroundStyle(p.ink.color.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
                if let u = r.output { Text(PathText.breakable(model.tilde(u.path))).font(.system(size: 11.5)).foregroundStyle(p.dim.color).textSelection(.enabled) }
                if let n = r.note { Text(n).font(.system(size: 11.5)).foregroundStyle(p.dim.color) }
                PathNotes(title: "Missed", paths: r.missed.map(model.tilde)); PathNotes(title: "Changed during the backup", paths: r.changed.map(model.tilde)); PathNotes(title: "Not included, as shown in the review", paths: r.notIncluded.map(model.tilde)); PathNotes(title: "Sockets and pipes, which hold no data", paths: r.skipped.map(model.tilde))
            }
        }
    }
    private func status(_ r: BackupResult) -> String {
        if let f = r.failure { return "Not saved. " + f }
        if r.isComplete { return "Saved and checked." }
        let parts = [r.missed.isEmpty ? nil : "\(countText(r.missed.count, "item")) missed", r.changed.isEmpty ? nil : "\(countText(r.changed.count, "file")) changed during the backup"].compactMap { $0 }
        return "Saved, but \(parts.joined(separator: " and "))."
    }
}

/// The headline of a finished backup or restore.
struct ResultHead: View {
    let good: Bool, title: String, detail: String
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: good ? "checkmark" : "exclamationmark").font(.system(size: 19, weight: .bold)).foregroundStyle(p.status(good ? OrbitColor.good : OrbitColor.button)).frame(width: 44, height: 44)
                .background(Circle().fill((good ? OrbitColor.good : OrbitColor.button).color.opacity(p.isDark ? 0.17 : 0.24))).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color).accessibilityAddTraits(.isHeader)
                Text(detail).font(.system(size: 13)).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 4)
    }
}

/// A list of paths that stays short until it is opened.
struct PathNotes: View {
    let title: String, paths: [String]
    @Environment(\.palette) private var p
    @State private var isOpen = false
    var body: some View {
        if !paths.isEmpty {
            let shown = isOpen ? paths : Array(paths.prefix(3))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(title):").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(p.dim.color)
                LazyVStack(alignment: .leading, spacing: 2) { ForEach(Array(shown.enumerated()), id: \.offset) { Text(PathText.breakable($1)).font(.system(size: 11.5)).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) } }
                if paths.count > 3 { Button(isOpen ? "Show fewer" : "Show all \(paths.count.formatted())") { isOpen.toggle() }.buttonStyle(GhostButtonStyle(compact: true)).padding(.top, 3) }
            }
            .padding(.top, 3)
        }
    }
}
