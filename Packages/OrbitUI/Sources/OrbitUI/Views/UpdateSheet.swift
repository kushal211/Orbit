import SwiftUI
import OrbitCore

/// Shows a newer version: what is new, and to skip it, wait or install it.
struct UpdateSheet: View {
    let app: OrbitAppModel, model: UpdateModel, update: OrbitUpdate
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: model.phase == .installed ? "checkmark.circle" : "arrow.down.circle").font(.system(size: 30, weight: .medium)).foregroundStyle(p.accent.color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.phase == .installed ? "Orbit \(update.version) is installed" : "Orbit \(update.version) is available").font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color).accessibilityAddTraits(.isHeader)
                    Text(detail).font(.system(size: 13)).foregroundStyle(p.dim.color)
                }
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 16)
            Rectangle().fill(p.line).frame(height: 1)
            ScrollView { notes.padding(.horizontal, 24).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(height: 230).background(p.isDark ? Color.black.opacity(0.12) : .white.opacity(0.5))
            message
            footer
        }
        .frame(width: 540)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(LinearGradient(colors: [p.sheet.mixed(.white, p.isDark ? 0.09 : 0.6).color, p.sheet.color], startPoint: .top, endPoint: .bottom)))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(p.isDark ? 0.3 : 1), p.line], startPoint: .top, endPoint: .bottom), lineWidth: 1).allowsHitTesting(false))
        .shadow(color: .black.opacity(p.isDark ? 0.55 : 0.28), radius: 40, y: 22)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    }

    private var detail: String {
        if model.phase == .installed { return "Version \(model.current) stays open until Orbit restarts." }
        return "You have \(model.current)." + (update.bytes > 0 ? " The download is \(ByteText.string(update.bytes))." : "")
    }
    @ViewBuilder private var notes: some View {
        let lines = UpdateNotes.lines(update.notes)
        VStack(alignment: .leading, spacing: 8) {
            if lines.isEmpty { Text("This release has no notes.").foregroundStyle(p.dim.color) }
            ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                switch l {
                case .heading(let t): Text(t).font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color).padding(.top, i == 0 ? 0 : 8).accessibilityAddTraits(.isHeader)
                case .bullet(let t): HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•").accessibilityHidden(true); Text(rich(t)).fixedSize(horizontal: false, vertical: true) }
                case .text(let t): Text(rich(t)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 13)).foregroundStyle(p.ink.color).textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { app.visit($0); return .handled })
    }
    private func rich(_ s: String) -> AttributedString { (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s) }

    @ViewBuilder private var message: some View {
        if case .failed(let why) = model.phase { NoticeBar(symbol: "exclamationmark.triangle", text: why).padding(.horizontal, 16).padding(.vertical, 10) }
        else if let why = model.obstacle { NoticeBar(symbol: "info.circle", text: why, tint: OrbitColor.segments[3]).padding(.horizontal, 16).padding(.vertical, 10) }
        else if update.download == nil { NoticeBar(symbol: "info.circle", text: "This release has no download that Orbit can install.", tint: OrbitColor.segments[3]).padding(.horizontal, 16).padding(.vertical, 10) }
    }

    @ViewBuilder private var footer: some View {
        switch model.phase {
        case .working(let step):
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(text(step)).font(OrbitFont.number(13, .semibold)).foregroundStyle(p.ink.color)
                    GeometryReader { g in
                        Capsule(style: .circular).fill(p.track).overlay(alignment: .leading) { Capsule(style: .circular).fill(p.accent.color).frame(width: g.size.width * fraction(step)) }
                    }
                    .frame(height: 5).accessibilityHidden(true)
                }
                if case .downloading = step { Button("Stop") { model.cancel() }.buttonStyle(GhostButtonStyle()).keyboardShortcut(.cancelAction) }
            }
            .padding(.horizontal, 18).padding(.vertical, 12).background(p.isDark ? Color.black.opacity(0.17) : p.fill)
            .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
        case .installed:
            ActionFooter(text: "The old version is in the Trash.") {
                Button("Restart Orbit") { if let why = model.busyReason() { app.say(why) } else { model.restart() } }.buttonStyle(PrimaryButtonStyle(.compact)).keyboardShortcut(.defaultAction)
            }
        default:
            HStack(spacing: 10) {
                Button("Skip this version") { model.skip() }.buttonStyle(GhostButtonStyle()).help("Orbit does not offer \(update.version) again by itself. Check for updates still shows it.")
                Spacer(minLength: 8)
                Button("Later") { model.later() }.buttonStyle(GhostButtonStyle()).keyboardShortcut(.cancelAction)
                if update.download != nil, model.obstacle == nil {
                    Button("Download and install") { model.install() }.buttonStyle(PrimaryButtonStyle(.compact)).keyboardShortcut(.defaultAction).help("Orbit closes and opens again. The old version goes to the Trash.")
                } else { Button("Open download page") { app.visit(update.page); model.later() }.buttonStyle(PrimaryButtonStyle(.compact)).keyboardShortcut(.defaultAction) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10).background(p.isDark ? Color.black.opacity(0.17) : p.fill)
            .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
        }
    }
    private func text(_ s: OrbitUpdateStep) -> String {
        switch s { case .downloading(let f): "Downloading, \(Int(f * 100))%"; case .checking: "Checking the signature"; case .installing: "Installing" }
    }
    private func fraction(_ s: OrbitUpdateStep) -> Double { if case .downloading(let f) = s { min(max(f, 0), 1) } else { 1 } }
}

/// The version above the disk bar. A click looks for a newer one, or shows the one that was found.
struct SidebarVersion: View {
    let model: UpdateModel
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        let new = model.offered
        Button { if new != nil { model.show() } else { Task { await model.checkNow() } } } label: {
            HStack(spacing: 5) {
                if new != nil { Image(systemName: "arrow.down.circle.fill").font(.system(size: 11.5, weight: .semibold)) }
                Text(model.phase == .checking ? "Checking for updates" : new.map { "Update to \($0.version)" } ?? AppVersion.current).underline(hover)
            }
            .font(.system(size: 11.5, weight: new == nil ? .medium : .semibold)).foregroundStyle(new == nil ? p.dim.color : p.accent.color).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.disabled(model.phase == .checking)
        .help(new == nil ? "Check for updates" : "Show what is new").accessibilityHint(new == nil ? "Checks for updates" : "Shows what is new")
    }
}
