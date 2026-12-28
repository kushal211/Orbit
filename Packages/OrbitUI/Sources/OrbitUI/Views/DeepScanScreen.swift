import OrbitCore
import SwiftUI
import UniformTypeIdentifiers

/// Switches Protection between Orbit's own check and the user's script.
struct ProtectionTabs: View {
    @Bindable var deep: DeepScanModel
    var body: some View { Segments(options: [(false, "Quick check"), (true, "Deep scan")], selection: $deep.isShowing) }
}

/// A button with its own file picker.
struct PickButton: View {
    let title: String, types: [UTType]
    var isPrimary = false
    let onPick: (URL) -> Void
    @State private var isPicking = false
    var body: some View {
        Group {
            if isPrimary { Button(title) { isPicking = true }.buttonStyle(PrimaryButtonStyle()) } else { Button(title) { isPicking = true }.buttonStyle(GhostButtonStyle(compact: true)) }
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: types) { if let u = try? $0.get() { onPick(u) } }
    }
}

struct DeepScanScreen: View {
    let app: OrbitAppModel
    @Bindable var deep: DeepScanModel
    @Environment(\.palette) private var p
    @Environment(\.isStill) private var isStill

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: SectionID.protection.title, subtitle: "Runs your own malware script and shows what it finds.") { ProtectionTabs(deep: deep) }
            notices
            GeometryReader { geo in
                let side = deep.script.isReady && !deep.isRunning, width = min(geo.size.width, OrbitSize.content)
                let ring = side ? min(width * 0.4, geo.size.height - 104, 400) : min(geo.size.height - 104, width, OrbitSize.ring)
                HStack(spacing: 34) {
                    VStack(spacing: 18) {
                        OrbitRing(mode: mode) { center }.frame(width: ring, height: ring)
                        below.frame(minHeight: 64, alignment: .top)
                    }
                    .frame(width: side ? ring : width)
                    if side { list.frame(maxWidth: .infinity, maxHeight: .infinity).transition(.opacity) }
                }
                .frame(width: width, height: geo.size.height).frame(width: geo.size.width)
            }
        }
        .animation(OrbitMotion.screen, value: deep.phase)
        .task { deep.refresh(); if !isStill { await deep.loadHistory() } }
        .alert("Clean this Mac with your script?", isPresented: $deep.isConfirmingClean) {
            Button("Cancel", role: .cancel) {}
            Button("Clean", role: .destructive) { deep.confirmClean() }
        } message: {
            Text("The script deletes files permanently. They do not go to the Trash, and this cannot be undone or stopped once it begins. Running as administrator, it may also find items the preview could not see.\n\nmacOS will ask for your password.")
        }
    }

    // MARK: Ring

    private var mode: RingMode {
        switch deep.phase {
        case .running: .scanning(deep.progress.fraction)
        case .result(let r): r.verdict == .preview || r.verdict == .stopped ? .idle : .complete(r.verdict.color)
        case .idle, .failed: .idle
        }
    }
    @ViewBuilder private var center: some View {
        if case .running(let m) = deep.phase {
            HubProgress(progress: ScanProgress(fraction: deep.progress.fraction, step: deep.progress.step), showsBytes: false) {
                if m != .clean || deep.isWaitingForPassword { Button("Stop") { deep.stop() }.buttonStyle(GhostButtonStyle(compact: true)) }
            }
        } else {
            switch deep.script {
            case .none(let suggestion):
                HubMessage(symbol: "terminal", title: "Choose your script", detail: deep.scriptProblem ?? (suggestion == nil ? "Orbit runs it only after you approve it." : "Found in scripts/scan-me")) {
                    if let suggestion { Button("Use this script") { deep.choose(suggestion) }.buttonStyle(PrimaryButtonStyle()).help(suggestion.path) }
                    else { PickButton(title: "Choose script", types: [.item], isPrimary: true) { deep.choose($0) } }
                }
            case .missing:
                HubMessage(symbol: "questionmark.folder", title: "Script not found", detail: deep.scriptProblem ?? "It was moved or deleted.") { PickButton(title: "Choose script", types: [.item], isPrimary: true) { deep.choose($0) } }
            case .changed(let u):
                HubMessage(symbol: "exclamationmark.shield", title: "The script changed", detail: deep.scriptProblem ?? "Look at it, then approve it if the change is yours.") { Button("Approve") { deep.choose(u) }.buttonStyle(PrimaryButtonStyle()) }
            case .ready: ready
            }
        }
    }
    @ViewBuilder private var ready: some View {
        switch deep.phase {
        case .result(let r):
            HubMessage(symbol: r.verdict.symbol, title: title(r), detail: detail(r)) {
                if r.verdict == .problems { Button("Preview clean") { deep.previewClean() }.buttonStyle(PrimaryButtonStyle()) }
                else if deep.offersClean { Button("Clean") { deep.askToClean() }.buttonStyle(PrimaryButtonStyle(danger: true)) }
                else { Button("Scan again") { deep.scan() }.buttonStyle(GhostButtonStyle()) }
            }
        case .failed(let why): HubMessage(symbol: "exclamationmark.triangle", title: "Not started", detail: why) { Button("Try again") { deep.scan() }.buttonStyle(PrimaryButtonStyle()) }
        default: HubMessage(symbol: "shield.lefthalf.filled", title: "Ready", detail: "Can take from minutes to over an hour") { Button("Scan") { deep.scan() }.buttonStyle(PrimaryButtonStyle()) }
        }
    }
    private func title(_ r: DeepReport) -> String {
        switch r.verdict { case .incomplete: "Nothing detected"; case .problems: r.count(.hit) > 0 ? countText(r.count(.hit), "problem") : "Problems"; default: r.verdict.title }
    }
    private func detail(_ r: DeepReport) -> String {
        let when = r.date.formatted(.dateTime.month().day().hour().minute())
        let warned = r.count(.warning) > 0 ? countText(r.count(.warning), "warning") + ", " : ""
        return switch r.verdict {
        case .incomplete: warned + (r.count(.skipped) > 0 ? "\(r.count(.skipped)) skipped, \(when)" : "not every check ran, \(when)")
        case .unknown: "No verdict that can be trusted. Look at the log. \(when)"
        case .preview: "Nothing was changed, \(when)"
        case .clean, .problems: warned + when
        case .stopped: when
        }
    }
    @ViewBuilder private var below: some View {
        if case .running(let m) = deep.phase {
            VStack(spacing: 6) {
                PathTicker(path: deep.progress.line).frame(height: 20)
                Text(deep.isWaitingForPassword ? "Nothing starts before you enter your password." : m == .clean ? "Cleaning cannot be stopped. Keep your Mac on." : "You can use the rest of Orbit or close the window. The scan goes on.").font(OrbitFont.caption).foregroundStyle(p.dim.color)
            }
        } else if deep.script.isReady {
            HStack(spacing: 8) {
                Button("Scan as administrator") { deep.scanAsAdministrator() }.help("Runs every check. macOS asks for your password.")
                Button("Preview clean") { deep.previewClean() }.help("Lists what a clean would do. Nothing is changed.")
            }
            .buttonStyle(GhostButtonStyle(compact: true))
        } else if case .changed(let u) = deep.script {
            Button("Show in Finder") { app.reveal(u) }.buttonStyle(GhostButtonStyle(compact: true))
        } else if case .none(_?) = deep.script {
            PickButton(title: "Choose another", types: [.item]) { deep.choose($0) }
        }
    }

    @ViewBuilder private var notices: some View {
        if !app.hasFullDiskAccess, deep.script.isReady, !deep.isRunning {
            NoticeBar(symbol: "lock", text: "Full Disk Access is off, so the script cannot read some folders.", action: ("Turn it on", { app.isShowingOnboarding = true }))
        }
        if let r = deep.report, r.lackedAccess, app.hasFullDiskAccess { NoticeBar(symbol: "lock", text: "Full Disk Access was off during this run, so some folders may not have been read.") }
        if let s = deep.report?.scope { NoticeBar(symbol: "folder", text: "File checks covered only \((s as NSString).abbreviatingWithTildeInPath).", tint: OrbitColor.segments[3]) }
        if let r = deep.report, !r.warnings.isEmpty { NoticeBar(symbol: "exclamationmark.circle", text: r.warnings.joined(separator: " "), tint: OrbitColor.danger) }
        if let r = deep.report, r.verdict == .preview, deep.isFresh {
            NoticeBar(symbol: "info.circle", text: "This preview ran without administrator rights, so a clean may find more than is listed here.", tint: OrbitColor.segments[3])
        }
    }

    // MARK: Results and history

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if deep.report != nil { Segments(options: [(.results, "Results"), (.history, "History")], selection: $deep.side) }
                else { Text("History").font(OrbitFont.headline).foregroundStyle(p.ink.color).accessibilityAddTraits(.isHeader) }
                Spacer(minLength: 0)
                if deep.report != nil, deep.side == .results {
                    if let u = deep.report?.logURL { Button("Show log") { app.reveal(u) }.buttonStyle(GhostButtonStyle(compact: true)) }
                    SymbolButton(symbol: "xmark", label: "Close result") { deep.closeReport() }
                } else if !deep.runs.isEmpty {
                    Segments(options: [(false, "All"), (true, "Only problems")], selection: $deep.onlyProblems)
                }
            }
            .frame(height: 32)
            if let r = deep.report, deep.side == .results { results(r) } else { history }
        }
        .padding(.vertical, 8)
    }
    private func results(_ r: DeepReport) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if r.groups.isEmpty { Text("The log has no checks to show.").font(OrbitFont.body).foregroundStyle(p.dim.color).padding(.top, 20) }
                ForEach(r.groups) { g in
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 11) {
                            ItemIcon(url: nil, symbol: g.symbol, size: 32, tint: g.status.color)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(g.title).font(OrbitFont.headline).foregroundStyle(p.ink.color)
                                Text(summary(g)).font(OrbitFont.caption).foregroundStyle(p.dim.color)
                            }
                        }
                        .padding(12).accessibilityElement(children: .combine)
                        ForEach(g.sections) { s in
                            Rectangle().fill(p.line).frame(height: 1).padding(.leading, 55)
                            DeepSectionRow(section: s, isOpen: deep.openSections.contains(DeepScanModel.key(g, s))) { withAnimation(OrbitMotion.quick) { deep.toggle(g, s) } }
                        }
                    }
                    .panel(p, radius: 15)
                }
            }
            .padding(.vertical, 4).padding(.horizontal, 2)
        }
        .modifier(EdgeFade())
    }
    private func summary(_ g: DeepGroup) -> String {
        let parts = [(DeepStatus.hit, "problem"), (.warning, "warning")].compactMap { s, n in g.count(s) > 0 ? countText(g.count(s), n) : nil } + (g.count(.skipped) > 0 ? ["\(g.count(.skipped)) skipped"] : [])
        return parts.isEmpty ? g.subtitle : parts.joined(separator: ", ")
    }

    @ViewBuilder private var history: some View {
        if deep.shownRuns.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "clock").font(.system(size: 22, weight: .medium)).foregroundStyle(p.dim.color).accessibilityHidden(true)
                Text(!deep.historyLoaded ? "Reading the logs" : deep.runs.isEmpty ? "No runs yet" : "No problems in the history").font(OrbitFont.headline).foregroundStyle(p.ink.color)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(deep.shownRuns) { r in
                        DeepRunRow(run: r) { deep.open(r) } onReveal: { app.reveal(r.url) }
                        Rectangle().fill(p.line).frame(height: 1).padding(.leading, 46)
                    }
                }
                .panel(p, radius: 15).padding(.vertical, 4).padding(.horizontal, 2)
            }
            .modifier(EdgeFade())
        }
    }
}

private struct DeepSectionRow: View {
    let section: DeepSection, isOpen: Bool
    let onToggle: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    Image(systemName: section.status.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.status(section.status.color)).frame(width: 32)
                    Text(section.title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).lineLimit(isOpen ? nil : 1).multilineTextAlignment(.leading)
                    Spacer(minLength: 6)
                    Chevron(open: isOpen)
                }
                .padding(.horizontal, 12).padding(.vertical, 5).background(hover ? p.hover : .clear).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hover = $0 }
            .accessibilityLabel(section.title).accessibilityValue(section.status.spoken).accessibilityHint(isOpen ? "Hides the details" : "Shows the details")
            if isOpen {
                VStack(alignment: .leading, spacing: 7) {
                    if section.lines.isEmpty { Text("Nothing was reported.").font(OrbitFont.caption).foregroundStyle(p.dim.color) }
                    ForEach(section.lines) { l in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: l.status.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(p.status(l.status.color)).accessibilityLabel(l.status.spoken)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(l.text).font(.system(size: 12)).foregroundStyle(p.ink.color)
                                if !l.details.isEmpty { Text(l.details.joined(separator: "\n")).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.dim.color) }
                            }
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 54).padding(.trailing, 14).padding(.top, 3).padding(.bottom, 11)
            }
        }
    }
}

private struct DeepRunRow: View {
    let run: DeepRun
    let onOpen: () -> Void, onReveal: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        HStack(spacing: 6) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Image(systemName: run.verdict.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.status(run.verdict.color)).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(run.verdict.title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).lineLimit(1)
                        Text("\(run.mode.title), \(run.date.formatted(date: .abbreviated, time: .shortened))" + (run.warnings > 0 ? ", \(countText(run.warnings, "warning"))" : "") + (run.scope.map { ", only \(($0 as NSString).lastPathComponent)" } ?? "")).font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint("Opens this result")
            SymbolButton(symbol: "magnifyingglass", label: "Show in Finder", action: onReveal)
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 7).background(hover ? p.hover : .clear).onHover { hover = $0 }
    }
}

/// The last deep scan, in Smart Care. It takes too long to be part of the scan there.
struct DeepLastBar: View {
    let app: OrbitAppModel
    var body: some View {
        if let d = app.deepScan, let l = d.last, d.script.isReady, !d.isRunning {
            NoticeBar(symbol: l.verdict == .problems ? "exclamationmark.shield" : "shield.lefthalf.filled", text: "Last deep scan \(l.date.formatted(date: .abbreviated, time: .shortened)): " + l.summary, tint: l.verdict.color, action: ("Open", { app.showDeepScan() }))
        }
    }
}
