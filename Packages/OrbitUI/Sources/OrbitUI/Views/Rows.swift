import SwiftUI
import OrbitCore

/// Keyboard behavior shared by every list row: arrows move, space ticks, left and right fold.
struct RowKeys: ViewModifier {
    let id: String
    var focus: FocusState<String?>.Binding
    let order: () -> [String]
    let onSpace: () -> Void
    var onOpen: ((Bool) -> Void)?
    var radius: CGFloat = 10
    func body(content: Content) -> some View {
        content
            .focusOutline(focus.wrappedValue == id, radius: radius)
            .focusable().focusEffectDisabled().focused(focus, equals: id)
            .onKeyPress(.space) { onSpace(); return .handled }
            .onKeyPress(.return) { onOpen?(true); return onOpen == nil ? .ignored : .handled }
            .onKeyPress(.rightArrow) { onOpen?(true); return onOpen == nil ? .ignored : .handled }
            .onKeyPress(.leftArrow) { onOpen?(false); return onOpen == nil ? .ignored : .handled }
            .onKeyPress(.downArrow) { move(1) }
            .onKeyPress(.upArrow) { move(-1) }
    }
    private func move(_ d: Int) -> KeyPress.Result {
        let o = order()
        guard let i = o.firstIndex(of: id), o.indices.contains(i + d) else { return .ignored }
        focus.wrappedValue = o[i + d]
        return .handled
    }
}

/// How large something is next to the largest entry, in the color of its arc.
struct ShareBar: View {
    let share: Double, color: RGB
    @Environment(\.palette) private var p
    var body: some View {
        Capsule(style: .circular).fill(p.track).frame(width: 64, height: 4)
            .overlay(alignment: .leading) { Capsule(style: .circular).fill(color.color).frame(width: share > 0 ? max(64 * min(share, 1), 4) : 0, height: 4) }.accessibilityHidden(true)
    }
}

struct Chevron: View {
    let open: Bool
    @Environment(\.palette) private var p
    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(p.dim.color.opacity(0.85))
            .rotationEffect(.degrees(open ? 90 : 0)).animation(OrbitMotion.quick, value: open).frame(width: 22, height: 28)
    }
}

/// One thing Orbit found. Clicking opens its paths; the checkbox ticks it.
struct ItemRowView: View {
    let item: ScanItem, selection: ScanItem.Selection
    /// The item's arc in the ring, and its size next to the largest item of the list.
    var color: RGB?, share: Double?
    let isOpen: Bool
    let onToggle: () -> Void, onExpand: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false

    private var detail: String {
        var s: [String] = []
        if let t = item.subtitle, !t.isEmpty { s.append(t) }
        if !item.isTask, item.paths.count > 0 { s.append(countText(item.paths.count, "location")) }
        if let d = item.lastUsed { s.append("Opened \(d.formatted(.relative(presentation: .named)))") }
        return s.joined(separator: "  ·  ")
    }
    var body: some View {
        HStack(spacing: 9) {
            CheckButton(state: selection, label: item.title, disabledReason: item.protectedReason, action: onToggle)
            Button { if item.paths.isEmpty { onToggle() } else { onExpand() } } label: {
                HStack(spacing: 11) {
                    ItemIcon(url: item.iconURL, symbol: item.symbol, size: 32, tint: color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(p.ink.color).lineLimit(1).truncationMode(.middle).help(item.title)
                        if let why = item.protectedReason { Text(why).font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(2) }
                        else if !detail.isEmpty { Text(detail).font(OrbitFont.caption).foregroundStyle(p.dim.color).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 5) {
                        if item.totalBytes > 0 { BytesText(bytes: item.totalBytes, size: 14).foregroundStyle(p.ink.color) }
                        if let color, let share, item.totalBytes > 0 { ShareBar(share: share, color: color) }
                    }
                    if let color, share == nil, item.iconURL != nil { Circle().fill(color.color).frame(width: 8, height: 8).accessibilityHidden(true) }
                    if item.paths.isEmpty { Color.clear.frame(width: 22, height: 1) } else { Chevron(open: isOpen) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(item.paths.isEmpty ? "" : isOpen ? "Hides its locations" : "Shows its locations")
        }
        .padding(.leading, 6).padding(.trailing, 8).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? p.hover : .clear))
        .onHover { hover = $0 }
        .animation(OrbitMotion.quick, value: hover)
    }
}

/// One real path, written out in full, with its own checkbox, size and a way to see it in Finder.
struct PathRowView: View {
    let entry: PathEntry
    var isTicked: Bool? = nil
    var showsCheckbox = true, locked: String?
    let onToggle: () -> Void, onReveal: () -> Void
    var onIgnore: (() -> Void)?
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if showsCheckbox {
                CheckButton(state: (isTicked ?? entry.isSelected) ? .all : .none, label: entry.displayPath, size: 15, disabledReason: locked ?? (entry.isRemovable ? nil : entry.note ?? "Shown for information only"), action: onToggle)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(PathText.breakable(entry.displayPath)).font(.system(size: 12.5)).foregroundStyle(p.ink.color.opacity(0.92)).fixedSize(horizontal: false, vertical: true)
                if let n = entry.note { Text(n).font(.system(size: 11.5)).foregroundStyle(p.status(OrbitColor.button).opacity(0.95)).fixedSize(horizontal: false, vertical: true) }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(entry.displayPath + (entry.note.map { ". " + $0 } ?? ""))
            Spacer(minLength: 6)
            if let b = entry.bytes, b > 0 { Text(ByteText.string(b)).font(OrbitFont.number(12, .medium)).foregroundStyle(p.dim.color).fixedSize() }
            SymbolButton(symbol: "magnifyingglass.circle", label: "Show in Finder", size: 25, action: onReveal).opacity(hover ? 1 : 0.6)
        }
        .padding(.leading, 6).padding(.trailing, 7).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? p.hover : .clear))
        .onHover { hover = $0 }
        .contextMenu {
            Button("Show in Finder", action: onReveal)
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.url.path, forType: .string) }
            if let onIgnore { Divider(); Button("Always Ignore This Location", action: onIgnore) }
        }
    }
}

enum PathText {
    /// Lets long paths wrap after a slash instead of in the middle of a name.
    static func breakable(_ s: String) -> String { s.replacingOccurrences(of: "/", with: "/\u{200B}") }
}

/// Files that could not be removed or put back, each with its reason.
struct FailureList: View {
    let title: String, failures: [ActionFailure]
    @Environment(\.palette) private var p
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(p.status(OrbitColor.danger))
                Text(title).font(OrbitFont.headline).foregroundStyle(p.ink.color)
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            Divider().overlay(p.line)
            // A short list is as tall as it is; a long one scrolls.
            if failures.count <= 6 { ViewThatFits(in: .vertical) { VStack(alignment: .leading, spacing: 0) { rows }; ScrollView { VStack(alignment: .leading, spacing: 0) { rows } }.modifier(EdgeFade()) } }
            else { ScrollView { LazyVStack(alignment: .leading, spacing: 0) { rows } }.modifier(EdgeFade()) }
        }
        .frame(maxHeight: 440).fixedSize(horizontal: false, vertical: failures.count <= 3)
        .panel(p)
    }
    private var rows: some View {
                    ForEach(Array(failures.enumerated()), id: \.offset) { n, f in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(PathText.breakable(f.name)).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color).fixedSize(horizontal: false, vertical: true)
                            Text(f.reason).font(OrbitFont.caption).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10).accessibilityElement(children: .combine)
                        if n < failures.count - 1 { Divider().overlay(p.line).padding(.leading, 16) }
                    }
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String, subtitle: String
    @ViewBuilder var trailing: Trailing
    @Environment(\.palette) private var p
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(OrbitFont.title).foregroundStyle(p.ink.color).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(OrbitFont.body).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

/// The bar under a list: what is ticked, and the button that acts on it.
struct ActionFooter<Buttons: View>: View {
    let text: String
    @ViewBuilder var buttons: Buttons
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(OrbitFont.number(13, .semibold)).foregroundStyle(p.ink.color).contentTransition(.numericText()).lineLimit(1).animation(OrbitMotion.screen, value: text)
            Spacer(minLength: 8)
            buttons
        }
        .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 9)
        .background(p.isDark ? Color.black.opacity(0.17) : p.fill)
        .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
    }
}
