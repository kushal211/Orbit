import AppKit
import OrbitCore
import SwiftUI

struct SettingsView: View {
    let model: MenuModel
    let back: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = model.preferences
        VStack(spacing: Metrics.gap) {
            DetailHeader(title: "Menu bar settings", back: back)
            Card(title: "Beside the icon") {
                Choice(options: values.map { ($0, $0 == .none ? "None" : $0.title) }, selection: p.barValue, label: "Value beside the icon") { v in model.update { $0.barValue = v } }
            }
            Card(title: "Update while open", trailing: "Less often while closed") {
                Choice(options: MenuPreferences.refreshChoices.map { ($0, $0 == 1 ? "Every second" : "Every \(Int($0)) s") }, selection: p.refreshInterval, label: "Update interval") { v in model.update { $0.refreshInterval = v } }
            }
            Card(title: "Tiles") {
                let tiles = p.tileOrder.filter { $0 != .battery || model.snapshot?.battery != nil }
                VStack(spacing: 0) { ForEach(Array(tiles.enumerated()), id: \.element) { i, kind in tileRow(kind, i, tiles) } }.padding(.vertical, -3)
            }
            Card(title: "Alerts") {
                VStack(spacing: 0) {
                    ForEach(AlertType.allCases) { type in
                        row(type.title, symbol: type.symbol, isOn: Binding(get: { !p.disabledAlerts.contains(type) }, set: { on in
                            model.update { if on { $0.disabledAlerts.remove(type) } else { $0.disabledAlerts.insert(type) } }
                        }))
                    }
                    Rectangle().fill(Tone.line).frame(height: 0.75).padding(.vertical, 4)
                    row("Send notifications", symbol: "bell", isOn: Binding(get: { p.notifications }, set: { on in model.update { $0.notifications = on } }))
                }
                .padding(.vertical, -3)
                if p.notifications, model.notificationState == .denied {
                    HStack(spacing: 8) {
                        Text("macOS is blocking notifications from Orbit.").font(.system(size: 12)).foregroundStyle(Tone.dim).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Open settings") { model.closePanel(); NSWorkspace.shared.open(SystemNotifier.settingsURL) }.buttonStyle(PillStyle()).fixedSize()
                    }
                }
            }
            if !model.activeIgnores.isEmpty {
                Card(title: "Ignored alerts") {
                    VStack(spacing: 0) {
                        ForEach(model.activeIgnores) { entry in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.title).font(.system(size: 13)).lineLimit(1)
                                    Text(entry.until.map { "Until " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "Always").font(.system(size: 11)).foregroundStyle(Tone.dim)
                                }
                                Spacer(minLength: 6)
                                Button("Show again") { withAnimation(Motion.morph(reduceMotion)) { model.stopIgnoring(entry.key) } }.buttonStyle(PillStyle()).fixedSize()
                            }
                            .frame(height: 40)
                        }
                    }
                }
            }
            if let quit = model.quitMenuApp { Button("Quit menu bar app", action: quit).buttonStyle(PillStyle(fills: true)) }
        }
    }

    private var values: [MenuBarValue] { MenuBarValue.allCases.filter { $0 != .battery || model.snapshot?.battery != nil } }

    private func tileRow(_ kind: TileKind, _ i: Int, _ tiles: [TileKind]) -> some View {
        HStack(spacing: 2) {
            row(kind.title, symbol: kind.symbol, isOn: Binding(get: { !model.preferences.hiddenTiles.contains(kind) }, set: { on in
                model.update { if on { $0.hiddenTiles.remove(kind) } else { $0.hiddenTiles.insert(kind) } }
            })) {
                move("chevron.up", "Move \(kind.title) up", i > 0) { swap(kind, with: tiles[i - 1]) }
                move("chevron.down", "Move \(kind.title) down", i < tiles.count - 1) { swap(kind, with: tiles[i + 1]) }
            }
        }
    }
    /// Swaps with the neighbor that is visible in the list, skipping tiles this Mac cannot show.
    private func swap(_ kind: TileKind, with other: TileKind) {
        withAnimation(Motion.morph(reduceMotion)) {
            model.update { p in
                guard let a = p.tileOrder.firstIndex(of: kind), let b = p.tileOrder.firstIndex(of: other) else { return }
                p.moveTile(kind, by: b - a)
            }
        }
    }
    private func move(_ symbol: String, _ label: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(IconStyle(size: 22, showsGround: false))
            .disabled(!enabled).opacity(enabled ? 1 : 0.35).help(label).accessibilityLabel(label)
    }
    private func row(_ title: String, symbol: String, isOn: Binding<Bool>, @ViewBuilder extra: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Tone.dim).frame(width: 22, alignment: .leading).accessibilityHidden(true)
            Text(title).font(.system(size: 13)).accessibilityHidden(true)
            Spacer(minLength: 6)
            extra()
            Toggle(title, isOn: isOn).toggleStyle(PanelSwitch()).padding(.leading, 6)
        }
        .frame(height: 29)
    }
}
