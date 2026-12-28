import OrbitCore
import SwiftUI

struct DetailHeader: View {
    let title: String
    var section: (String, () -> Void)?
    let back: () -> Void
    var body: some View {
        ZStack {
            Text(title).font(.rounded(15, .bold)).accessibilityAddTraits(.isHeader)
            HStack {
                Button(action: back) { Image(systemName: "chevron.left") }.buttonStyle(IconStyle()).help("Back").accessibilityLabel("Back")
                Spacer()
                if let section {
                    Button(action: section.1) { Image(systemName: "arrow.up.forward") }.buttonStyle(IconStyle()).help(section.0).accessibilityLabel(section.0)
                }
            }
        }
        .padding(.bottom, 2)
    }
}

struct DetailView: View {
    let model: MenuModel, kind: TileKind
    let back: () -> Void
    var body: some View {
        VStack(spacing: Metrics.gap) {
            DetailHeader(title: kind.title, section: kind.section.map { s in ("Open in Orbit", { if kind == .deepScan { model.open(s, group: "deep") } else { model.open(s) } }) }, back: back)
            switch kind {
            case .protection: ProtectionDetail(model: model)
            case .deepScan: DeepScanDetail(model: model)
            case .updates: UpdatesDetail(model: model)
            default:
                if let s = model.snapshot { live(s) } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 160).accessibilityLabel("Reading")
                }
            }
        }
    }
    @ViewBuilder private func live(_ s: SystemSnapshot) -> some View {
        switch kind {
        case .storage: StorageDetail(model: model, s: s)
        case .memory: MemoryDetail(model: model, s: s)
        case .battery: BatteryDetail(s: s)
        case .cpu: CPUDetail(model: model, s: s)
        case .network: NetworkDetail(model: model, s: s)
        case .devices: DevicesDetail(model: model, s: s)
        case .protection, .deepScan, .updates: EmptyView()
        }
    }
}

// MARK: Pieces

/// The main reading of a detail view.
private struct Headline: View {
    let value: String, caption: String
    var gauge: Double?
    let color: Color
    var symbol: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 14) {
            if let symbol {
                if let gauge {
                    Ring(value: gauge, color: color, lineWidth: 6.5) { Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(color) }.frame(width: 56, height: 56)
                } else { SymbolChip(symbol: symbol, color: color, size: 48) }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(value).font(.rounded(27, .bold)).monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(Motion.value(reduceMotion), value: value)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(caption).font(.system(size: 13)).monospacedDigit().foregroundStyle(Tone.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct Fact: View {
    let label: String, value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.rounded(16, .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.system(size: 11)).foregroundStyle(Tone.dim).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct Rows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                if i > 0 { Rectangle().fill(Tone.line).frame(height: 0.75).padding(.leading, 36) }
                row(item)
            }
        }
        .padding(.vertical, -4)
    }
}

private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Tone.dim).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.vertical, 4)
    }
}

private struct TopApps: View {
    let model: MenuModel, title: String, processes: [ProcessUsage]
    let value: (ProcessUsage) -> String
    var body: some View {
        Card(title: title) {
            if let p = model.pendingQuit, !p.forceOnly { QuitPrompt(model: model) }
            if processes.isEmpty { Text("Nothing to show yet").font(.system(size: 13)).foregroundStyle(Tone.dim) }
            Rows(items: Array(processes.prefix(5))) { p in ProcessRow(model: model, process: p, value: value(p)) }
        }
    }
}

private struct ProcessRow: View {
    let model: MenuModel, process: ProcessUsage, value: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 10) {
            AppIcon(path: process.bundleURL?.path)
            Text(process.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            Text(value).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(Tone.dim)
            Button(action: ask) { Image(systemName: "xmark") }
                .buttonStyle(IconStyle(size: 22, showsGround: false))
                .help("Quit \(process.name)").accessibilityLabel("Quit \(process.name)")
                .opacity(process.canQuit ? 1 : 0).disabled(!process.canQuit).accessibilityHidden(!process.canQuit)
        }
        .frame(height: 35)
    }
    private func ask() { withAnimation(Motion.morph(reduceMotion)) { model.askToQuit(process) } }
}

private struct EjectButton: View {
    let model: MenuModel, url: URL, name: String
    var body: some View {
        if model.ejecting.contains(url) { ProgressView().controlSize(.small).frame(width: 28, height: 28).accessibilityLabel("Ejecting \(name)") } else {
            Button { Task { await model.eject(url, name: name) } } label: { Image(systemName: "eject.fill") }
                .buttonStyle(IconStyle(size: 28)).help("Eject \(name)").accessibilityLabel("Eject \(name)")
        }
    }
}

// MARK: Details

private struct ProtectionDetail: View {
    let model: MenuModel
    var body: some View {
        let s = model.status, found = s.deep?.verdict == .problems
        if let d = s.deep, found {
            Headline(value: d.problems > 0 ? MenuFormat.count(d.problems, "problem", "problems") : "Problems found",
                     caption: "Deep scan " + lowerDay(MenuFormat.dayAndTime(d.date, now: model.currentDate)), color: Tone.coral, symbol: "exclamationmark.shield.fill")
            Note("Your malware script found this. Look at the details in Orbit before you clean.")
        } else if let date = s.protectionDate, let n = s.protectionFindings {
            Headline(value: n == 0 ? "No known threats" : "\(n) to review",
                     caption: "Last checked " + lowerDay(MenuFormat.dayAndTime(date, now: model.currentDate)),
                     color: n == 0 ? Tone.mint : Tone.coral, symbol: n == 0 ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
            Note(n == 0 ? "The last check looked at startup items, browser extensions and downloads. It can only find what its rules know."
                 : "Orbit removes nothing until you have looked at each item.")
        } else {
            Headline(value: "Not checked yet", caption: "Orbit can look at startup items, browser extensions and downloads.", color: Tone.yellow, symbol: "shield")
        }
        if let d = s.deep, !found { Note("Deep scan \(lowerDay(MenuFormat.dayAndTime(d.date, now: model.currentDate))): \(d.summary).") }
        Button(found || (s.protectionFindings ?? 0) > 0 ? "Review in Orbit" : "Check in Orbit") { if found { model.open(.protection, group: "deep") } else { model.open(.protection) } }.buttonStyle(PillStyle(kind: .primary, fills: true))
    }
}

private struct DeepScanDetail: View {
    let model: MenuModel
    private var symbol: String { TileKind.deepScan.symbol }
    var body: some View {
        if let deep = model.deepScan, deep.isActive { running(deep) } else { last }
    }

    @ViewBuilder private func running(_ deep: MenuDeepScan) -> some View {
        switch deep.phase {
        case .running(let p):
            Headline(value: "\(Int(p.fraction * 100))%", caption: p.step, gauge: p.fraction, color: Tone.violet, symbol: symbol)
            Note("You can close this panel. The scan goes on, and Orbit tells you when it ends.")
        case .stopping: Headline(value: "Stopping", caption: "Ends in a moment", color: Tone.violet, symbol: symbol)
        case .idle, .password: Headline(value: "Waiting", caption: "Nothing starts before you enter your password.", color: Tone.violet, symbol: symbol)
        }
        Button("Stop") { deep.stop() }.buttonStyle(PillStyle(fills: true)).disabled(deep.phase == .stopping)
    }

    @ViewBuilder private var last: some View {
        let c = model.content(.deepScan), ready = model.deepScan?.isReady == true
        if let d = model.status.deep {
            Headline(value: c.value, caption: "Last scan " + lowerDay(MenuFormat.dayAndTime(d.date, now: model.currentDate)),
                     color: c.mood == .attention ? Tone.coral : c.mood == .good ? Tone.mint : Tone.yellow,
                     symbol: c.mood == .attention ? "exclamationmark.shield.fill" : c.mood == .good ? "checkmark.shield.fill" : symbol)
            Note(d.summary.prefix(1).uppercased() + d.summary.dropFirst() + ".")
        } else {
            Headline(value: "Not scanned yet", caption: "Runs your own malware script and shows what it finds.", color: Tone.yellow, symbol: symbol)
        }
        if let why = model.deepScan?.problem {
            Card(title: "The scan did not start") { Text(why).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
        }
        if ready {
            Button("Scan as administrator") { model.scanAsAdministrator() }.buttonStyle(PillStyle(kind: .primary, fills: true))
            Button("Show in Orbit") { model.open(.protection, group: "deep") }.buttonStyle(PillStyle(fills: true))
            Note("macOS asks for your password. The scan only reads and can take from minutes to over an hour.")
        } else {
            Button("Set up in Orbit") { model.open(.protection, group: "deep") }.buttonStyle(PillStyle(kind: .primary, fills: true))
            Note("Orbit needs a script that you have approved. If the script changed, approve it again.")
        }
    }
}
private func lowerDay(_ s: String) -> String { s.hasPrefix("Today") ? "today" + s.dropFirst(5) : s.hasPrefix("Yesterday") ? "yesterday" + s.dropFirst(9) : s }

private struct StorageDetail: View {
    let model: MenuModel, s: SystemSnapshot
    var body: some View {
        if let v = s.startupVolume {
            Headline(value: ByteText.string(v.freeBytes) + " free", caption: "\(ByteText.string(v.totalBytes - v.freeBytes)) used of \(ByteText.string(v.totalBytes))",
                     gauge: v.usedFraction, color: v.usedFraction > 0.9 ? Tone.coral : Tone.sky, symbol: "internaldrive")
        }
        if let bytes = model.status.cleanupBytes, let date = model.status.cleanupDate {
            Card {
                HStack(spacing: 10) {
                    SymbolChip(symbol: "sparkles", color: Tone.yellow)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(bytes > 0 ? "\(ByteText.string(bytes)) found to clean" : "Nothing to clean").font(.system(size: 13, weight: .semibold))
                        Text("Scanned " + lowerDay(MenuFormat.day(date, now: model.currentDate))).font(.system(size: 12)).foregroundStyle(Tone.dim)
                    }
                    Spacer()
                    if bytes > 0 { Button("Review") { model.open(.cleanup) }.buttonStyle(PillStyle(kind: .primary)) }
                }
            }
        }
        let others = s.volumes.filter { $0.id != s.startupVolume?.id }
        if !others.isEmpty {
            Card(title: "Other disks") {
                Rows(items: others) { v in
                    HStack(spacing: 10) {
                        AppIcon(path: v.url.path, fallback: "externaldrive")
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(v.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 6)
                                Text("\(ByteText.string(v.freeBytes)) free").font(.system(size: 12)).monospacedDigit().foregroundStyle(Tone.dim)
                            }
                            Bar(value: v.usedFraction, color: v.usedFraction > 0.9 ? Tone.coral : Tone.sky, height: 5)
                        }
                        if v.isEjectable { EjectButton(model: model, url: v.url, name: v.name) }
                    }
                    .frame(height: 46)
                }
            }
        }
        if let m = model.ejectMessage { Note(m) }
        HStack(spacing: Metrics.gap) {
            if (model.status.cleanupBytes ?? 0) == 0 { Button("Scan for junk") { model.open(.cleanup) }.buttonStyle(PillStyle(kind: .primary, fills: true)) }
            Button("See what takes space") { model.open(.spaceLens) }.buttonStyle(PillStyle(fills: true))
        }
    }
}

private struct MemoryDetail: View {
    let model: MenuModel, s: SystemSnapshot
    var body: some View {
        Headline(value: MenuFormat.memoryPair(used: s.memoryUsed, total: s.memoryTotal), caption: "Memory pressure is \(s.memoryPressure.word)",
                 gauge: s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) : nil, color: s.memoryPressure == .normal ? Tone.yellow : Tone.coral, symbol: "memorychip")
        Card(title: "In use", trailing: "Swap \(MenuFormat.memory(s.swapUsed))") {
            HistoryChart(samples: model.history.samples, series: [Series(name: "Memory", color: Tone.yellow, value: \.memory)], ceiling: 100, format: MenuFormat.percent)
        }
        TopApps(model: model, title: "Using the most memory", processes: s.topMemory) { MenuFormat.memory($0.memoryBytes) }
        Note(s.memoryPressure == .normal ? "macOS keeps memory full on purpose and frees it when an app needs it." : "Quitting an app you are not using frees its memory right away.")
        Note("Figures for system processes are approximate.")
    }
}

private struct CPUDetail: View {
    let model: MenuModel, s: SystemSnapshot
    var body: some View {
        Headline(value: MenuFormat.percent(s.cpuPercent), caption: s.cpuPerCore.isEmpty ? "In use now" : "In use now across \(s.cpuPerCore.count) cores",
                 gauge: s.cpuPercent / 100, color: Tone.coral, symbol: "cpu")
        Card(title: "Total use") {
            HistoryChart(samples: model.history.samples, series: [Series(name: "CPU", color: Tone.coral, value: \.cpu)], ceiling: 100, format: MenuFormat.percent)
        }
        if !s.cpuPerCore.isEmpty { Card(title: "Each core") { CoreBars(values: s.cpuPerCore) } }
        TopApps(model: model, title: "Using the most CPU", processes: s.topCPU) { MenuFormat.processPercent($0.cpuPercent) }
        Note("Apps can pass 100% because each core counts as 100%.")
    }
}

private struct CoreBars: View {
    let values: [Double]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(alignment: .bottom, spacing: values.count > 16 ? 3 : 6) {
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                VStack(spacing: 4) {
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Tone.track)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(LinearGradient(colors: [Tone.coral, Tone.coral.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                                    .frame(height: max(2, g.size.height * min(max(v / 100, 0), 1)))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .frame(height: 44)
                    if values.count <= 16 { Text("\(i + 1)").font(.system(size: 10)).monospacedDigit().foregroundStyle(Tone.dim) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Core \(i + 1)").accessibilityValue(MenuFormat.percent(v))
            }
        }
        .animation(Motion.value(reduceMotion), value: values)
    }
}

private struct BatteryDetail: View {
    let s: SystemSnapshot
    var body: some View {
        if let b = s.battery {
            Headline(value: "\(b.percent)%", caption: b.stateText, gauge: Double(b.percent) / 100,
                     color: b.percent <= 20 && !b.isPluggedIn ? Tone.coral : Tone.violet, symbol: b.isPluggedIn ? "bolt.fill" : "battery.75percent")
            if b.healthPercent != nil || b.cycles != nil || b.temperatureC != nil {
                Card(title: "Condition") {
                    if let h = b.healthPercent {
                        HStack { Text("Health").font(.system(size: 13)); Spacer(); Text("\(h)%").font(.rounded(14, .semibold)).monospacedDigit() }
                            .accessibilityElement(children: .combine)
                        Bar(value: Double(h) / 100, color: h < 80 ? Tone.coral : Tone.violet)
                        Text(h < 80 ? "It holds clearly less than when it was new. Apple suggests service below 80%." : "How much it can hold compared with when it was new.")
                            .font(.system(size: 12)).foregroundStyle(Tone.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    if b.cycles != nil || b.temperatureC != nil {
                        if b.healthPercent != nil { Rectangle().fill(Tone.line).frame(height: 0.75) }
                        HStack {
                            if let c = b.cycles { Fact(label: "Charge cycles", value: "\(c)") }
                            if let t = b.temperatureC { Fact(label: "Temperature", value: MenuFormat.temperature(t)) }
                        }
                    }
                }
            } else { Note("This Mac does not report battery health.") }
        } else { Note("This Mac has no battery.") }
    }
}

private struct NetworkDetail: View {
    let model: MenuModel, s: SystemSnapshot
    var body: some View {
        Headline(value: MenuFormat.rate(s.downloadRate), caption: "Down now, \(MenuFormat.rate(s.uploadRate)) up" + (s.networkName.map { " on \($0)" } ?? ""), color: Tone.mint, symbol: "wifi")
        Card(title: "Activity") {
            HistoryChart(samples: model.history.samples, series: [Series(name: "Down", color: Tone.mint, value: \.download), Series(name: "Up", color: Tone.violet, value: \.upload)], format: MenuFormat.rate)
        }
        Card(title: "Speed test") { speedTest }
    }
    @ViewBuilder private var speedTest: some View {
        switch model.speedTest {
        case .idle:
            HStack(spacing: 10) {
                Text("Measures your connection by moving real data.").font(.system(size: 13)).foregroundStyle(Tone.dim).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Run test") { model.runSpeedTest() }.buttonStyle(PillStyle(kind: .primary)).fixedSize()
            }
        case .running:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Measuring").font(.system(size: 13))
                Spacer()
                Button("Stop") { model.cancelSpeedTest() }.buttonStyle(PillStyle())
            }
        case .failed(let why):
            HStack(spacing: 10) {
                Text("The test did not finish. \(why)").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Try again") { model.runSpeedTest() }.buttonStyle(PillStyle()).fixedSize()
            }
        case .done(let down, let up, let latency, let date):
            HStack(spacing: 8) {
                Fact(label: "Down", value: MenuFormat.megabits(down))
                if let up { Fact(label: "Up", value: MenuFormat.megabits(up)) }
                if let latency { Fact(label: "Delay", value: "\(Int(latency.rounded())) ms") }
            }
            HStack {
                Text("Measured at \(date.formatted(date: .omitted, time: .shortened))").font(.system(size: 12)).foregroundStyle(Tone.dim)
                Spacer()
                Button("Run again") { model.runSpeedTest() }.buttonStyle(PillStyle())
            }
        }
    }
}

private struct DevicesDetail: View {
    let model: MenuModel, s: SystemSnapshot
    var body: some View {
        if s.devices.isEmpty {
            VStack(spacing: 8) {
                SymbolChip(symbol: "dot.radiowaves.left.and.right", color: Tone.rose, size: 48)
                Text("Nothing connected").font(.rounded(15))
                Text("Bluetooth devices and external drives appear here.").font(.system(size: 12)).foregroundStyle(Tone.dim)
            }
            .frame(maxWidth: .infinity, minHeight: 170)
        } else {
            Card(title: MenuFormat.count(s.devices.count, "device connected", "devices connected")) {
                Rows(items: s.devices) { d in
                    HStack(spacing: 10) {
                        SymbolChip(symbol: d.symbol, color: Tone.rose, size: 28)
                        Text(d.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        if let b = d.batteryPercent {
                            Bar(value: Double(b) / 100, color: b <= 20 ? Tone.coral : Tone.rose, height: 5).frame(width: 48)
                            Text("\(b)%").font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(b <= 20 ? Tone.coral : Tone.dim).frame(width: 40, alignment: .trailing)
                        }
                        if let u = d.volumeURL { EjectButton(model: model, url: u, name: d.name) }
                    }
                    .frame(height: 42)
                }
            }
            if let m = model.ejectMessage { Note(m) }
            if s.devices.contains(where: { $0.batteryPercent == nil && $0.kind != .drive }) { Note("Devices without a percentage do not report their battery.") }
        }
    }
}

private struct UpdatesDetail: View {
    let model: MenuModel
    var body: some View {
        let s = model.status
        if let date = s.updatesDate {
            Headline(value: s.updates.isEmpty ? "Up to date" : MenuFormat.count(s.updates.count, "app to update", "apps to update"),
                     caption: "Checked " + lowerDay(MenuFormat.dayAndTime(date, now: model.currentDate)), color: Tone.mint, symbol: s.updates.isEmpty ? "checkmark" : "arrow.down.app")
            if !s.updates.isEmpty {
                Card {
                    Rows(items: Array(s.updates.prefix(6))) { u in
                        HStack(spacing: 10) {
                            AppIcon(path: u.path)
                            Text(u.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text(u.currentVersion.map { "\($0) to \(u.newVersion)" } ?? u.newVersion).font(.system(size: 12)).monospacedDigit().foregroundStyle(Tone.dim).lineLimit(1)
                        }
                        .frame(height: 35)
                        .accessibilityElement(children: .combine)
                    }
                    if s.updates.count > 6 { Text("\(s.updates.count - 6) more in Orbit").font(.system(size: 12)).foregroundStyle(Tone.dim) }
                }
            }
        } else {
            Headline(value: "Not checked yet", caption: "Orbit can look for newer versions of your apps.", color: Tone.mint, symbol: "arrow.down.app")
        }
        Button(s.updates.isEmpty ? "Check in Orbit" : "Update in Orbit") { model.open(.applications, group: "updates") }.buttonStyle(PillStyle(kind: .primary, fills: true))
    }
}
