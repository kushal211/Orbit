import SwiftUI
import OrbitCore

/// The whole main window. Use it in a Window scene with .windowStyle(.hiddenTitleBar).
public struct RootView: View {
    let model: OrbitAppModel
    public init(model: OrbitAppModel) { self.model = model }
    public var body: some View { RootContent(model: model).preferredColorScheme(model.settings.appearance.scheme) }
}

struct RootContent: View {
    let model: OrbitAppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.isStill) private var isStill

    var body: some View {
        let onboarding = model.isShowingOnboarding, section = onboarding ? SectionID.smartCare : model.section
        let p = OrbitPalette(section, dark: scheme == .dark)
        ZStack {
            Ground(palette: p)
            if onboarding { OnboardingView(model: model).transition(.opacity) } else {
                HStack(spacing: 0) {
                    Sidebar(model: model).frame(width: 208)
                    screen.padding(.horizontal, 30).padding(.top, 34).padding(.bottom, 22).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .disabled(model.isCovered).accessibilityHidden(model.isCovered).transition(.opacity)
            }
            if let r = model.review {
                Color.black.opacity(p.isDark ? 0.46 : 0.24).contentShape(Rectangle()).onTapGesture {}.transition(.opacity)
                ReviewSheet(app: model, review: r).padding(24).transition(.scale(scale: 0.96).combined(with: .opacity))
            }
            if let u = model.shownUpdate, let m = model.updates {
                Color.black.opacity(p.isDark ? 0.46 : 0.24).contentShape(Rectangle()).onTapGesture {}.transition(.opacity)
                UpdateSheet(app: model, model: m, update: u).padding(24).transition(.scale(scale: 0.96).combined(with: .opacity))
            }
            if let t = model.toast { toast(t, p).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .environment(\.palette, p)
        .tint(OrbitColor.segments[3].color)
        .frame(minWidth: 940, maxWidth: .infinity, minHeight: 620, maxHeight: .infinity)
        .ignoresSafeArea()
        .background(WindowSetup())
        .animation(OrbitMotion.screen, value: model.section).animation(OrbitMotion.screen, value: model.review?.id).animation(OrbitMotion.screen, value: model.shownUpdate?.version)
        .animation(OrbitMotion.screen, value: model.toast).animation(OrbitMotion.screen, value: onboarding).animation(.easeInOut(duration: 0.35), value: scheme)
        .transaction { if reduceMotion || isStill { $0.animation = nil } }
        .task { await model.lens.refreshVolumes(); model.refreshAccess() }
        .task {
            // Asks every hour whether a day has passed, so an Orbit that stays open finds updates too.
            while !Task.isCancelled, let u = model.updates {
                await u.checkIfDue(mayShow: model.review == nil && !model.isShowingOnboarding)
                try? await Task.sleep(for: .seconds(3600))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshAccess(); model.deepScan?.refresh(); Task { if model.section == .protection { await model.deepScan?.loadHistory() } }; Task { await model.lens.refreshVolumes() } }
        .onChange(of: model.toast) { _, t in if let t { AccessibilityNotification.Announcement(t).post() } }
    }

    private var screen: some View {
        Group {
            switch model.section {
            case .smartCare: SmartCareScreen(app: model)
            case .applications: AppsScreen(app: model)
            case .spaceLens: LensScreen(app: model)
            case .startup: StartupScreen(app: model)
            case .backup: if let b = model.backup, let r = model.restore { BackupScreen(app: model, backup: b, restore: r) }
            case .assistant: AssistantScreen(app: model)
            case .protection where model.deepScan?.isShowing == true: if let d = model.deepScan { DeepScanScreen(app: model, deep: d) }
            default: if let m = model.sections[model.section] { SectionScreen(app: model, model: m) }
            }
        }
        .id(model.section)
        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity.animation(.easeOut(duration: 0.12))))
    }

    private func toast(_ t: String, _ p: OrbitPalette) -> some View {
        let label = Text(t).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).padding(.horizontal, 18).padding(.vertical, 11)
        return Group {
            // Glass only where something really floats above the content.
            if solid || isStill { label.background(Capsule(style: .circular).fill(p.sheet.color)).overlay(Capsule(style: .circular).strokeBorder(p.line)) } else { label.glassEffect(.regular.tint(p.sheet.color.opacity(0.6)), in: .capsule) }
        }
        .shadow(color: .black.opacity(0.25), radius: 16, y: 8).padding(.bottom, 82).frame(maxHeight: .infinity, alignment: .bottom).allowsHitTesting(false)
    }
}

/// The section's color with light falling in from the top right.
struct Ground: View {
    let palette: OrbitPalette
    var body: some View {
        ZStack {
            LinearGradient(colors: [palette.groundTop.color, palette.ground.color, palette.groundBottom.color], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [palette.isDark ? palette.glow.mixed(.white, 0.1).color.opacity(0.33) : .white.opacity(0.85), .clear], center: UnitPoint(x: 0.78, y: -0.14), startRadius: 0, endRadius: 760)
            RadialGradient(colors: [palette.glow.color.opacity(palette.isDark ? 0.13 : 0.1), .clear], center: UnitPoint(x: 0.44, y: 0.6), startRadius: 0, endRadius: 420)
            RadialGradient(colors: [palette.groundBottom.color.opacity(0.7), .clear], center: UnitPoint(x: 0.3, y: 1.15), startRadius: 0, endRadius: 560)
        }
    }
}

struct Sidebar: View {
    let model: OrbitAppModel
    @Namespace private var space
    @Environment(\.palette) private var p
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Room for the window buttons.
            Color.clear.frame(height: 46)
            ForEach(model.shownSections) { s in
                SidebarRow(section: s, isCurrent: model.section == s, status: status(s), space: space) { model.select(s) }.help("\(s.title), Command-\(String(s.shortcut))")
                if s == .smartCare { Color.clear.frame(height: 8) }
            }
            Spacer(minLength: 12)
            if Orbit.isDryRun { Label("Test run, nothing is changed", systemImage: "testtube.2").font(.system(size: 11.5, weight: .medium)).foregroundStyle(p.accent.color).padding(.leading, 10).padding(.bottom, 8) }
            Group { if let u = model.updates { SidebarVersion(model: u) } else { Text(AppVersion.current).font(.system(size: 11.5, weight: .medium)).foregroundStyle(p.dim.color) } }.padding(.leading, 10).padding(.bottom, 4)
            disk
        }
        .padding(.horizontal, 12).padding(.bottom, 14)
        .frame(maxHeight: .infinity)
        .background(LinearGradient(colors: [p.sidebar.color.opacity(p.isDark ? 0.62 : 0.6), p.sidebar.color.opacity(p.isDark ? 0.85 : 0.9)], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .trailing) { Rectangle().fill(p.isDark ? Color.white.opacity(0.07) : p.line).frame(width: 1) }
        .accessibilityElement(children: .contain).accessibilityLabel("Sections")
    }

    private func status(_ s: SectionID) -> SidebarRow.Status {
        switch s {
        case .smartCare: return model.smartCare.phase == .scanning ? .busy(model.smartCare.fraction) : .none
        case .applications: return model.apps.updates.isEmpty ? .none : .text("\(model.apps.updates.count)")
        case .spaceLens: return model.lens.phase == .mapping ? .busy(model.lens.progress.fraction ?? 0.25) : .none
        case .startup: return model.startup.state == .loading ? .busy(0.25) : .none
        case .backup: return model.backup?.busyFraction.map { .busy($0) } ?? model.restore?.busyFraction.map { .busy($0) } ?? .none
        case .assistant: return .none
        default:
            guard let m = model.sections[s] else { return .none }
            if m.isBusy { return .busy(m.progress.fraction ?? 0.25) }
            guard m.hasReport, m.phase != .done else { return .none }
            if m.countsItems { let n = m.selectedItems.count; return n > 0 ? .text("\(n)") : .none }
            return m.selectedBytes > 0 ? .text(ByteText.string(m.selectedBytes)) : .none
        }
    }

    @ViewBuilder private var disk: some View {
        HStack(spacing: 8) {
            if let v = model.lens.systemVolume, v.totalBytes > 0 {
                Button { model.select(.spaceLens) } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("\(ByteText.string(v.freeBytes)) free").font(OrbitFont.number(12.5, .semibold)).foregroundStyle(p.ink.color)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule(style: .circular).fill(p.track)
                                Capsule(style: .circular).fill(LinearGradient(colors: [OrbitColor.segments[3].color, OrbitColor.segments[2].color], startPoint: .leading, endPoint: .trailing)).frame(width: g.size.width * min(max(1 - Double(v.freeBytes) / Double(v.totalBytes), 0), 1))
                            }
                        }
                        .frame(height: 5)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).help("\(v.name), \(ByteText.string(v.totalBytes))").accessibilityLabel("\(v.name), \(ByteText.string(v.freeBytes)) free of \(ByteText.string(v.totalBytes))")
            } else { Spacer() }
            SettingsLink { Image(systemName: "gearshape").font(.system(size: 14, weight: .medium)).foregroundStyle(p.dim.color).frame(width: 30, height: 30).contentShape(Rectangle()) }.buttonStyle(PressStyle()).help("Settings").accessibilityLabel("Settings")
        }
        .padding(.leading, 10)
    }
}

struct SidebarRow: View {
    enum Status: Equatable { case none, text(String), busy(Double) }
    let section: SectionID, isCurrent: Bool, status: Status, space: Namespace.ID
    let action: () -> Void
    @Environment(\.palette) private var p
    @FocusState private var focused: Bool
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: section.symbol).font(.system(size: 14, weight: .medium)).symbolVariant(isCurrent ? .fill : .none).foregroundStyle(isCurrent ? p.accent.color : p.dim.color).frame(width: 22).padding(.trailing, 10)
                Text(section.title).font(.system(size: 13.5, weight: isCurrent ? .semibold : .medium)).foregroundStyle(isCurrent ? p.ink.color : p.dim.color).lineLimit(1).fixedSize()
                Spacer(minLength: 6)
                switch status {
                case .none: EmptyView()
                case .text(let t): Text(t).font(OrbitFont.number(11.5, .medium)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(p.dim.color).contentTransition(.numericText())
                case .busy(let f): ArcShape(start: 0, end: 1, thickness: 3).fill(p.track).overlay(ArcShape(start: 0, end: max(f, 0.06), thickness: 3).fill(OrbitColor.button.color)).frame(width: 15, height: 15).animation(OrbitMotion.morph, value: f)
                }
            }
            .padding(.horizontal, 10).frame(height: 36)
            .background {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(p.isDark ? AnyShapeStyle(Color.white.opacity(0.12)) : AnyShapeStyle(.white.opacity(0.85)))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(p.isDark ? 0.22 : 1), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                        .shadow(color: .black.opacity(p.isDark ? 0.16 : 0.08), radius: 5, y: 2).matchedGeometryEffect(id: "current", in: space)
                } else if hover { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(p.fill) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).focused($focused).focusEffectDisabled().focusOutline(focused, radius: 11).onHover { hover = $0 }
        .accessibilityLabel(section.title).accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityValue({ if case .text(let t) = status { t } else if case .busy = status { "Scanning" } else { "" } }())
    }
}

/// Lets the content reach under the title bar, whatever scene the window comes from.
private struct WindowSetup: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            guard let w = window else { return }
            w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.styleMask.insert(.fullSizeContentView)
            w.isMovableByWindowBackground = true; w.contentMinSize = NSSize(width: 940, height: 620)
        }
    }
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// Menu commands with the app's keyboard shortcuts. Add them to the main scene with .commands { OrbitCommands(model:) }.
public struct OrbitCommands: Commands {
    let model: OrbitAppModel
    @Environment(\.openWindow) private var openWindow
    public init(model: OrbitAppModel) { self.model = model }
    public var body: some Commands {
        CommandGroup(after: .appInfo) {
            if let u = model.updates { Button("Check for Updates…") { openWindow(id: "main"); Task { await u.checkNow() } }.disabled(u.phase == .checking || model.isCovered || model.isShowingOnboarding) }
        }
        CommandMenu("Go") {
            ForEach(model.shownSections) { s in
                Button(s.title) { model.select(s) }.keyboardShortcut(KeyEquivalent(s.shortcut), modifiers: .command).disabled(model.isShowingOnboarding)
            }
            Divider()
            Button("Scan") { model.scanCurrent() }.keyboardShortcut("r", modifiers: .command).disabled(model.isShowingOnboarding || model.section == .assistant || model.section == .backup)
        }
        CommandGroup(after: .textEditing) { Button("Find") { model.focusSearch() }.keyboardShortcut("f", modifiers: .command) }
        CommandGroup(replacing: .help) { Button("Full Disk Access Guide") { model.isShowingOnboarding = true } }
    }
}
