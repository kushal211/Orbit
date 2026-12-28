import SwiftUI
import OrbitCore

/// The last screen before a change: every path and task with a checkbox, and a button that says what it does.
struct ReviewSheet: View {
    let app: OrbitAppModel, review: ReviewModel
    @FocusState private var focus: String?
    @Environment(\.palette) private var p

    private struct Line: Identifiable {
        enum Kind { case part(String), item(Int, Int), path(Int, Int, Int) }
        let id: String, kind: Kind
    }
    private var lines: [Line] {
        var out: [Line] = []
        for (a, part) in review.parts.enumerated() {
            if review.parts.count > 1 { out.append(Line(id: "h\(a)", kind: .part(part.title))) }
            for (b, i) in part.items.enumerated() {
                out.append(Line(id: "\(a).\(b)", kind: .item(a, b)))
                // Copies that stay are listed too, so it is clear what is kept.
                if !i.isTask { for c in i.paths.indices { out.append(Line(id: "\(a).\(b).\(c)", kind: .path(a, b, c))) } }
            }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) { if review.isAskingPermanent { permanent.transition(.opacity) } else { list.transition(.opacity) } }
            .frame(width: review.isAskingPermanent ? 430 : 600)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(LinearGradient(colors: [p.sheet.mixed(.white, p.isDark ? 0.09 : 0.6).color, p.sheet.color], startPoint: .top, endPoint: .bottom)))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(p.isDark ? 0.3 : 1), p.line], startPoint: .top, endPoint: .bottom), lineWidth: 1).allowsHitTesting(false))
            .shadow(color: .black.opacity(p.isDark ? 0.55 : 0.28), radius: 40, y: 22)
            .animation(OrbitMotion.screen, value: review.isAskingPermanent)
            .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(review.title).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color).accessibilityAddTraits(.isHeader)
                if !review.message.isEmpty { Text(review.message).font(.system(size: 13)).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 14)
            VStack(spacing: 8) {
                if !review.runningApps.isEmpty {
                    NoticeBar(symbol: "macwindow", text: "\(review.runningApps.map(\.name).formatted(.list(type: .and))) \(review.runningApps.count == 1 ? "is" : "are") open. Orbit asks \(review.runningApps.count == 1 ? "it" : "them") to quit first, so save your work.")
                }
                ForEach(review.remarks, id: \.self) { NoticeBar(symbol: "info.circle", text: $0, tint: OrbitColor.segments[3]) }
            }
            .padding(.horizontal, 20).padding(.bottom, review.runningApps.isEmpty && review.remarks.isEmpty ? 0 : 12)
            Rectangle().fill(p.line).frame(height: 1)
            let lines = lines
            ScrollView { LazyVStack(alignment: .leading, spacing: 0) { ForEach(lines) { line($0) } }.padding(.horizontal, 12).padding(.vertical, 8) }
                .frame(height: min(340, max(120, lines.reduce(CGFloat(16)) { $0 + height($1) })))
                .background(p.isDark ? Color.black.opacity(0.12) : .white.opacity(0.5))
            ActionFooter(text: review.hint ?? (review.bytes > 0 ? "\(ByteText.string(review.bytes)) selected" : "")) {
                Button("Cancel") { app.cancelReview() }.buttonStyle(GhostButtonStyle()).keyboardShortcut(.cancelAction)
                Button(review.actionTitle) { app.confirmReview() }.buttonStyle(PrimaryButtonStyle(.compact)).disabled(!review.canConfirm)
            }
        }
    }

    @ViewBuilder private func line(_ l: Line) -> some View {
        switch l.kind {
        case .part(let t): Text(t).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(p.dim.color).padding(.leading, 10).padding(.top, 12).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
        case .item(let a, let b):
            let i = review.parts[a].items[b]
            HStack(spacing: 9) {
                if i.isTask { CheckButton(state: i.isTaskSelected ? .all : .none, label: i.title, size: 16) { review.toggleTask(part: a, item: b) } }
                ItemIcon(url: i.iconURL, symbol: i.symbol, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(i.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle).help(i.title)
                    if i.isTask, let s = i.subtitle, !s.isEmpty { Text(s).font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true) }
                }
                .padding(.vertical, i.isTask ? 5 : 0)
                if i.isEmptyTrash { Text("Asks again first").font(OrbitFont.caption).foregroundStyle(p.status(OrbitColor.danger)) }
                Spacer()
                if i.selectedBytes > 0 { Text(ByteText.string(i.selectedBytes)).font(OrbitFont.number(13, .semibold)).foregroundStyle(p.ink.color) }
            }
            .padding(.leading, i.isTask ? 0 : 6).padding(.trailing, 10).frame(minHeight: 38)
            .modifier(TaskKeys(isTask: i.isTask, keys: RowKeys(id: l.id, focus: $focus, order: { order }, onSpace: { review.toggleTask(part: a, item: b) }, radius: 8)))
        case .path(let a, let b, let c):
            let e = review.parts[a].items[b].paths[c]
            PathRowView(entry: e, onToggle: { review.togglePath(part: a, item: b, path: c) }, onReveal: { app.reveal(e.url) })
                .modifier(RowKeys(id: l.id, focus: $focus, order: { order }, onSpace: { review.togglePath(part: a, item: b, path: c) }, radius: 8))
                .padding(.leading, 26)
        }
    }

    /// An estimate that lets a short review stay short.
    private func height(_ l: Line) -> CGFloat {
        if case .item(let a, let b) = l.kind, review.parts[a].items[b].isTask { (review.parts[a].items[b].subtitle?.count ?? 0) > 72 ? 60 : 46 } else { 38 }
    }
    /// Lines that can be ticked, for the arrow keys.
    private var order: [String] {
        lines.compactMap { l in
            switch l.kind { case .path: l.id; case .item(let a, let b): review.parts[a].items[b].isTask ? l.id : nil; case .part: nil }
        }
    }

    // Emptying the Trash is the only thing that cannot be undone, so it looks and asks differently.
    private var permanent: some View {
        let item = review.emptyTrashItem, others = review.pathCount > 0 || !review.tasks.isEmpty
        return VStack(spacing: 0) {
            Image(systemName: "trash.slash").font(.system(size: 28, weight: .semibold)).foregroundStyle(OrbitColor.danger.color).frame(width: 66, height: 66).background(Circle().fill(OrbitColor.danger.color.opacity(0.17))).padding(.bottom, 16).accessibilityHidden(true)
            Text("Permanently delete what is in the Trash?").font(.system(size: 19, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color).multilineTextAlignment(.center)
            Text((item.map { $0.totalBytes > 0 ? "\(ByteText.string($0.totalBytes)) will be deleted for good. " : "" } ?? "") + "You cannot undo this, and anything Orbit moved to the Trash earlier can no longer be put back.")
                .font(.system(size: 13)).foregroundStyle(p.dim.color).multilineTextAlignment(.center).lineSpacing(2).padding(.top, 8).padding(.bottom, 22)
            VStack(spacing: 9) {
                Button("Delete permanently") { app.answerPermanentDeletion(true) }.buttonStyle(PrimaryButtonStyle(danger: true))
                if others { Button("Keep the Trash, do the rest") { app.answerPermanentDeletion(false) }.buttonStyle(GhostButtonStyle()) }
                Button("Cancel") { app.cancelReview() }.buttonStyle(GhostButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
        .padding(30)
    }
}

/// Tasks have no paths, so the task line itself takes the keyboard.
private struct TaskKeys: ViewModifier {
    let isTask: Bool, keys: RowKeys
    func body(content: Content) -> some View { if isTask { content.modifier(keys) } else { content } }
}
