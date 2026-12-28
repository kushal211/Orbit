import SwiftUI
import OrbitCore

struct AppsScreen: View {
    let app: OrbitAppModel
    @Bindable var model: AppsModel
    @FocusState private var focus: String?
    @Environment(\.palette) private var p

    init(app: OrbitAppModel) { self.app = app; model = app.apps }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: SectionID.applications.title, subtitle: SectionID.applications.subtitle) { overview }
            if !model.restoreFailures.isEmpty {
                NoticeBar(symbol: "exclamationmark.circle", text: "\(countText(model.restoreFailures.count, "item")) could not be put back. \(model.restoreFailures[0].reason)", tint: OrbitColor.danger, onClose: { model.dismissRestoreFailures() })
            }
            if !app.hasFullDiskAccess, model.phase == .browsing, model.tab != .updates {
                NoticeBar(symbol: "lock", text: "Full Disk Access is off, so sizes leave out sandboxed app data and can be too low.", action: ("Turn it on", { app.isShowingOnboarding = true }))
            }
            switch model.phase {
            case .browsing, .preparing: browser.transition(.opacity)
            default: outcome.transition(.opacity)
            }
        }
        .animation(OrbitMotion.screen, value: model.phase)
        .onAppear { model.loadIfNeeded() }
    }

    /// Total of all apps with their files, with the largest five as a small ring.
    @ViewBuilder private var overview: some View {
        let sum = model.counted.reduce(0) { $0 + $1.totalBytes }
        if sum > 0, model.phase == .browsing || model.phase == .preparing {
            HStack(spacing: 11) {
                VStack(alignment: .trailing, spacing: 1) {
                    BytesText(bytes: sum, size: 17, weight: .bold).foregroundStyle(p.ink.color)
                    Text("in \(countText(model.counted.count, "app"))").font(OrbitFont.caption).foregroundStyle(p.dim.color)
                }
                OrbitMiniRing(segments: RingSegment.from(model.counted.sorted { $0.totalBytes > $1.totalBytes }, limit: 5, id: \.id, value: { Double($0.totalBytes) }, label: \.name)).frame(width: 46, height: 46)
            }
            .fixedSize().accessibilityElement(children: .combine)
        }
    }

    // MARK: List

    private var browser: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                tabs
                Spacer(minLength: 4)
                SearchField(text: $model.query, prompt: model.tab == .leftovers ? "Search leftovers" : "Search apps", request: app.searchRequest).frame(minWidth: 100, maxWidth: 190)
                if model.tab != .updates { SortMenu(sort: $model.sort, options: model.tab == .leftovers ? [.size, .name] : ItemSort.allCases) }
                SymbolButton(symbol: "arrow.clockwise", label: "Look again", size: 28) { app.startScan(.applications) }
            }
            VStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).panel(p)
        }
    }

    private var tabs: some View {
        Segments(options: AppsModel.Tab.allCases.map { ($0, $0.title) }, selection: $model.tab)
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .leftovers: leftovers
        case .updates: updates
        default: appList
        }
    }

    @ViewBuilder private var appList: some View {
        if model.appsState != .loaded, model.apps.isEmpty { ListMessage(symbol: nil, title: "Looking for apps", detail: "Checking the Applications folders.") }
        else if model.visible.isEmpty { emptyApps }
        else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.visible) { a in AppRow(app: app, model: model, item: a, focus: $focus) }
                    if model.tab == .unused, model.unknownDateCount > 0 { footnote("\(countText(model.unknownDateCount, "app")) without a recorded last opened date \(model.unknownDateCount == 1 ? "is" : "are") not listed here.") }
                }
                .padding(6)
            }
        }
    }
    private func footnote(_ t: String) -> some View { Text(t).font(OrbitFont.caption).foregroundStyle(p.dim.color).padding(.vertical, 14).frame(maxWidth: .infinity) }

    @ViewBuilder private var emptyApps: some View {
        if !model.query.isEmpty { ListMessage(symbol: "magnifyingglass", title: "No match for “\(model.query)”", detail: "Search looks at app names and identifiers." + (!model.showsSystemApps && model.systemAppCount > 0 ? " System apps are hidden." : "")) }
        else if model.tab == .unused { ListMessage(symbol: "checkmark.circle", title: "No unused apps", detail: "Every app with a recorded date was opened in the last \(AppsModel.unusedMonths) months." + (model.unknownDateCount > 0 ? " \(countText(model.unknownDateCount, "app")) without a date \(model.unknownDateCount == 1 ? "is" : "are") under All apps." : "")) }
        else if model.tab == .large { ListMessage(symbol: "checkmark.circle", title: "No large apps", detail: "No app takes 1 GB or more with its files.") }
        else { ListMessage(symbol: "questionmark.folder", title: "No apps found", detail: "The Applications folders could not be read.") }
    }

    @ViewBuilder private var leftovers: some View {
        if model.leftoversState != .loaded { ListMessage(symbol: nil, title: "Looking for leftovers", detail: "Comparing support files with the apps on this Mac.") }
        else if model.visibleLeftovers.isEmpty {
            ListMessage(symbol: model.query.isEmpty ? "checkmark.circle" : "magnifyingglass", title: model.query.isEmpty ? "No leftovers found" : "No match for “\(model.query)”", detail: model.query.isEmpty ? "Files of deleted apps would show up here." : "Search looks at names and full paths.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.visibleLeftovers) { i in
                        let open = model.expanded.contains(i.id)
                        ItemRowView(item: i, selection: i.selection, isOpen: open, onToggle: { model.toggleLeftover(i.id) }, onExpand: { withAnimation(OrbitMotion.quick) { model.toggleExpanded(i.id) } })
                            .modifier(RowKeys(id: i.id, focus: $focus, order: { model.visibleLeftovers.map(\.id) }, onSpace: { model.toggleLeftover(i.id) }, onOpen: { if $0 != open { model.toggleExpanded(i.id) } }))
                        if open {
                            LazyVStack(spacing: 0) { ForEach(i.paths) { e in PathRowView(entry: e, locked: i.protectedReason, onToggle: { model.toggleLeftoverPath(i.id, e.id) }, onReveal: { app.reveal(e.url) }) } }.padding(.leading, 41).padding(.bottom, 8)
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    @ViewBuilder private var updates: some View {
        let q = model.query, list = model.updates.filter { q.isEmpty || $0.app.name.localizedCaseInsensitiveContains(q) }
        if model.updatesState != .loaded { ListMessage(symbol: nil, title: "Checking for updates", detail: "Asking each app's own update source.") }
        else if list.isEmpty { ListMessage(symbol: q.isEmpty ? "checkmark.circle" : "magnifyingglass", title: q.isEmpty ? "No updates found" : "No match for “\(q)”", detail: q.isEmpty ? "Some apps do not say when a new version is out, so they are not covered." : "Search looks at app names.") }
        else { ScrollView { LazyVStack(spacing: 0) { ForEach(list) { UpdateRow(app: app, update: $0) } }.padding(6) } }
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        switch model.tab {
        case .updates:
            if model.updatesState == .loaded, !model.updates.isEmpty { ActionFooter(text: "\(countText(model.updates.count, "update")) available") { Text("Updates come from the App Store or the maker's site.").font(OrbitFont.caption).foregroundStyle(p.dim.color).padding(.trailing, 8).frame(minHeight: 31) } }
        case .leftovers:
            ActionFooter(text: model.selectedLeftovers.isEmpty ? "Nothing selected" : model.selectionText) {
                if model.visibleLeftovers.contains(where: { $0.selection != .all && $0.protectedReason == nil }) { Button("Select all") { model.selectAllVisible() }.buttonStyle(GhostButtonStyle(compact: true)) }
                if !model.selectedLeftovers.isEmpty { Button("Clear") { model.clearSelection() }.buttonStyle(GhostButtonStyle(compact: true)) }
                Button("Move to Trash") { app.reviewLeftovers() }.buttonStyle(PrimaryButtonStyle(.compact)).disabled(model.selectedLeftovers.isEmpty)
            }
        default:
            let n = model.selection.count
            ActionFooter(text: model.phase == .preparing ? model.progress.step : n == 0 ? countText(model.visible.count, "app") : model.selectionText) {
                // The Unused tab never lists system apps.
                if model.tab != .unused, model.systemAppCount > 0 {
                    HStack(spacing: 7) {
                        Text("System apps").font(.system(size: 12)).foregroundStyle(p.dim.color).fixedSize().accessibilityHidden(true)
                        Toggle("Show system apps", isOn: $model.showsSystemApps).toggleStyle(OrbitSwitch()).labelsHidden()
                    }
                    .help("Show the \(countText(model.systemAppCount, "app")) that came with macOS. They cannot be removed.").padding(.trailing, 6)
                }
                // Offered only for the short, already filtered list.
                if model.tab == .unused, model.phase == .browsing, model.visible.contains(where: { !model.selection.contains($0.id) }) { Button("Select all") { model.selectAllVisible() }.buttonStyle(GhostButtonStyle(compact: true)) }
                if n > 0 { Button("Clear") { model.clearSelection() }.buttonStyle(GhostButtonStyle(compact: true)) }
                Button(n == 0 ? "Uninstall" : "Uninstall \(countText(n, "app"))") { app.reviewUninstall(model.selectedApps) }.buttonStyle(PrimaryButtonStyle(.compact)).disabled(n == 0 || model.phase == .preparing)
            }
        }
    }

    // MARK: Outcome

    private var outcome: some View {
        GeometryReader { geo in
            let failures = model.phase == .done ? model.outcome?.failures ?? [] : [], side = !failures.isEmpty
            let width = min(geo.size.width, OrbitSize.content), ring = side ? min(width * 0.44, geo.size.height - 90, OrbitSize.ring) : min(geo.size.height - 104, OrbitSize.ring)
            HStack(spacing: 34) {
                VStack(spacing: 20) {
                    OrbitRing(mode: model.phase == .done ? (model.outcome?.trashed.isEmpty == true ? .idle : .complete(OrbitColor.good)) : .scanning(model.phase == .working ? model.progress.fraction : 0)) {
                        switch model.phase {
                        case .quitting(let name): HubMessage(symbol: "hourglass", title: "Quitting \(name)", detail: "It may ask you to save your work.")
                        case .done: HubDone(outcome: model.outcome, title: model.outcomeTitle) { model.finish() }
                        default: HubProgress(progress: model.progress, showsBytes: false) { EmptyView() }
                        }
                    }
                    .frame(width: ring, height: ring)
                    if model.phase == .done { DoneNotes(outcome: model.outcome, canUndo: model.canUndo) { Task { await model.undo() } } } else { PathTicker(path: model.progress.currentPath) }
                }
                .frame(width: side ? ring : width)
                if side { FailureList(title: "\(countText(failures.count, "item")) could not be handled", failures: failures) }
            }
            .frame(width: width, height: geo.size.height).frame(width: geo.size.width)
        }
    }
}

/// A small, still version of the ring.
struct OrbitMiniRing: View {
    let segments: [RingSegment]
    var thickness: CGFloat = 7
    @Environment(\.palette) private var p
    var body: some View {
        let arcs = RingLayout.arcs(segments.map(\.value))
        ZStack {
            ArcShape(start: 0, end: 1, thickness: thickness).fill(p.track)
            ForEach(Array(segments.enumerated()), id: \.offset) { i, s in
                ArcShape(start: arcs[i].start, end: arcs[i].end, thickness: thickness).fill(LinearGradient(colors: [s.color.mixed(.white, 0.2).color, s.color.color], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .animation(OrbitMotion.morph, value: segments).accessibilityHidden(true)
    }
}

struct ListMessage: View {
    /// Nil shows a spinner.
    let symbol: String?, title: String, detail: String
    @Environment(\.palette) private var p
    @Environment(\.isStill) private var isStill
    var body: some View {
        VStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).font(.system(size: 28, weight: .medium)).foregroundStyle(p.status(OrbitColor.good)) } else if !isStill { ProgressView().controlSize(.regular) }
            Text(title).font(.system(size: 17, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color).padding(.top, 4)
            Text(detail).font(.system(size: 13)).foregroundStyle(p.dim.color).multilineTextAlignment(.center).frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(24).accessibilityElement(children: .combine)
    }
}

struct AppRow: View {
    let app: OrbitAppModel, model: AppsModel, item: InstalledApp
    var focus: FocusState<String?>.Binding
    @Environment(\.palette) private var p
    @State private var hover = false

    /// Most apps keep more outside the app than in it, so both parts are named.
    private var sizes: String? {
        guard let d = item.dataBytes, d >= 1_000_000 else { return nil }
        return "App \(ByteText.string(item.appBytes)), files \(ByteText.string(d))"
    }
    private var opened: String { item.lastOpened.map { $0.formatted(.relative(presentation: .named)) } ?? "Not recorded" }

    var body: some View {
        let open = model.expanded.contains(item.id), on = model.selection.contains(item.id)
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                CheckButton(state: on ? .all : .none, label: item.name, disabledReason: item.protectedReason) { model.toggle(item) }
                Button { withAnimation(OrbitMotion.quick) { model.toggleExpanded(item.id) } } label: {
                    HStack(spacing: 11) {
                        FileIcon(url: item.url, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 7) {
                                Text(item.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1)
                                if !item.isSystem { SignerBadge(app: item) }
                                if item.isRunning { HStack(spacing: 4) { Circle().fill(p.status(OrbitColor.good)).frame(width: 6, height: 6); Text("Running").font(.system(size: 11, weight: .medium)).foregroundStyle(p.status(OrbitColor.good)) } }
                            }
                            Text(item.protectedReason ?? [item.version.map { "Version \($0)" }, item.source == .homebrew ? "Homebrew" : nil, sizes].compactMap { $0 }.joined(separator: "  ·  ")).font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Group { if item.appBytes > 0 { BytesText(bytes: item.totalBytes, size: 14) } else { Text(model.appsState == .loaded ? "Unknown size" : "Measuring").font(OrbitFont.caption) } }.foregroundStyle(p.ink.color)
                            Text(item.lastOpened == nil ? "Last opened not recorded" : "Opened \(opened)").font(.system(size: 11.5)).foregroundStyle(p.dim.color)
                        }
                        Chevron(open: open)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint(open ? "Hides its files" : "Shows its files")
            }
            .padding(.leading, 6).padding(.trailing, 8).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(on ? OrbitColor.button.color.opacity(p.isDark ? 0.1 : 0.2) : hover ? p.hover : .clear))
            .onHover { hover = $0 }.animation(OrbitMotion.quick, value: hover)
            .contextMenu { actions }
            .modifier(RowKeys(id: item.id, focus: focus, order: { model.visible.map(\.id) }, onSpace: { model.toggle(item) }, onOpen: { if $0 != open { model.toggleExpanded(item.id) } }))
            if open { files.transition(.opacity) }
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Open") { app.launch(item) }
        Button("Show in Finder") { app.reveal(item.url) }
        if item.protectedReason == nil {
            Divider()
            Button("Uninstall…") { app.reviewUninstall([item]) }
            Button("Reset…") { app.reviewReset(item) }
        }
    }

    @ViewBuilder private var files: some View {
        VStack(alignment: .leading, spacing: 0) {
            SignerDetails(app: item).padding(.leading, 6).padding(.top, 4).padding(.bottom, 10)
            if let c = model.connected[item.id] {
                // Built-in apps list what belongs to them, without checkboxes.
                LazyVStack(spacing: 0) { ForEach(c.paths) { e in PathRowView(entry: e, showsCheckbox: item.protectedReason == nil, onToggle: { model.toggleConnectedPath(item.id, e.id) }, onReveal: { app.reveal(e.url) }) } }
                if item.protectedReason == nil {
                    HStack(spacing: 8) {
                        Button("Uninstall \(item.name)") { app.reviewUninstall([item]) }.buttonStyle(GhostButtonStyle(compact: true))
                        Button("Reset \(item.name)") { app.reviewReset(item) }.buttonStyle(GhostButtonStyle(compact: true)).help("Keeps the app and moves its settings and data to the Trash")
                        if c.selection == .some { Button("Select all files") { model.selectAllPaths(item.id) }.buttonStyle(GhostButtonStyle(compact: true)).help("Also ticks files matched by name only. Look through them first.") }
                        Spacer()
                        Text("\(ByteText.string(c.selectedBytes)) of \(ByteText.string(c.totalBytes)) selected").font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).padding(.trailing, 8)
                    }
                    .padding(.top, 8).padding(.leading, 6)
                }
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Finding connected files").font(OrbitFont.caption).foregroundStyle(p.dim.color) }.padding(.vertical, 8).padding(.leading, 6)
            }
        }
        .padding(.leading, 41).padding(.bottom, 12)
        .background(alignment: .leading) { Rectangle().fill(p.line).frame(width: 1.5).padding(.leading, 34).padding(.bottom, 14) }
    }
}

struct UpdateRow: View {
    let app: OrbitAppModel, update: AppUpdate
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        HStack(spacing: 12) {
            FileIcon(url: update.app.url, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(update.app.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color)
                HStack(spacing: 6) {
                    Text(update.app.version ?? "Installed")
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).accessibilityLabel("to")
                    Text(update.newVersion).foregroundStyle(p.status(OrbitColor.good)).fontWeight(.semibold)
                }
                .font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color)
            }
            Spacer(minLength: 8)
            if let n = update.releaseNotes { Button("What is new") { app.visit(n) }.buttonStyle(LinkPill()).font(.system(size: 12.5)) }
            if let d = update.downloadURL { Button("Get update") { app.visit(d) }.buttonStyle(GhostButtonStyle(compact: true)).help("Opens the download page or the App Store") }
            else { Button("Open app") { app.launch(update.app) }.buttonStyle(GhostButtonStyle(compact: true)).help("This app updates itself from its own menu") }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? p.hover : .clear)).onHover { hover = $0 }
    }
}
