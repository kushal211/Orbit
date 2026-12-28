import OrbitCore
import SwiftUI

/// The menu bar panel: alerts and tiles, a detail view for each tile, and settings.
public struct MenuPanelView: View {
    let model: MenuModel
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public init(model: MenuModel) { self.model = model }

    public var body: some View {
        ZStack(alignment: .top) {
            switch model.route {
            case .home:
                fitted { HomeView(model: model, ns: ns, go: go) }.transition(.opacity)
            case .detail(let kind):
                fitted { DetailView(model: model, kind: kind, back: { go(.home) }) }
                    .background { Surface(corner: Metrics.corner - 4).matchedGeometryEffect(id: kind, in: ns).opacity(0).allowsHitTesting(false) }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: anchor(kind))))
            case .settings:
                fitted { SettingsView(model: model, back: { go(.home) }) }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 14)))
            }
        }
        .frame(width: Metrics.width)
        .background(PanelBackground())
        .clipShape(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous))
        .foregroundStyle(Tone.ink)
        .tint(Tone.button)
        .background {
            Group {
                Button("") { go(.settings) }.keyboardShortcut(",")
                Button("") { model.open(nil) }.keyboardShortcut("o")
                Button("") { go(.home) }.keyboardShortcut("[").disabled(model.route == .home)
            }
            .opacity(0).focusable(false).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Orbit")
    }

    private func go(_ route: MenuModel.Route) {
        withAnimation(Motion.morph(reduceMotion)) {
            model.cancelQuit()
            model.route = route
        }
    }
    /// The detail grows out of the tile that was clicked.
    private func anchor(_ kind: TileKind) -> UnitPoint {
        let tiles = model.tiles
        guard let i = tiles.firstIndex(of: kind) else { return .top }
        let rows = Double(max((tiles.count + 1) / 2, 1))
        return UnitPoint(x: i % 2 == 0 ? 0.25 : 0.75, y: (Double(i / 2) + 0.5) / rows)
    }
    /// Natural height, or scrolling when the display is too short for it.
    private func fitted(@ViewBuilder _ content: () -> some View) -> some View {
        let view = content().padding(Metrics.padding)
        return ViewThatFits(in: .vertical) {
            view
            ScrollView { view }.scrollIndicators(.automatic)
        }
    }
}

// MARK: Home

struct HomeView: View {
    let model: MenuModel, ns: Namespace.ID
    let go: (MenuModel.Route) -> Void
    @State private var showsAllAlerts = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Metrics.gap) {
            alerts
            if model.tiles.isEmpty {
                VStack(spacing: 10) {
                    Text("All tiles are hidden").font(.rounded(15))
                    Button("Choose tiles") { go(.settings) }.buttonStyle(PillStyle())
                }
                .frame(maxWidth: .infinity, minHeight: 130)
            }
            ForEach(TileLayout.rows(model.tiles), id: \.self) { row in
                HStack(spacing: Metrics.gap) {
                    ForEach(row) { kind in TileView(model: model, kind: kind, ns: ns) { go(.detail(kind)) } }
                }
            }
            footer
        }
        .animation(Motion.morph(reduceMotion), value: model.alerts.map(\.id))
    }

    @ViewBuilder private var alerts: some View {
        let all = model.alerts, shown = showsAllAlerts ? all : Array(all.prefix(1))
        ForEach(shown) { alert in
            AlertCard(model: model, alert: alert, go: go)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95)))
        }
        if all.count > 1 {
            Button { withAnimation(Motion.morph(reduceMotion)) { showsAllAlerts.toggle() } } label: {
                HStack(spacing: 5) {
                    Text(showsAllAlerts ? "Show fewer" : MenuFormat.count(all.count - 1, "more alert", "more alerts"))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(showsAllAlerts ? 180 : 0))
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tone.dim)
                .frame(maxWidth: .infinity, minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Open Orbit") { model.open(nil) }.buttonStyle(PillStyle(kind: .primary))
            Spacer(minLength: 4)
            if let s = model.snapshot {
                HStack(spacing: 6) {
                    Circle().fill(s.memoryPressure.color).frame(width: 7, height: 7)
                    Text("Memory pressure \(s.memoryPressure.word)").font(.system(size: 12)).foregroundStyle(Tone.dim)
                }
                .accessibilityElement(children: .combine)
            }
            Button { go(.settings) } label: { Image(systemName: "gearshape") }
                .buttonStyle(IconStyle()).help("Settings").accessibilityLabel("Settings")
        }
        .padding(.top, 4)
    }
}

extension SystemSnapshot.Pressure {
    var word: String {
        switch self {
        case .normal: "normal"
        case .warning: "raised"
        case .critical: "high"
        }
    }
    var color: Color {
        switch self {
        case .normal: Tone.mint
        case .warning: Tone.yellow
        case .critical: Tone.coral
        }
    }
}

extension TileKind {
    var color: Color {
        switch self {
        case .protection, .network, .updates: Tone.mint
        case .storage: Tone.sky
        case .memory: Tone.yellow
        case .battery, .deepScan: Tone.violet
        case .cpu: Tone.coral
        case .devices: Tone.rose
        }
    }
}

struct TileView: View {
    let model: MenuModel, kind: TileKind, ns: Namespace.ID
    let action: () -> Void
    var body: some View {
        let content = model.content(kind)
        Button(action: action) { TileFace(model: model, kind: kind, content: content) }
            .buttonStyle(TileStyle(kind: kind, ns: ns))
            .accessibilityLabel(kind.title)
            .accessibilityValue(content.value + ", " + content.detail)
            .accessibilityHint("Shows details")
            .overlay(alignment: .topTrailing) {
                if kind == .deepScan, let deep = model.deepScan, deep.isReady, !deep.isActive {
                    Button { model.scanAsAdministrator() } label: { Image(systemName: "play.fill") }
                        .buttonStyle(IconStyle(size: 26)).help("Scan as administrator").accessibilityLabel("Scan as administrator")
                        .padding(.top, 7).padding(.trailing, 8)
                }
            }
    }
}

private struct TileStyle: ButtonStyle {
    let kind: TileKind, ns: Namespace.ID
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, kind: kind, ns: ns) }
    private struct Face: View {
        let configuration: Configuration, kind: TileKind, ns: Namespace.ID
        @State private var hovering = false
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Metrics.tileCorner, style: .continuous)
            configuration.label
                .frame(maxWidth: .infinity, minHeight: Metrics.tileHeight, maxHeight: Metrics.tileHeight)
                .clipShape(shape)
                .background { Surface(hovering: hovering).matchedGeometryEffect(id: kind, in: ns) }
                .overlay { if focused { shape.inset(by: -1).stroke(Tone.sky, lineWidth: 2) } }
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.14), value: hovering)
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
        }
    }
}

private struct TileFace: View {
    let model: MenuModel, kind: TileKind, content: TileContent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var tint: Color { content.mood == .attention ? Tone.coral : content.mood == .unknown ? Tone.faint : kind.color }

    var body: some View {
        ZStack(alignment: .topLeading) {
            graph
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: kind == .battery ? 11 : 12, weight: .semibold)).foregroundStyle(tint).frame(width: 18, alignment: .leading)
                    Text(kind.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Tone.dim)
                }
                .frame(height: 16)
                Text(content.value).font(.rounded(20, .bold)).monospacedDigit().foregroundStyle(Tone.ink)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(Motion.value(reduceMotion), value: content.value)
                    // The same line height in every tile, also when a long value is set smaller.
                    .frame(height: 24)
                    .padding(.top, 7)
                Text(content.detail).font(.system(size: 12)).monospacedDigit().foregroundStyle(Tone.dim).padding(.top, 1)
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .padding(EdgeInsets(top: 11, leading: 13, bottom: 10, trailing: content.gauge == nil ? 13 : 58))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var symbol: String {
        switch kind {
        case .protection: content.mood == .attention ? "exclamationmark.shield" : kind.symbol
        case .battery: model.snapshot?.battery.map { $0.symbol } ?? kind.symbol
        case .devices: model.snapshot?.devices.first?.symbol ?? kind.symbol
        default: kind.symbol
        }
    }
    @ViewBuilder private var graph: some View {
        switch kind {
        case .cpu: spark(\.cpu, ceiling: max(40, (model.history.samples.map(\.cpu).max() ?? 0) * 1.1))
        case .network: spark(\.download, ceiling: HistoryChart.niceCeiling(model.history.samples.map(\.download).max() ?? 0))
        case .devices: corner(4) { ForEach(chargedDevices) { DeviceRing(device: $0) } }
        case .updates: corner(2) { ForEach(model.status.updates.prefix(3)) { AppIcon(path: $0.path, size: 21) } }
        default:
            if let g = content.gauge {
                Ring(value: g, color: tint, lineWidth: 6).frame(width: 42, height: 42)
                    .padding(.trailing, 13).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
        }
    }
    /// Lowest batteries first, because those need attention.
    private var chargedDevices: [ConnectedDevice] {
        Array((model.snapshot?.devices ?? []).filter { $0.batteryPercent != nil }.sorted { $0.batteryPercent! < $1.batteryPercent! }.prefix(2))
    }
    private func corner(_ spacing: CGFloat, @ViewBuilder _ marks: () -> some View) -> some View {
        HStack(spacing: spacing) { marks() }.padding(.top, 8).padding(.trailing, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
    private func spark(_ value: KeyPath<HistorySample, Double>, ceiling: Double) -> some View {
        Sparkline(samples: model.history.samples, value: value, ceiling: ceiling, color: tint)
            .frame(height: 22).frame(maxHeight: .infinity, alignment: .bottom)
            // Below the text, strongest at the newest reading.
            .mask(LinearGradient(colors: [.black.opacity(0.35), .black], startPoint: .leading, endPoint: .trailing))
    }
}

private struct DeviceRing: View {
    let device: ConnectedDevice
    var body: some View {
        let level = device.batteryPercent ?? 0
        Ring(value: Double(level) / 100, color: level <= 20 ? Tone.coral : Tone.rose, lineWidth: 2.4) {
            Image(systemName: device.symbol).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Tone.dim)
        }
        .frame(width: 24, height: 24)
    }
}

extension BatteryInfo {
    var symbol: String {
        if isCharging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

// MARK: Alerts

struct AlertCard: View {
    let model: MenuModel, alert: SystemAlert
    let go: (MenuModel.Route) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.tileCorner, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(alert.title).font(.rounded(14, .bold))
                    Text(alert.message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if let p = quitTarget, model.pendingQuit?.process.pid == p.pid {
                QuitPrompt(model: model, onAlert: true)
            } else {
                HStack(spacing: 7) {
                    if let action { Button(action.0, action: action.1).buttonStyle(PillStyle(kind: .onAlert)) }
                    Menu {
                        ForEach(IgnorePeriod.allCases, id: \.self) { period in
                            Button(period.title) { withAnimation(Motion.morph(reduceMotion)) { model.ignore(alert, period) } }
                        }
                    } label: { HStack(spacing: 5) { Text("Ignore"); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) } }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(PillStyle(kind: .onAlert)).fixedSize()
                }
            }
        }
        .foregroundStyle(Tone.alertInk)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(LinearGradient(colors: [Color(hex: 0xFF8D70), Tone.alert], startPoint: .top, endPoint: .bottom))
                .overlay { shape.strokeBorder(.white.opacity(0.3), lineWidth: 0.75) }
        }
    }

    @ViewBuilder private var icon: some View {
        switch alert.kind {
        case .appNotResponding(let p) where p.bundleURL != nil: AppIcon(path: p.bundleURL?.path, size: 34)
        case .appMovedToTrash(let url): AppIcon(path: url.path, size: 34)
        default:
            Image(systemName: alert.type.symbol).font(.system(size: 15, weight: .semibold)).frame(width: 34, height: 34)
                .background(Circle().fill(.black.opacity(0.12))).accessibilityHidden(true)
        }
    }
    private var quitTarget: ProcessUsage? {
        if case .appNotResponding(let p) = alert.kind, p.canQuit { return p }
        return nil
    }
    private var action: (String, () -> Void)? {
        switch alert.kind {
        case .lowDisk(let v): v.url.path == "/" || v.isInternal ? ("Free up space", { model.open(.cleanup) }) : ("Show disk", { go(.detail(.storage)) })
        case .highMemory: ("Show top apps", { go(.detail(.memory)) })
        case .appNotResponding: quitTarget.map { p in ("Force quit", { withAnimation(Motion.morph(reduceMotion)) { model.askToQuit(p, forceOnly: true) } }) }
        case .lowDeviceBattery: ("Show devices", { go(.detail(.devices)) })
        case .appMovedToTrash: ("Find leftovers", { model.open(.applications, group: "leftovers") })
        }
    }
}

/// Asks before an app is quit, then says what happened.
struct QuitPrompt: View {
    let model: MenuModel
    var onAlert = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let p = model.pendingQuit {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if !onAlert { AppIcon(path: p.process.bundleURL?.path, size: 30) }
                    VStack(alignment: .leading, spacing: 2) {
                        if !(onAlert && p.stage == .asking) { Text(title(p)).font(.system(size: 13, weight: .semibold)) }
                        Text(message(p)).font(.system(size: 12)).foregroundStyle(onAlert ? Tone.alertInk : Tone.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 7) {
                    switch p.stage {
                    case .quitting: ProgressView().controlSize(.small)
                    case .notChanged: cancel("Close", quiet)
                    case .asking, .stillOpen:
                        cancel(p.stage == .asking ? "Cancel" : "Leave it open", quiet)
                        if p.stage == .asking, !p.forceOnly { Button("Quit") { act(false) }.buttonStyle(PillStyle(kind: .primary)).keyboardShortcut(.defaultAction) }
                        Button("Force quit") { act(true) }.buttonStyle(quiet)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(onAlert ? 0 : 11)
            .background { if !onAlert { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Tone.control) } }
        }
    }
    private var quiet: PillStyle { PillStyle(kind: onAlert ? .onAlert : .quiet) }
    private func cancel(_ title: String, _ style: PillStyle) -> some View {
        Button(title) { withAnimation(Motion.morph(reduceMotion)) { model.cancelQuit() } }.buttonStyle(style)
    }
    private func act(_ force: Bool) { Task { await model.confirmQuit(force: force) } }
    private func title(_ p: MenuModel.PendingQuit) -> String {
        switch p.stage {
        case .asking: p.forceOnly ? "Force quit \(p.process.name)?" : "Quit \(p.process.name)?"
        case .quitting: "Quitting \(p.process.name)"
        case .stillOpen: "\(p.process.name) is still open"
        case .notChanged: "Nothing was changed"
        }
    }
    private func message(_ p: MenuModel.PendingQuit) -> String {
        switch p.stage {
        case .asking: p.forceOnly ? "Force quit \(p.process.name)? Unsaved changes will be lost." : "It can ask you to save first. Force quit loses unsaved changes."
        case .quitting: "This can take a few seconds."
        case .stillOpen: "It may be waiting for you to save a document. Force quit loses unsaved changes."
        case .notChanged(let why): why
        }
    }
}
