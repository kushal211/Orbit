import SwiftUI
import UniformTypeIdentifiers
import OrbitCore

/// Shown in the app's Settings scene, in the same material as the main window.
public struct SettingsView: View {
    public enum Page: String, CaseIterable, Sendable {
        case general, protection, menuBar, alerts, ignored
        var title: String { switch self { case .general: "General"; case .protection: "Protection"; case .menuBar: "Menu bar"; case .alerts: "Alerts"; case .ignored: "Ignored" } }
    }
    let model: OrbitAppModel
    private let start: Page
    public init(model: OrbitAppModel, page: Page = .general) { self.model = model; start = page }
    public var body: some View {
        SettingsContent(model: model, page: start).frame(width: 560, height: 670).preferredColorScheme(model.settings.appearance.scheme)
    }
}

private struct SettingsContent: View {
    let model: OrbitAppModel
    @Bindable private var settings: OrbitSettings
    @State private var page: SettingsView.Page
    @State private var loginOn: Bool
    @State private var loginError: String?
    @State private var isPicking = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    init(model: OrbitAppModel, page: SettingsView.Page) {
        self.model = model; settings = model.settings; _page = State(initialValue: page); _loginOn = State(initialValue: model.loginItem?.isEnabled ?? false)
    }

    var body: some View {
        let p = OrbitPalette(.smartCare, dark: scheme == .dark)
        VStack(spacing: 0) {
            Segments(options: SettingsView.Page.allCases.map { ($0, $0.title) }, selection: $page).frame(maxWidth: .infinity).frame(height: 52)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch page { case .general: general(p); case .protection: protection(p); case .menuBar: menuBar(p); case .alerts: alerts(p); case .ignored: ignored(p) }
                }
                .padding(.horizontal, 26).padding(.top, 8).padding(.bottom, 26)
            }
            .scrollBounceBehavior(.basedOnSize).id(page)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Only the color reaches under the title bar. The tabs have to stay below it.
        .background(Ground(palette: p).ignoresSafeArea())
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background(SettingsWindow())
        .environment(\.palette, p)
        .tint(OrbitColor.segments[3].color)
        .toggleStyle(OrbitSwitch())
        .transaction { if reduceMotion { $0.animation = nil } }
        .onAppear { model.refreshAccess(); model.deepScan?.refresh() }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { r in for u in (try? r.get()) ?? [] { model.ignore(u) } }
    }

    // MARK: Pages

    @ViewBuilder private func general(_ p: OrbitPalette) -> some View {
        SettingsGroup(title: "Appearance") {
            HStack(spacing: 12) { ForEach(AppearanceChoice.allCases) { c in LookCard(choice: c, isOn: settings.appearance == c) { settings.appearance = c } } }.padding(14)
        }
        SettingsGroup(title: "Access", note: model.hasFullDiskAccess ? "Scans can read every folder you own." : "Without it, scans skip Mail, Safari and app containers.") {
            SettingsRow(title: "Full Disk Access", symbol: "lock") {
                if model.hasFullDiskAccess {
                    HStack(spacing: 6) { Image(systemName: "checkmark.circle.fill"); Text("On") }.font(.system(size: 13, weight: .semibold)).foregroundStyle(p.status(OrbitColor.good)).accessibilityElement(children: .combine)
                } else { Button("Turn on") { model.openAccessSettings() }.buttonStyle(GhostButtonStyle(compact: true)) }
            }
        }
        SettingsGroup(title: "About") {
            SettingsRow(title: "Orbit", detail: AppVersion.full() + (model.updates?.status.map { ". " + $0 } ?? ""), symbol: "info.circle") {
                if let u = model.updates {
                    // The window with the new version belongs to the main window.
                    Button(u.phase == .checking ? "Checking" : u.found != nil ? "Show update" : "Check for updates") { Task { await u.checkNow(); if u.isShowing { openWindow(id: "main") } } }
                        .buttonStyle(GhostButtonStyle(compact: true)).disabled(u.phase == .checking)
                }
            }
            if model.updates != nil {
                SettingsRow(title: "Check for updates once a day", detail: "Asks GitHub for the newest version. Nothing is installed without a click.", symbol: "arrow.triangle.2.circlepath") { Toggle("Check for updates once a day", isOn: $settings.checksForUpdates) }
            }
            SettingsRow(title: "Source code on GitHub", symbol: "chevron.left.forwardslash.chevron.right") {
                Button("kushal211/Orbit") { model.visit(URL(string: "https://github.com/kushal211/Orbit")!) }.buttonStyle(GhostButtonStyle(compact: true)).help("Opens the project page in your browser")
            }
            SettingsRow(title: "MIT License", detail: "Copyright (c) 2026 Kushal Panchal", symbol: "doc.text") {
                Button("Read license") { model.visit(URL(string: "https://github.com/kushal211/Orbit/blob/main/LICENSE")!) }.buttonStyle(GhostButtonStyle(compact: true)).help("Opens the full text in your browser")
            }
            SettingsRow(title: "Designed and developed by Kushal Panchal", symbol: "person") {
                Button("kushalpanchal.in") { model.visit(URL(string: "https://kushalpanchal.in")!) }.buttonStyle(GhostButtonStyle(compact: true)).help("Opens the website in your browser")
            }
        }
    }

    @ViewBuilder private func protection(_ p: OrbitPalette) -> some View {
        if let d = model.deepScan { DeepSettings(app: model, deep: d) } else { Text("Deep scan is not part of this build.").foregroundStyle(p.dim.color) }
    }

    @ViewBuilder private func menuBar(_ p: OrbitPalette) -> some View {
        SettingsGroup {
            if let item = model.loginItem {
                SettingsRow(title: "Open the menu bar app at login", detail: loginError ?? item.statusNote, symbol: "power") {
                    Toggle("Open the menu bar app at login", isOn: Binding(get: { loginOn }, set: { on in
                        do { try item.setEnabled(on); loginError = nil; settings.launchMenuAtLogin = on } catch { loginError = error.localizedDescription }
                        loginOn = item.isEnabled
                    }))
                }
                SettingsLine()
            }
            SettingsRow(title: "Show next to the icon", symbol: "menubar.rectangle") {
                PillMenu(title: settings.menuBarValue.title, symbol: nil, label: "Show next to the icon") {
                    Picker("Show next to the icon", selection: $settings.menuBarValue) { ForEach(MenuBarValue.allCases) { Text($0.title).tag($0) } }.pickerStyle(.inline).labelsHidden()
                }
            }
        }
        SettingsGroup(title: "Tiles in the panel", note: "Change their order in the menu bar panel's own settings.") {
            ForEach(MenuTile.allCases) { t in
                if t != MenuTile.allCases.first { SettingsLine() }
                SettingsRow(title: t.title, symbol: t.symbol) {
                    Toggle(t.title, isOn: Binding(get: { !settings.hiddenTiles.contains(t) }, set: { if $0 { settings.hiddenTiles.remove(t) } else { settings.hiddenTiles.insert(t) } }))
                }
            }
        }
    }

    @ViewBuilder private func alerts(_ p: OrbitPalette) -> some View {
        SettingsGroup(title: "Tell me when") {
            ForEach(AlertKind.allCases) { k in
                if k != AlertKind.allCases.first { SettingsLine() }
                SettingsRow(title: k.title, detail: k.detail, symbol: k.symbol) {
                    Toggle(k.title, isOn: Binding(get: { !settings.disabledAlerts.contains(k) }, set: { if $0 { settings.disabledAlerts.remove(k) } else { settings.disabledAlerts.insert(k) } }))
                }
            }
        }
        SettingsGroup(note: "Alerts always appear in the menu bar panel.") {
            SettingsRow(title: "Also show a macOS notification", symbol: "bell") { Toggle("Also show a macOS notification", isOn: $settings.notifications) }
        }
    }

    @ViewBuilder private func ignored(_ p: OrbitPalette) -> some View {
        SettingsGroup(title: "Locations Orbit leaves alone", note: "Orbit never removes these, anything inside them, or a folder that contains them. A location you take off the list can be selected again after the next scan.") {
            if settings.ignoredPaths.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "eye.slash").font(.system(size: 22, weight: .medium)).foregroundStyle(p.dim.color).accessibilityHidden(true)
                    Text("No ignored locations").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.ink.color)
                    Text("Add one here, or right-click a path in any list.").font(OrbitFont.caption).foregroundStyle(p.dim.color)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 26)
            }
            ForEach(settings.ignoredPaths, id: \.self) { path in
                if path != settings.ignoredPaths.first { SettingsLine() }
                HStack(spacing: 10) {
                    Image(systemName: "folder").font(.system(size: 13, weight: .medium)).foregroundStyle(p.dim.color).frame(width: 22).accessibilityHidden(true)
                    Text(PathText.breakable(path)).font(.system(size: 13)).foregroundStyle(p.ink.color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    SymbolButton(symbol: "minus.circle", label: "Stop ignoring \(path)") { withAnimation(OrbitMotion.quick) { settings.ignoredPaths.removeAll { $0 == path } } }
                }
                .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
            }
        }
        Button("Add folder or file") { isPicking = true }.buttonStyle(GhostButtonStyle())
    }
}

private struct DeepSettings: View {
    let app: OrbitAppModel, deep: DeepScanModel
    @Environment(\.palette) private var p

    var body: some View {
        SettingsGroup(title: "Deep scan script", note: deep.scriptProblem ?? "Orbit runs only the exact version you approved. If the file changes, it asks you again. A clean runs as administrator and deletes permanently.") {
            SettingsRow(title: name, detail: detail, symbol: "terminal") {
                HStack(spacing: 6) {
                    switch deep.script {
                    case .none(let s?): Button("Use") { deep.choose(s) }.buttonStyle(GhostButtonStyle(compact: true))
                    case .changed(let u):
                        Button("Show") { app.reveal(u) }.buttonStyle(GhostButtonStyle(compact: true)).help("Show in Finder")
                        Button("Approve") { deep.choose(u) }.buttonStyle(PrimaryButtonStyle(.compact))
                    default: EmptyView()
                    }
                    PickButton(title: "Choose", types: [.item]) { deep.choose($0) }
                    if case .none = deep.script {} else { SymbolButton(symbol: "minus.circle", label: "Remove the script from Orbit") { deep.forget() } }
                }
                .disabled(deep.isRunning)
            }
            SettingsLine()
            SettingsRow(title: "Scan folder", detail: deep.scope?.path ?? "Home folder", symbol: "folder") {
                HStack(spacing: 6) {
                    PickButton(title: "Choose", types: [.folder]) { deep.setScope($0) }
                    if deep.scope != nil { SymbolButton(symbol: "arrow.uturn.backward", label: "Use the home folder") { deep.setScope(nil) } }
                }
                .disabled(deep.isRunning)
            }
        }
        SettingsGroup(title: "Schedule", note: "The menu bar app has to be open. Scheduled scans only read, never ask for a password and skip checks that need one. If your Mac is asleep at that time, the scan runs after it wakes.") {
            SettingsRow(title: "Scan", symbol: "calendar") {
                menu(deep.schedule.frequency.title, "How often", DeepSchedule.Frequency.allCases, \.frequency) { $0.title }
            }
            if deep.schedule.frequency == .weekly { SettingsLine(); SettingsRow(title: "Day", symbol: "calendar.day.timeline.left") { menu(Self.weekdays[deep.schedule.weekday], "Day of the week", Array(0..<7), \.weekday) { Self.weekdays[$0] } } }
            if deep.schedule.frequency == .monthly { SettingsLine(); SettingsRow(title: "Day of the month", symbol: "calendar.day.timeline.left") { menu("\(deep.schedule.day)", "Day of the month", Array(1...28), \.day) { "\($0)" } } }
            if deep.schedule.frequency == .hourly { SettingsLine(); SettingsRow(title: "Minutes past the hour", symbol: "clock") { menu("\(deep.schedule.minute)", "Minutes past the hour", Array(Set(stride(from: 0, to: 60, by: 5)).union([deep.schedule.minute])).sorted(), \.minute) { "\($0)" } } }
            else if deep.schedule.frequency != .off { SettingsLine(); SettingsRow(title: "Time", symbol: "clock") { DatePicker("Time", selection: time, displayedComponents: .hourAndMinute).labelsHidden().datePickerStyle(.stepperField) } }
        }
    }

    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private var name: String { switch deep.script { case .none(let s): s == nil ? "No script chosen" : "Script found"; case .missing(let u), .changed(let u), .ready(let u, _): u.lastPathComponent } }
    private var detail: String {
        switch deep.script {
        case .none(let s): s?.path ?? "Choose the malware script Orbit should run."
        case .missing(let u): "Not found in \(u.deletingLastPathComponent().path)"
        case .changed: "Changed since you approved it. Look at it before you approve it again."
        case .ready(let u, let d): "\(u.deletingLastPathComponent().path)\nApproved \(d.formatted(date: .abbreviated, time: .omitted))"
        }
    }
    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: deep.schedule.hour, minute: deep.schedule.minute, second: 0, of: Date()) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); var s = deep.schedule; s.hour = c.hour ?? 0; s.minute = c.minute ?? 0; deep.setSchedule(s) })
    }
    private func menu<T: Hashable>(_ title: String, _ label: String, _ options: [T], _ key: WritableKeyPath<DeepSchedule, T>, _ text: @escaping (T) -> String) -> some View {
        PillMenu(title: title, symbol: nil, label: label) {
            Picker(label, selection: Binding(get: { deep.schedule[keyPath: key] }, set: { var s = deep.schedule; s[keyPath: key] = $0; deep.setSchedule(s) })) { ForEach(options, id: \.self) { Text(text($0)).tag($0) } }.pickerStyle(.inline).labelsHidden()
        }
    }
}
extension DeepSchedule.Frequency {
    var title: String { switch self { case .off: "Off"; case .hourly: "Every hour"; case .daily: "Every day"; case .weekly: "Every week"; case .monthly: "Every month" } }
}

extension AlertKind {
    var symbol: String {
        switch self {
        case .lowDisk: "internaldrive"; case .highMemory: "memorychip"; case .appNotResponding: "exclamationmark.triangle"
        case .lowDeviceBattery: "battery.25percent"; case .appMovedToTrash: "trash"
        }
    }
}

private struct SettingsGroup<Content: View>: View {
    var title: String?, note: String?
    @ViewBuilder var content: Content
    @Environment(\.palette) private var p
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(p.dim.color).padding(.leading, 4).accessibilityAddTraits(.isHeader) }
            VStack(spacing: 0) { content }.frame(maxWidth: .infinity).panel(p, radius: 15)
            if let note { Text(note).font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true).padding(.leading, 4) }
        }
    }
}

private struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    let symbol: String
    @ViewBuilder var control: Control
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(p.dim.color).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(p.ink.color)
                if let detail { Text(detail).font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 10)
            control
        }
        .padding(.leading, 14).padding(.trailing, 14).padding(.vertical, 7).frame(minHeight: 44)
    }
}
private struct SettingsLine: View {
    @Environment(\.palette) private var p
    var body: some View { Rectangle().fill(p.line).frame(height: 1).padding(.leading, 46) }
}

/// A small window in the look it stands for.
private struct LookCard: View {
    let choice: AppearanceChoice, isOn: Bool
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    if choice != .light { mini(OrbitPalette(.smartCare, dark: true)) }
                    if choice != .dark {
                        mini(OrbitPalette(.smartCare, dark: false)).mask(alignment: .leading) { GeometryReader { g in Rectangle().frame(width: choice == .system ? g.size.width / 2 : g.size.width) } }
                    }
                }
                .frame(height: 88).clipShape(shape)
                .overlay(shape.strokeBorder(isOn ? p.accent.color : p.line, lineWidth: isOn ? 2.5 : 1))
                HStack(spacing: 5) {
                    if isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(p.accent.color) }
                    Text(choice.title).font(.system(size: 12.5, weight: isOn ? .semibold : .medium)).foregroundStyle(isOn || hover ? p.ink.color : p.dim.color)
                }
            }
            .frame(maxWidth: .infinity).contentShape([.interaction, .focusEffect], shape)
        }
        .buttonStyle(PressStyle()).onHover { hover = $0 }.accessibilityLabel(choice.title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
    private func mini(_ m: OrbitPalette) -> some View {
        ZStack {
            LinearGradient(colors: [m.groundTop.color, m.groundBottom.color], startPoint: .top, endPoint: .bottom)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) { ForEach(0..<4, id: \.self) { i in Capsule().fill(m.dim.color.opacity(i == 0 ? 0.9 : 0.4)).frame(width: 20, height: 3.5) } }.frame(width: 38).frame(maxHeight: .infinity).background(m.sidebar.color)
                OrbitMiniRing(segments: [5, 3, 2, 2].enumerated().map { RingSegment(id: "\($0)", value: $1, color: OrbitColor.segment($0), label: "") }, thickness: 7).frame(width: 52, height: 52).frame(maxWidth: .infinity)
            }
        }
        .environment(\.palette, m)
    }
}

/// Lets the ground reach under the title bar of the Settings window.
private struct SettingsWindow: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            guard let w = window else { return }
            w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.styleMask.insert(.fullSizeContentView); w.isMovableByWindowBackground = true
        }
    }
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ v: NSView, context: Context) {}
}

extension AppearanceChoice {
    public var scheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
}
