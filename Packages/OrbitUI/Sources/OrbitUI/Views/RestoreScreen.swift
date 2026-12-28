import OrbitCore
import SwiftUI
import UniformTypeIdentifiers

struct RestorePane: View {
    let app: OrbitAppModel
    @Bindable var model: RestoreModel
    /// The folder that backups are saved in.
    let folder: String?
    @Environment(\.palette) private var p
    @State private var isTargeted = false

    var body: some View {
        switch model.phase {
        case .choosing: choosing
        case .reading(let r): ring(r, "Reading the archive", "Orbit reads all of it to make sure that it is not damaged.", stop: ("Cancel", { model.back() }))
        case .place: if let i = model.info { place(i) }
        case .comparing(let r): ring(r, "Comparing with this Mac", "Nothing is changed yet.", stop: ("Cancel", { model.back() }))
        case .review: if let plan = model.plan { RestoreReview(app: app, model: model, plan: plan) }
        case .running(let r): ring(r, r.step == .unpacking ? "Unpacking" : r.step == .checking ? "Checking" : "Putting files in place", r.step == .unpacking ? "Your current files are not touched until everything is unpacked." : "Keep Orbit open until it has finished.", stop: ("Stop", { model.stop() }), steps: steps(r))
        case .done(let r): RestoreDone(app: app, model: model, report: r)
        }
    }
    private func ring(_ r: RestoreProgress, _ step: String, _ note: String, stop: (String, () -> Void), steps: StepList? = nil) -> some View {
        StepRing(progress: ScanProgress(fraction: r.fraction, step: step), title: nil, path: r.path.map(tilde), note: model.isFinishing ? "Every file was checked after it was put in place." : note, isFinished: model.isFinishing, stop: stop, steps: steps)
    }
    private func tilde(_ s: String) -> String { (s as NSString).abbreviatingWithTildeInPath }

    /// The real order: files are moved first, and each one is checked where it ended up.
    private func steps(_ r: RestoreProgress) -> StepList {
        let now = model.isFinishing ? 3 : r.step == .unpacking ? 0 : r.step == .checking ? 2 : 1
        return StepList(title: "Restoring \(model.info?.url.lastPathComponent ?? "")", rows: ["Unpack the archive", "Move files into place", "Check every file"].enumerated().map { n, t in .init(id: t, title: t, item: nil, state: n < now ? .done : n == now ? .now : .waiting, note: n < now ? "Done" : n == now ? "Now" : "Waiting") })
    }
    private static let types = [UTType.gzip, UTType(filenameExtension: "tgz") ?? .gzip]

    private var choosing: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = model.problem { NoticeBar(symbol: "exclamationmark.circle", text: t, tint: OrbitColor.danger, onClose: { model.problem = nil }) }
            Group {
                if model.savedFolder != folder { Color.clear } else if model.saved.isEmpty { first } else { list }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OrbitColor.segments[3].color, lineWidth: 2).opacity(isTargeted ? 1 : 0).allowsHitTesting(false))
            .dropDestination(for: URL.self) { u, _ in guard let f = u.first(where: \.isFileURL) else { return false }; model.choose(f); return true } isTargeted: { isTargeted = $0 }
            if !model.saved.isEmpty { Text("You can also drop a .tar.gz file here. Archives made in Terminal work too.").font(OrbitFont.caption).foregroundStyle(p.dim.color) }
        }
        .task(id: folder) { await model.look(in: folder) }
    }
    /// Without earlier backups there is only a file to choose.
    private var first: some View {
        GeometryReader { g in
            VStack(spacing: 16) {
                OrbitRing(mode: .idle) {
                    HubMessage(symbol: "arrow.counterclockwise", title: "Choose a backup", detail: "A .tar.gz file, or drag one here") { PickButton(title: "Choose file", types: Self.types, isPrimary: true) { model.choose($0) } }
                }
                .frame(width: min(g.size.height - 70, OrbitSize.ring), height: min(g.size.height - 70, OrbitSize.ring))
                Text("Archives made in Terminal with tar work too. Open .p12 certificates with Keychain Access.").font(OrbitFont.caption).foregroundStyle(p.dim.color)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Your backups").font(OrbitFont.headline).foregroundStyle(p.ink.color).accessibilityAddTraits(.isHeader)
                Text("In \(tilde(folder ?? ""))").font(.system(size: 12)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                PickButton(title: "Choose another file", types: Self.types) { model.choose($0) }.fixedSize()
            }
            .padding(.leading, 16).padding(.trailing, 10).frame(height: 46)
            Rectangle().fill(p.line).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(model.savedRuns, id: \.date) { run in
                        ListTitle(text: run.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute())).padding(.leading, 10).padding(.top, 11).padding(.bottom, 3)
                        ForEach(run.items) { SavedRow(app: app, model: model, saved: $0) }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            .modifier(EdgeFade())
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }

    private func place(_ i: ArchiveInfo) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let t = model.problem { NoticeBar(symbol: "exclamationmark.circle", text: t, tint: OrbitColor.danger, onClose: { model.problem = nil }) }
                    ArchiveHead(info: i)
                    VStack(alignment: .leading, spacing: 3) {
                        ListTitle(text: "In the archive")
                        ForEach(i.roots.prefix(12), id: \.self) { Text(PathText.breakable(tilde("/" + $0))).font(.system(size: 12.5)).foregroundStyle(p.ink.color) }
                        if i.roots.count > 12 { Text("and \(i.roots.count - 12) more").font(OrbitFont.caption).foregroundStyle(p.dim.color) }
                    }
                    Text("Where should it be restored?").font(OrbitFont.headline).foregroundStyle(p.ink.color).padding(.top, 4)
                    PlaceCard(symbol: "arrow.uturn.backward", title: "Original location", detail: "Every file goes back to where it was. You see what is different before anything changes.", isOn: model.place == .original) { model.pick(.original) }
                    FolderCard(place: model.place) { model.pick(.folder($0)) }
                }
                .padding(18)
            }
            .modifier(EdgeFade())
            ActionFooter(text: " ") {
                Button("Back") { model.back() }.buttonStyle(GhostButtonStyle())
                Button("Continue") { model.compare() }.buttonStyle(PrimaryButtonStyle(.compact)).disabled(model.place == nil).help(model.place == nil ? "Choose a place first" : "Nothing is changed yet")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }
}

/// One earlier backup.
private struct SavedRow: View {
    let app: OrbitAppModel, model: RestoreModel, saved: SavedBackup
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        Button { if saved.isCertificates { app.reveal(saved.url) } else { model.choose(saved.url) } } label: {
            HStack(spacing: 11) {
                ItemIcon(url: nil, symbol: saved.isCertificates ? "key" : "doc.zipper", size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(saved.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle)
                    Text(saved.isCertificates ? "Show in Finder. The .p12 file inside opens with Keychain Access." : saved.url.lastPathComponent).font(.system(size: 11.5)).foregroundStyle(p.dim.color).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 6)
                if let b = saved.bytes { Text(ByteText.string(b)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).fixedSize() }
                Image(systemName: saved.isCertificates ? "arrow.up.forward" : "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(p.dim.color).frame(width: 18).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).frame(height: 46).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? p.hover : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).onHover { hover = $0 }.help(saved.url.path)
        .contextMenu { Button("Show in Finder") { app.reveal(saved.url) } }
        .accessibilityElement(children: .combine).accessibilityHint(saved.isCertificates ? "Shows the folder in Finder" : "Reads the archive. Nothing is changed yet.")
    }
}

private struct ArchiveHead: View {
    let info: ArchiveInfo
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 11) {
            ItemIcon(url: nil, symbol: "doc.zipper", size: 36, tint: OrbitColor.segments[3])
            VStack(alignment: .leading, spacing: 2) {
                Text(info.url.lastPathComponent).font(OrbitFont.headline).foregroundStyle(p.ink.color).lineLimit(2).truncationMode(.middle)
                Text("\(countText(info.items, "file")), \(ByteText.string(info.bytes)) unpacked" + (info.modified.map { ", saved \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")).font(OrbitFont.caption).foregroundStyle(p.dim.color)
            }
        }
        .help(info.url.path).accessibilityElement(children: .combine)
    }
}

/// One of two choices, with a round mark.
private struct PlaceCard: View {
    let symbol: String, title: String, detail: String, isOn: Bool
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "largecircle.fill.circle" : "circle").font(.system(size: 17, weight: .medium)).foregroundStyle(isOn ? p.accent.color : p.dim.color)
                Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(p.dim.color).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color)
                    Text(PathText.breakable(detail)).font(OrbitFont.caption).foregroundStyle(p.dim.color).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(13).background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(hover || isOn ? p.hover : p.fill))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(isOn ? p.accent.color : p.line, lineWidth: isOn ? 1.5 : 1)).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).onHover { hover = $0 }.accessibilityLabel(title).accessibilityHint(detail).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
private struct FolderCard: View {
    let place: RestorePlace?
    let onPick: (URL) -> Void
    @State private var isPicking = false
    var body: some View {
        let folder: URL? = if case .folder(let u)? = place { u } else { nil }
        PlaceCard(symbol: "folder", title: "Another location", detail: folder.map { "A new folder in \(($0.path as NSString).abbreviatingWithTildeInPath). Click to change it." } ?? "Choose a folder. Orbit makes a new folder inside it, so nothing there is replaced.", isOn: folder != nil) { isPicking = true }
            .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { if let u = try? $0.get() { onPick(u) } }
    }
}

// MARK: Review

private struct RestoreReview: View {
    let app: OrbitAppModel
    @Bindable var model: RestoreModel
    let plan: RestorePlan
    @Environment(\.palette) private var p
    private func tilde(_ s: String) -> String { (s as NSString).abbreviatingWithTildeInPath }
    private var isOriginal: Bool { plan.place == .original }

    var body: some View {
        let matching = model.matching
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                ArchiveHead(info: plan.info)
                Text(isOriginal ? "Goes back to the original location." : "Goes to the new folder \(PathText.breakable(tilde(plan.destination.path)))").font(.system(size: 13)).foregroundStyle(p.ink.color).fixedSize(horizontal: false, vertical: true)
                if !plan.openApps.isEmpty { NoticeBar(symbol: "app.badge", text: "Quit \(plan.openApps.joined(separator: " and ")) first, also in Terminal, because its files would change.", tint: OrbitColor.danger, action: ("Check again", { model.checkAgain() })) }
                if !plan.hasRoom { NoticeBar(symbol: "internaldrive", text: "Unpacking needs \(ByteText.string(plan.neededBytes)), but only \(ByteText.string(plan.freeBytes)) is free.", tint: OrbitColor.danger, action: ("Check again", { model.checkAgain() })) }
                if let u = plan.otherUser { NoticeBar(symbol: "person.crop.circle", text: "This backup is from the user \(u). Its files go to the same places in your Home folder.") }
                ForEach(plan.realPlaces.sorted { $0.key < $1.key }.prefix(5), id: \.key) { k, v in NoticeBar(symbol: "link", text: "\(tilde(k)) is a link. Its files go to \(tilde(v)).") }
                if plan.realPlaces.count > 5 { NoticeBar(symbol: "link", text: "\(plan.realPlaces.count - 5) more folders are links: \(plan.realPlaces.keys.sorted().dropFirst(5).map(tilde).joined(separator: ", "))") }
                if isOriginal, plan.count(.different) > 0 {
                    HStack(spacing: 8) {
                        Text("Where a file is different").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.ink.color)
                        Segments(options: [(true, "Use the backup's version"), (false, "Keep the current file")], selection: $model.replacesDifferent)
                    }
                    Text(model.replacesDifferent ? "Your current files are not deleted. They move to \(PathText.breakable(tilde(plan.replacedFolder.path)))." : "Only files that are missing on this Mac are restored.").font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Segments(options: RestoreModel.Filter.allCases.filter { model.count($0) > 0 }.map { ($0, "\(name($0)) \(model.count($0).formatted())") }, selection: $model.filter)
                    Spacer(minLength: 4)
                    SearchField(text: $model.query, prompt: "Search paths", request: app.searchRequest).frame(minWidth: 110, maxWidth: 200)
                }
            }
            .padding(16)
            Rectangle().fill(p.line).frame(height: 1)
            if matching.isEmpty { ListMessage(symbol: "magnifyingglass", title: "No match", detail: "Search looks at the full path.") }
            else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(matching.prefix(RestoreModel.shownRows)) { row($0) }
                        if matching.count > RestoreModel.shownRows { Text("\((matching.count - RestoreModel.shownRows).formatted()) more are not listed. Search to find them.").font(OrbitFont.caption).foregroundStyle(p.dim.color).padding(.vertical, 8) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                }
                .modifier(EdgeFade())
            }
            ActionFooter(text: "\(countText(model.willRestore, "file")) will be restored") {
                Button("Back") { model.back() }.buttonStyle(GhostButtonStyle())
                if model.willRestore > 0, let why = model.blockedBecause, plan.openApps.isEmpty, plan.hasRoom { Text(why).font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(1) }
                Button("Restore now") { model.start() }.buttonStyle(PrimaryButtonStyle(.compact)).disabled(model.blockedBecause != nil).help(model.blockedBecause ?? "")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }
    private func name(_ f: RestoreModel.Filter) -> String { switch f { case .different: "Different"; case .new: "New"; case .same: "Already the same"; case .blocked: "Cannot be restored" } }
    private func row(_ c: RestoreChange) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(PathText.breakable(tilde(c.path))).font(.system(size: 12.5)).foregroundStyle(p.ink.color.opacity(0.92)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if case .blocked(let why) = c.state { Text(why).font(.system(size: 11.5)).foregroundStyle(p.status(OrbitColor.danger)) }
            }
            Spacer(minLength: 6)
            Text((c.files > 1 ? "\(countText(c.files, "file")), " : "") + ByteText.string(c.bytes)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).fixedSize()
        }
        .padding(.vertical, 5).accessibilityElement(children: .combine)
    }
}

private struct RestoreDone: View {
    let app: OrbitAppModel, model: RestoreModel, report: RestoreReport
    @Environment(\.palette) private var p
    private func tilde(_ s: String) -> String { (s as NSString).abbreviatingWithTildeInPath }
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ResultHead(good: report.isComplete, title: title, detail: detail)
                    if let u = report.replacedFolder, report.setAside > 0 { NoticeBar(symbol: "tray.full", text: "\(countText(report.setAside, "file")) that \(report.setAside == 1 ? "was" : "were") here before \(report.setAside == 1 ? "is" : "are") now in \(tilde(u.path)). Delete that folder yourself when you no longer need it.", action: ("Show in Finder", { app.reveal(u) })) }
                    if let u = report.leftover { NoticeBar(symbol: "folder.badge.questionmark", text: "The unpacked copy could not be moved to the Trash: \(tilde(u.path))", tint: OrbitColor.danger, action: ("Show in Finder", { app.reveal(u) })) }
                    if !report.failures.isEmpty { FailureList(title: "\(countText(report.failures.count, "item")) not restored", failures: report.failures) }
                }
                .padding(18)
            }
            .modifier(EdgeFade())
            ActionFooter(text: " ") {
                if report.restored > 0, let u = report.destination { Button("Show in Finder") { app.reveal(u) }.buttonStyle(GhostButtonStyle()) }
                Button("Done") { model.back() }.buttonStyle(PrimaryButtonStyle(.compact))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
    }
    private var title: String { report.wasDryRun ? "Test run, nothing was changed" : report.stoppedBecause != nil ? "Nothing was restored" : report.wasStopped ? "Restore stopped" : report.isComplete ? "Restore complete" : "Restore not complete" }
    private var detail: String {
        if let w = report.stoppedBecause { return w }
        if report.wasDryRun { return "Orbit runs in test mode." }
        return [report.restored == 0 && report.wasStopped ? "No file was changed" : "\(countText(report.restored, "file")) restored" + (report.isComplete ? " and checked" : ""), report.same > 0 ? "\(report.same.formatted()) already the same" : nil, report.kept > 0 ? "\(report.kept.formatted()) kept as they are now" : nil].compactMap { $0 }.joined(separator: ", ") + "."
    }
}
