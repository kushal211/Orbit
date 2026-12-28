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
            SectionHeader(title: SectionID.backup.title, subtitle: subtitle) {
                Segments(options: [(false, "Back up"), (true, "Restore")], selection: $backup.isShowingRestore)
            }
            if backup.isShowingRestore { RestorePane(app: app, model: restore, folder: backup.choices.folder) } else { pane }
        }
        .task { await backup.load(measuresAll: app.hasFullDiskAccess) }
    }

    private var subtitle: String {
        if backup.isShowingRestore { return "Bring files back from a backup." }
        return switch backup.phase {
        case .picking: "Pick what to save. Each item becomes a dated archive."
        case .preparing: "Orbit looks at every file first."
        case .review: backup.commands == nil ? "Check the list, then start. Nothing is written before that." : "The same backup, without Orbit."
        case .running: "Your files are being saved."
        case .done(let r): r.wasDryRun ? "Nothing was written." : r.isComplete ? "Your files are saved." : "Not everything is saved yet."
        }
    }
    @ViewBuilder private var pane: some View {
        switch backup.phase {
        case .picking: BackupPicker(app: app, model: backup)
        case .preparing: StepRing(progress: ScanProgress(step: "Looking at every file"), title: "Checking", path: nil, note: "Nothing is written yet.", stop: ("Cancel", { backup.back() }))
        case .review: if let plan = backup.plan { if let c = backup.commands { BackupCommands(model: backup, plan: plan, commands: c) } else { BackupReview(app: app, model: backup, plan: plan) } }
        case .running(let r):
            StepRing(progress: ScanProgress(fraction: r.fraction, step: r.title.isEmpty ? "Starting" : "\(r.title), \(r.index) of \(r.count)"), title: nil, path: backup.isFinishing ? nil : line(r), note: backup.isFinishing ? "Every archive was read back and checked." : "You can use the rest of Orbit or close the window. The backup goes on.", isFinished: backup.isFinishing, stop: ("Stop", { backup.stop() }),
                     steps: StepList(title: "Saving to \(backup.plan.map { $0.volumeName.isEmpty ? $0.folder.lastPathComponent : $0.volumeName } ?? "the folder")", rows: backup.runRows.map { i, s in
                         switch s {
                         case .waiting: .init(id: i.id, title: i.title, item: i, state: .waiting, note: "Waiting")
                         case .now(let step): .init(id: i.id, title: i.title, item: i, state: .now, note: step == .checking ? "Checking" : "Saving")
                         case .saved: .init(id: i.id, title: i.title, item: i, state: .done, note: "Saved")
                         case .failed: .init(id: i.id, title: i.title, item: i, state: .failed, note: "Not saved")
                         }
                     }))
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
    var steps: StepList?
    @Environment(\.palette) private var p
    var body: some View {
        GeometryReader { g in
            let side = min(g.size.height - 90, g.size.width - (steps == nil ? 0 : 300), OrbitSize.ring)
            VStack(spacing: 16) {
              HStack(spacing: 0) {
                Spacer(minLength: 0)
                OrbitRing(mode: .progress(progress.fraction)) {
                    if isFinished { HubMessage(symbol: "checkmark", title: "Done") }
                    else if let title { HubMessage(symbol: "magnifyingglass", title: title, detail: progress.step) { Button(stop.title, action: stop.run).buttonStyle(GhostButtonStyle(compact: true)) } }
                    else { HubProgress(progress: ScanProgress(fraction: progress.fraction ?? 0, step: progress.step), showsBytes: false) { Button(stop.title, action: stop.run).buttonStyle(GhostButtonStyle(compact: true)) } }
                }
                .background { if isFinished { FinishWave() } }
                .frame(width: side, height: side)
                Spacer(minLength: 0)
                if let steps { steps.frame(width: 280).frame(maxHeight: side) }
              }
                VStack(spacing: 4) {
                    if let path { Text(path).font(.system(size: 12.5)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle).frame(maxWidth: 460) }
                    Text(note).font(OrbitFont.caption).foregroundStyle(p.dim.color)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// The steps of something that runs, next to its ring.
struct StepList: View {
    enum State { case waiting, now, done, failed }
    struct Row: Identifiable { let id: String, title: String, item: BackupItem?, state: State, note: String }
    let title: String, rows: [Row]
    @Environment(\.palette) private var p
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ListTitle(text: title).lineLimit(1).truncationMode(.middle).padding(.horizontal, 8)
            ViewThatFits(in: .vertical) {
                list
                ScrollViewReader { s in ScrollView { list }.modifier(EdgeFade()).onChange(of: rows.first { $0.state == .now }?.id, initial: true) { _, n in if let n { withAnimation(OrbitMotion.screen) { s.scrollTo(n, anchor: .center) } } } }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 13).panel(p)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
    private var list: some View {
        VStack(spacing: 2) {
            ForEach(rows) { r in
                HStack(spacing: 9) {
                    Image(systemName: r.state == .done ? "checkmark.circle.fill" : r.state == .failed ? "xmark.circle.fill" : r.state == .now ? "circle.dotted.circle" : "circle").font(.system(size: 15, weight: .medium)).contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(r.state == .done ? p.status(OrbitColor.good) : r.state == .failed ? p.status(OrbitColor.danger) : r.state == .now ? p.status(OrbitColor.button) : p.dim.color).frame(width: 18).accessibilityHidden(true)
                    if let i = r.item { ItemIcon(i, size: 22) }
                    Text(r.title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(r.note).font(.system(size: 12)).foregroundStyle(r.state == .failed ? p.status(OrbitColor.danger) : p.dim.color).fixedSize()
                }
                .padding(.horizontal, 9).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(r.state == .now ? OrbitColor.button.color.opacity(p.isDark ? 0.15 : 0.2) : .clear))
                .id(r.id).accessibilityElement(children: .combine)
            }
        }
    }
}

/// A small heading over a list.
struct ListTitle: View {
    let text: String
    @Environment(\.palette) private var p
    var body: some View { Text(text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(p.dim.color).accessibilityAddTraits(.isHeader) }
}

// MARK: Review

/// The reviewed backup as tar commands, to run without Orbit.
private struct BackupCommands: View {
    let model: BackupModel, plan: BackupPlan, commands: [BackupCommand]
    /// The id of the command that was just copied, or "all".
    @State private var copied: String?
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 11) {
                        ItemIcon(url: nil, symbol: "terminal", size: 34, tint: OrbitColor.segments[3])
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Back up from Terminal").font(OrbitFont.headline).foregroundStyle(p.ink.color)
                            Text("Copy a command, paste it in Terminal and press Return. Each run makes a new archive with the current date.").font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ForEach(commands) { card($0) }
                    VStack(alignment: .leading, spacing: 4) { ForEach(notes, id: \.self) { Text($0).font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true) } }
                }
                .padding(16)
            }
            .modifier(EdgeFade())
            ActionFooter(text: copied == nil ? countText(commands.count, "command") : "Copied. Paste it in Terminal.") {
                Button("Back to review") { model.hideCommands() }.buttonStyle(GhostButtonStyle())
                Button(copied == "all" ? "Copied" : commands.count == 1 ? "Copy command" : "Copy all") { copy(commands.map(\.text).joined(separator: "\n\n") + "\n", "all") }.buttonStyle(PrimaryButtonStyle(.compact)).keyboardShortcut("c", modifiers: [.command, .shift]).help("Copy every command (Shift-Command-C)")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
        .task(id: copied) { if copied != nil { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { copied = nil } } }
    }
    private func card(_ c: BackupCommand) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(c.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color)
                Spacer(minLength: 8)
                let done = copied == c.id || (copied == "all" && commands.count == 1)
                Button { copy(c.text + "\n", c.id) } label: {
                    Image(systemName: done ? "checkmark" : "doc.on.doc").font(.system(size: 13, weight: .medium)).foregroundStyle(done ? p.status(OrbitColor.good) : p.ink.color)
                        .contentTransition(.symbolEffect(.replace)).frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.fill)).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.line, lineWidth: 1)).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).help(done ? "Copied" : "Copy this command").accessibilityLabel(done ? "Copied" : "Copy the command for \(c.title)")
            }
            Text(c.text).font(.system(size: 12, design: .monospaced)).foregroundStyle(p.ink.color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(13).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.fill)).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 1))
    }
    private func copy(_ text: String, _ id: String) { NSPasteboard.general.clearContents(); if NSPasteboard.general.setString(text, forType: .string) { copied = id } }
    private var notes: [String] {
        var n = ["These are plain tar commands. They do not check the archive afterwards, as Orbit does. Look for errors at the end of the output.", "Terminal needs Full Disk Access to read protected folders. You can turn it on in System Settings, Privacy & Security."]
        if plan.needsPassword { n.append("Keychain certificates are not included. Back them up in Orbit.") }
        if plan.cloudFiles > 0 { n.append("Files that are only in iCloud are downloaded first" + (plan.leavesOutCloudFiles ? ", because the commands cannot leave them out." : ".")) }
        return n
    }
}

private struct BackupReview: View {
    let app: OrbitAppModel
    @Bindable var model: BackupModel
    let plan: BackupPlan
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 12) {
            RoutePanel(app: app, model: model, shares: plan.items.map { .init(id: $0.id, title: $0.item.title, bytes: $0.bytes) }, exact: plan.bytes)
            content
        }
    }
    private var content: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(notices, id: \.text) { n in NoticeBar(symbol: n.symbol, text: n.text, tint: n.isSerious ? OrbitColor.danger : OrbitColor.button, action: n.action) }
                    if plan.needsPassword { password }
                    if plan.cloudFiles > 0 { choice("Leave out files that are only in iCloud", "\(countText(plan.cloudFiles, "file")), \(ByteText.string(plan.cloudBytes)). Otherwise macOS downloads them first, and \(ByteText.string(plan.macFreeBytes)) is free on this Mac.", plan.leavesOutCloudFiles) { model.plan?.leavesOutCloudFiles.toggle() } }
                    if !plan.earlier.isEmpty { earlier }
                    HStack(alignment: .firstTextBaseline) { Text("What is backed up").font(OrbitFont.headline).foregroundStyle(p.ink.color).accessibilityAddTraits(.isHeader); Spacer(); Button { Task { await model.showCommands() } } label: { Label("Terminal commands", systemImage: "terminal") }.buttonStyle(GhostButtonStyle(compact: true)).disabled(!model.canShowCommands).help("Run this backup in Terminal instead of in Orbit") }.padding(.top, 2)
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
                        ItemIcon(i.item, size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) { Text(i.item.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color); Spacer(minLength: 8)
                                if canOpen { Text(open ? "Hide files" : "Choose files").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.accent.color).padding(.trailing, 6) }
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
                    if report.isComplete, let f = report.folder {
                        if app.volume(of: f.path)?.url.path == "/" { NoticeBar(symbol: "internaldrive", text: "Keep a copy on another drive. This one is on the same disk as your files.") }
                        else { Text("Try a restore to another place once in a while.").font(OrbitFont.caption).foregroundStyle(p.dim.color) }
                    }
                }
                .padding(18)
            }
            .modifier(EdgeFade())
            ActionFooter(text: model.canRetry ? "What was not saved stays ticked" : " ") {
                if let u = report.results.compactMap(\.output).first { Button("Show in Finder") { app.reveal(u) }.buttonStyle(GhostButtonStyle()) }
                if model.canRetry {
                    Button("Close") { model.back() }.buttonStyle(GhostButtonStyle())
                    Button("Try again") { model.retry() }.buttonStyle(PrimaryButtonStyle(.compact)).help("Review only what was not saved")
                } else { Button("Done") { model.back() }.buttonStyle(PrimaryButtonStyle(.compact)) }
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
            ItemIcon(model.item(for: r), size: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack { Text(r.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color); Spacer(minLength: 8); if r.output != nil { Text(ByteText.string(r.bytes)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color) } }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: r.isComplete ? "checkmark.circle.fill" : r.output == nil ? "xmark.circle.fill" : "exclamationmark.circle.fill").font(.system(size: 11.5, weight: .semibold)).accessibilityHidden(true)
                    Text(status(r)).font(.system(size: 12.5, weight: r.isComplete ? .regular : .semibold)).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(p.status(r.isComplete ? OrbitColor.good : r.output == nil ? OrbitColor.danger : OrbitColor.button))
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
