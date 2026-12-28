import SwiftUI
import OrbitCore

struct SmartCareScreen: View {
    let app: OrbitAppModel
    @State private var hovered: String?
    @Environment(\.palette) private var p
    private var model: SmartCareModel { app.smartCare }
    private var failures: [ActionFailure] { model.phase == .done ? model.total.failures : [] }

    var body: some View {
        let rows = model.rows, side = model.phase != .idle && !(model.phase == .done && failures.isEmpty) && model.phase != .working
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: SectionID.smartCare.title, subtitle: SectionID.smartCare.subtitle) {
                if model.phase == .results { Button("Scan again") { app.startScan(.smartCare) }.buttonStyle(GhostButtonStyle()).transition(.opacity) }
            }
            if !app.hasFullDiskAccess, model.phase == .idle || model.phase == .results {
                NoticeBar(symbol: "lock", text: "Full Disk Access is off, so some folders are skipped.", action: ("Turn it on", { app.isShowingOnboarding = true }))
            }
            if model.phase == .idle || model.phase == .results { DeepLastBar(app: app) }
            GeometryReader { geo in
                let width = min(geo.size.width, OrbitSize.content)
                let ring = side ? min(width * 0.44, geo.size.height - 50, OrbitSize.ring) : min(geo.size.height - 104, width, OrbitSize.ring)
                HStack(spacing: 34) {
                    VStack(spacing: 20) {
                        OrbitRing(segments: segments(rows), mode: mode, highlighted: $hovered, onSelect: { id in if let r = rows.first(where: { $0.section.rawValue == id }) { app.openFromSmartCare(r) } }) { center }
                            .frame(width: ring, height: ring)
                        below
                    }
                    .frame(width: side ? ring : width)
                    if side {
                        Group { if failures.isEmpty { list(rows) } else { FailureList(title: "\(countText(failures.count, "item")) could not be handled", failures: failures) } }
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 18)), removal: .opacity))
                    }
                }
                .frame(width: width, height: geo.size.height).frame(width: geo.size.width)
            }
        }
        .animation(OrbitMotion.screen, value: model.phase)
    }

    /// Every part counts the same here: gigabytes and threats have no common scale.
    private func segments(_ rows: [SmartCareModel.Row]) -> [RingSegment] {
        switch model.phase {
        case .scanning, .results: rows.enumerated().map { i, r in RingSegment(id: r.section.rawValue, value: 1, color: color(i, r), label: r.title) }
        default: []
        }
    }
    private var mode: RingMode {
        switch model.phase {
        case .idle: .idle
        case .scanning: .scanning(model.fraction)
        case .results: .share
        case .working: .scanning(model.workingProgress?.fraction ?? 0)
        case .done: { $0.trashed.isEmpty && $0.completedTasks.isEmpty && !$0.failures.isEmpty }(model.total) ? .idle : .complete(OrbitColor.good)
        }
    }
    /// A part that was not checked is gray in the ring and in the list.
    private func color(_ i: Int, _ r: SmartCareModel.Row) -> RGB { r.state == .failed || r.state == .waiting ? OrbitColor.rest : OrbitColor.segment(i) }

    @ViewBuilder private var center: some View {
        switch model.phase {
        case .idle: HubMessage(symbol: SectionID.smartCare.symbol, title: "Ready") { Button("Scan") { app.startScan(.smartCare) }.buttonStyle(PrimaryButtonStyle()) }
        case .scanning:
            HubProgress(progress: ScanProgress(fraction: model.fraction, step: model.currentStep?.step ?? "Checking for updates"), showsBytes: false) {
                Button("Stop") { model.cancelScan() }.buttonStyle(GhostButtonStyle(compact: true))
            }
        case .results:
            if model.hasWork {
                let b = model.readyBytes, t = model.readyTasks
                VStack(spacing: 4) {
                    if b > 0 { let x = ByteParts(b); HubNumber(text: x.number, unit: x.unit, value: Double(b), size: 44) } else { HubNumber(text: "\(t)", unit: "", value: Double(t), size: 48) }
                    Text(b > 0 ? "ready to clean" + (t > 0 ? ", \(countText(t, "task"))" : "") : t == 1 ? "task ready" : "tasks ready").font(.system(size: 13)).foregroundStyle(p.dim.color)
                    Button("Review and run") { app.reviewSmartCare() }.buttonStyle(PrimaryButtonStyle()).padding(.top, 10)
                }
            } else { HubMessage(symbol: "checkmark", title: "Nothing to do right now") }
        case .working: HubProgress(progress: model.workingProgress ?? ScanProgress(fraction: 0, step: "Starting"), showsBytes: false) { EmptyView() }
        case .done: HubDone(outcome: model.total) { model.finish() }
        }
    }
    @ViewBuilder private var below: some View {
        switch model.phase {
        case .idle: CoverChips(section: .smartCare)
        case .scanning: PathTicker(path: model.currentStep?.currentPath)
        case .working: PathTicker(path: model.workingProgress?.currentPath)
        case .done: DoneNotes(outcome: model.total, canUndo: model.canUndo) { Task { await model.undo() } }
        case .results: EmptyView()
        }
    }
    private func list(_ rows: [SmartCareModel.Row]) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                GroupRow(title: r.title, detail: r.detail, value: r.value, symbol: r.section.symbol, color: color(i, r), isLit: hovered == r.section.rawValue, isBusy: r.state == .scanning, needsAttention: r.state == .attention || r.state == .failed) { app.openFromSmartCare(r) }
                    .onHover { h in withAnimation(OrbitMotion.quick) { hovered = h ? r.section.rawValue : nil } }
            }
        }
    }
}
