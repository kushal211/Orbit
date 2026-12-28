import SwiftUI
import OrbitCore

/// The gold button. It is used once per screen, for the main thing.
public struct PrimaryButtonStyle: ButtonStyle {
    public enum Size: Sendable { case regular, compact }
    var size: Size, danger: Bool
    public init(_ size: Size = .regular, danger: Bool = false) { self.size = size; self.danger = danger }
    public func makeBody(configuration: Configuration) -> some View { Pill(c: configuration, size: size, danger: danger) }
    private struct Pill: View {
        let c: Configuration, size: Size, danger: Bool
        @Environment(\.palette) private var p
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false
        var body: some View {
            let tint = danger ? OrbitColor.danger : OrbitColor.button, regular = size == .regular
            c.label
                .font(.system(size: regular ? 15 : 13, weight: .semibold, design: .rounded))
                .foregroundStyle(enabled ? (danger ? OrbitColor.onDanger : OrbitColor.onButton).color : p.dim.color.opacity(0.75))
                .lineLimit(1)
                .padding(.horizontal, regular ? 20 : 15).frame(minHeight: regular ? 38 : 31)
                .background {
                    if !enabled { Capsule(style: .circular).fill(p.hover) } else { Capsule(style: .circular).fill(LinearGradient(colors: [tint.mixed(.white, hover ? 0.42 : 0.28).color, tint.mixed(danger ? .black : RGB(0xFFB52E), danger ? 0.06 : 0.42).color], startPoint: .top, endPoint: .bottom)
                        .shadow(.inner(color: .white.opacity(0.75), radius: 0.5, y: 1)))
                        .shadow(color: .black.opacity(enabled ? 0.26 : 0), radius: c.isPressed ? 2 : 7, y: c.isPressed ? 1 : 4) }
                }
                .scaleEffect(c.isPressed ? 0.965 : 1)
                .contentShape([.interaction, .focusEffect], Capsule(style: .circular))
                .onHover { hover = $0 && enabled }
                .animation(OrbitMotion.quick, value: hover).animation(OrbitMotion.quick, value: c.isPressed)
        }
    }
}

/// A quiet outlined button for everything next to the main one.
public struct GhostButtonStyle: ButtonStyle {
    var compact: Bool
    public init(compact: Bool = false) { self.compact = compact }
    public func makeBody(configuration: Configuration) -> some View { Pill(c: configuration, compact: compact) }
    private struct Pill: View {
        let c: Configuration, compact: Bool
        @Environment(\.palette) private var p
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false
        var body: some View {
            c.label
                .font(.system(size: compact ? 12 : 13, weight: .medium)).lineLimit(1)
                .foregroundStyle(p.ink.color)
                .padding(.horizontal, compact ? 11 : 15).frame(minHeight: compact ? 26 : 31)
                .background(Capsule(style: .circular).fill(c.isPressed ? p.pressed : hover ? p.hover : p.fill))
                .overlay(Capsule(style: .circular).strokeBorder(p.line, lineWidth: 1))
                .scaleEffect(c.isPressed ? 0.97 : 1).opacity(enabled ? 1 : 0.45)
                .contentShape([.interaction, .focusEffect], Capsule(style: .circular))
                .onHover { hover = $0 && enabled }
                .animation(OrbitMotion.quick, value: hover).animation(OrbitMotion.quick, value: c.isPressed)
        }
    }
}

/// A round symbol button with a tooltip and a spoken name.
struct SymbolButton: View {
    let symbol: String, label: String
    var size: CGFloat = 26
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.46, weight: .medium)).foregroundStyle(hover ? p.ink.color : p.dim.color)
                .frame(width: size, height: size).background(Circle().fill(hover ? p.hover : .clear)).contentShape([.interaction, .focusEffect], Circle())
        }
        .buttonStyle(.plain).onHover { h in withAnimation(OrbitMotion.quick) { hover = h } }
        .help(label).accessibilityLabel(label)
    }
}

/// A checkbox with a mixed state. It is drawn only; rows own the click and the spoken value.
struct CheckMark: View {
    let state: ScanItem.Selection
    var size: CGFloat = 18
    @Environment(\.palette) private var p
    var body: some View {
        let on = state != .none, shape = RoundedRectangle(cornerRadius: size * 0.31, style: .continuous)
        ZStack {
            shape.fill(on ? AnyShapeStyle(LinearGradient(colors: [OrbitColor.button.mixed(.white, 0.25).color, OrbitColor.button.mixed(RGB(0xFFB52E), 0.4).color], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(p.fill))
            shape.strokeBorder(on ? (p.isDark ? Color.white.opacity(0.25) : RGB(0xB57F0B).color.opacity(0.55)) : p.dim.color.opacity(0.75), lineWidth: 1.2)
            Image(systemName: state == .some ? "minus" : "checkmark").font(.system(size: size * 0.58, weight: .heavy))
                .foregroundStyle(OrbitColor.onButton.color).scaleEffect(on ? 1 : 0.4).opacity(on ? 1 : 0)
        }
        .frame(width: size, height: size)
        .animation(OrbitMotion.quick, value: state)
    }
}

struct CheckButton: View {
    let state: ScanItem.Selection, label: String
    var size: CGFloat = 18, disabledReason: String?
    let action: () -> Void
    @Environment(\.palette) private var p
    var body: some View {
        Button(action: action) {
            Group {
                if disabledReason != nil { Image(systemName: "lock.fill").font(.system(size: size * 0.6)).foregroundStyle(p.dim.color.opacity(0.8)) } else { CheckMark(state: state, size: size) }
            }
            .frame(width: size + 10, height: size + 12).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(disabledReason != nil).help(disabledReason ?? "")
        .accessibilityLabel(label)
        .accessibilityValue(disabledReason ?? (state == .all ? "Selected" : state == .some ? "Partly selected" : "Not selected"))
    }
}

/// A size in rounded digits that roll when they change.
struct BytesText: View {
    let bytes: Int64
    var size: CGFloat = 15, weight: Font.Weight = .semibold
    var body: some View {
        Text(bytes > 0 ? ByteText.string(bytes) : "0 KB").font(OrbitFont.number(size, weight)).contentTransition(.numericText(value: Double(bytes)))
            .animation(OrbitMotion.screen, value: bytes).lineLimit(1).fixedSize()
    }
}

/// The big number inside a ring.
struct HubNumber: View {
    let text: String, unit: String, value: Double
    var size: CGFloat = 46
    @Environment(\.palette) private var p
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.09) {
            Text(text).font(OrbitFont.number(size)).contentTransition(.numericText(value: value))
            if !unit.isEmpty { Text(unit).font(.system(size: size * 0.42, weight: .semibold, design: .rounded)).foregroundStyle(p.dim.color) }
        }
        .foregroundStyle(p.ink.color).lineLimit(1).minimumScaleFactor(0.55).animation(OrbitMotion.screen, value: value)
        .accessibilityElement(children: .combine)
    }
}

/// The Finder icon of a file. Loaded away from the main thread and kept.
enum IconStore {
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 1_500; return c }()
    static func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }
    @discardableResult static func load(_ path: String) -> NSImage {
        if let i = cached(path) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        i.size = NSSize(width: 64, height: 64)
        cache.setObject(i, forKey: path as NSString)
        return i
    }
    static func put(_ image: NSImage, for path: String) { cache.setObject(image, forKey: path as NSString) }
}
public enum OrbitIcons {
    /// Gives a sample path a picture, for screenshots.
    public static func preset(_ image: NSImage, for path: String) { IconStore.put(image, for: path) }
}

struct FileIcon: View {
    let url: URL
    var size: CGFloat = 32
    @Environment(\.isStill) private var isStill
    @Environment(\.palette) private var p
    @State private var image: NSImage?
    var body: some View {
        let shown = image ?? IconStore.cached(url.path) ?? (isStill ? IconStore.load(url.path) : nil)
        Group {
            if let shown { Image(nsImage: shown).resizable().interpolation(.high) } else { RoundedRectangle(cornerRadius: size * 0.23).fill(p.fill).padding(size * 0.08) }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard IconStore.cached(url.path) == nil else { return }
            let path = url.path
            image = await Task.detached(priority: .utility) { UncheckedImage(IconStore.load(path)) }.value.image
        }
        .accessibilityHidden(true)
    }
    private struct UncheckedImage: @unchecked Sendable { let image: NSImage; init(_ i: NSImage) { image = i } }
}

/// A file icon when there is one, otherwise a symbol on a tinted plate.
struct ItemIcon: View {
    let url: URL?, symbol: String?
    var size: CGFloat = 32
    var tint: RGB?
    @Environment(\.palette) private var p
    var body: some View {
        if let url { FileIcon(url: url, size: size) } else {
            Image(systemName: symbol ?? "doc").font(.system(size: size * 0.42, weight: .medium)).foregroundStyle(tint.map { p.status($0) } ?? p.ink.color)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.29, style: .continuous).fill(tint.map { $0.color.opacity(p.isDark ? 0.17 : 0.24) } ?? p.fill))
                .overlay(RoundedRectangle(cornerRadius: size * 0.29, style: .continuous).strokeBorder(p.line, lineWidth: 0.5))
                .accessibilityHidden(true)
        }
    }
}

struct SearchField: View {
    @Binding var text: String
    var prompt = "Search", request = 0
    @FocusState private var focused: Bool
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(p.dim.color)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(p.dim.color)).textFieldStyle(.plain).font(.system(size: 13)).focused($focused)
                .onExitCommand { if text.isEmpty { focused = false } else { text = "" } }.accessibilityLabel(prompt)
            if !text.isEmpty { SymbolButton(symbol: "xmark.circle.fill", label: "Clear search", size: 18) { text = "" } }
        }
        .padding(.horizontal, 11).frame(height: 30)
        .background(Capsule(style: .circular).fill(p.fill)).overlay(Capsule(style: .circular).strokeBorder(focused ? OrbitColor.segments[3].color : p.line, lineWidth: focused ? 2 : 1))
        .animation(OrbitMotion.quick, value: focused)
        .onChange(of: request) { focused = true }
    }
}

/// A choice between a few words. The mark slides to the new one.
struct Segments<T: Hashable>: View {
    let options: [(value: T, title: String)]
    @Binding var selection: T
    var symbols: [T: String] = [:], showsTitles = true
    @Namespace private var space
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { o in
                let on = selection == o.value
                Button { withAnimation(OrbitMotion.quick) { selection = o.value } } label: {
                    HStack(spacing: 6) {
                        if let s = symbols[o.value] { Image(systemName: s).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true) }
                        if showsTitles { Text(o.title).lineLimit(1) }
                    }
                    .font(.system(size: 12.5, weight: on ? .semibold : .medium)).foregroundStyle(on ? p.ink.color : p.dim.color).padding(.horizontal, 11).frame(height: 26)
                        .background { if on { Capsule(style: .circular).fill(p.isDark ? p.pressed : .white).shadow(color: .black.opacity(p.isDark ? 0 : 0.12), radius: 3, y: 1).matchedGeometryEffect(id: "mark", in: space) } }
                        .contentShape([.interaction, .focusEffect], Capsule(style: .circular))
                }
                .buttonStyle(.plain).accessibilityLabel(o.title).help(showsTitles ? "" : o.title).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2).background(Capsule(style: .circular).fill(p.fill)).overlay(Capsule(style: .circular).strokeBorder(p.line, lineWidth: 1)).fixedSize()
    }
}

/// Orbit's switch.
struct OrbitSwitch: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View { Face(c: c) }
    private struct Face: View {
        let c: Configuration
        @Environment(\.palette) private var p
        var body: some View {
            Button { withAnimation(OrbitMotion.quick) { c.isOn.toggle() } } label: {
                Capsule(style: .circular).fill(c.isOn ? (p.isDark ? OrbitColor.good.mixed(.black, 0.12) : RGB(0x168C6B)).color : p.pressed)
                    .overlay(Capsule(style: .circular).strokeBorder(c.isOn ? .white.opacity(0.2) : p.line, lineWidth: 1))
                    .overlay(alignment: c.isOn ? .trailing : .leading) { Capsule(style: .circular).fill(.white).shadow(color: .black.opacity(0.28), radius: 1.5, y: 1).frame(width: 23).padding(2) }
                    .frame(width: 40, height: 22).contentShape([.interaction, .focusEffect], Capsule(style: .circular))
            }
            .buttonStyle(.plain).accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
        }
    }
}

/// A small pull-down that names its current value.
struct SortMenu: View {
    @Binding var sort: ItemSort
    var options = ItemSort.allCases
    var body: some View {
        PillMenu(title: sort.title, symbol: "arrow.up.arrow.down", label: "Sort by") {
            Picker("Sort by", selection: $sort) { ForEach(options) { Text($0.title).tag($0) } }.pickerStyle(.inline)
        }
    }
}
struct PillMenu<Content: View>: View {
    let title: String, symbol: String?, label: String
    @ViewBuilder var content: Content
    @Environment(\.palette) private var p
    @State private var hover = false
    var body: some View {
        // macOS builds the choices of a menu as toggles. Orbit's own switch style draws no label, which left them without names.
        Menu { content.toggleStyle(.automatic) } label: {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(p.dim.color) }
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink.color)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(p.dim.color)
            }
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule(style: .circular).fill(hover ? p.hover : p.fill)).overlay(Capsule(style: .circular).strokeBorder(p.line, lineWidth: 1)).contentShape(Capsule(style: .circular))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().onHover { hover = $0 }
        .accessibilityLabel("\(label), \(title)")
    }
}

/// A line that explains a limit, with an optional way to fix it.
struct NoticeBar: View {
    let symbol: String, text: String
    var tint = OrbitColor.button
    var action: (title: String, run: () -> Void)?
    var onClose: (() -> Void)?
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.status(tint)).accessibilityHidden(true)
            Text(text).font(.system(size: 12.5)).foregroundStyle(p.ink.color).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if let action { Button(action.title, action: action.run).buttonStyle(GhostButtonStyle(compact: true)) }
            if let onClose { SymbolButton(symbol: "xmark", label: "Dismiss", size: 22, action: onClose) }
        }
        .padding(.leading, 13).padding(.trailing, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.color.opacity(p.isDark ? 0.1 : 0.17)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.color.opacity(p.isDark ? 0.22 : 0.45), lineWidth: 1))
    }
}

/// Softens the edge of a scrolling list while there is more behind it.
struct EdgeFade: ViewModifier {
    @State private var more = (top: false, bottom: false)
    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: [Bool].self) { g in [g.contentOffset.y + g.contentInsets.top > 2, g.contentSize.height - g.contentOffset.y - g.containerSize.height > 2] } action: { _, v in more = (v[0], v[1]) }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(more.top ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 22)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(more.bottom ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 22)
                }
            }
    }
}

extension View {
    /// A softly raised surface that lists sit on.
    func panel(_ p: OrbitPalette, radius: CGFloat = 18) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(p.isDark ? AnyShapeStyle(p.fill) : AnyShapeStyle(.white.opacity(0.72)))
                .shadow(color: .black.opacity(p.isDark ? 0 : 0.06), radius: 14, y: 6)
        }
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(p.isDark ? 0.17 : 1), p.isDark ? .white.opacity(0.05) : p.line], startPoint: .top, endPoint: .bottom), lineWidth: 1).allowsHitTesting(false)
        }
    }
    /// A keyboard focus ring in Orbit's blue.
    func focusOutline(_ on: Bool, radius: CGFloat = 10) -> some View {
        overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(OrbitColor.segments[3].color, lineWidth: 2).opacity(on ? 1 : 0).allowsHitTesting(false))
    }
}
