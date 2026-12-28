import AppKit
import Observation
import SwiftUI

enum PanelPlacement {
    static let gap: CGFloat = 6, edge: CGFloat = 8
    /// Transparent space around the panel for its shadow. None above, so the menu bar stays clickable.
    static let margin = NSEdgeInsets(top: 0, left: 44, bottom: 56, right: 44)

    /// Window frame that centers the panel under the menu bar item and keeps it on that display.
    static func windowFrame(anchor: NSRect, screen: NSRect, visible: NSRect, width: CGFloat, maxHeight: CGFloat = 860) -> NSRect {
        let top = min(anchor.minY, screen.maxY) - gap
        let height = max(200, min(maxHeight, top - visible.minY - edge))
        let low = visible.minX + edge, high = max(low, visible.maxX - edge - width)
        let x = min(max(anchor.midX - width / 2, low), high)
        return NSRect(x: x - margin.left, y: top - height - margin.bottom, width: width + margin.left + margin.right, height: height + margin.bottom)
    }
}

/// Owns the menu bar item and the panel under it.
@MainActor
public final class StatusItemController: NSObject {
    private let model: MenuModel
    private let quitApp: @MainActor () -> Void
    private let item: NSStatusItem
    private var panel: MenuPanel?
    private let presentation = PanelPresentation()
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var closedByClick: Date?

    public init(model: MenuModel, quitApp: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        self.model = model; self.quitApp = quitApp
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        item.autosaveName = "com.kushal.orbit.menu"
        if let b = item.button {
            b.target = self; b.action = #selector(clicked)
            b.sendAction(on: [.leftMouseDown, .rightMouseDown])
            b.imagePosition = .imageLeading; b.font = BarIcon.font; b.alignment = .left
        }
        model.closePanel = { [weak self] in self?.close() }
        model.openPanel = { [weak self] in self?.open() }
        model.quitMenuApp = { quitApp() }
        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.screensDidSleepNotification) { [weak self] in self?.close(); self?.model.setSuspended(true) }
        observe(ws, NSWorkspace.screensDidWakeNotification) { [weak self] in self?.model.setSuspended(false) }
        observe(ws, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.close() }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.close() }
        trackLabel()
        model.start()
    }

    /// Removes the menu bar item and stops all updates.
    public func invalidate() {
        close(animated: false)
        observers.forEach { $0.0.removeObserver($0.1) }; observers = []
        model.stop()
        NSStatusBar.system.removeStatusItem(item)
    }

    public var isOpen: Bool { panel?.isVisible == true && presentation.isShown }

    // MARK: Menu bar item
    private func trackLabel() {
        withObservationTracking { updateLabel() } onChange: { [weak self] in
            Task { @MainActor in self?.trackLabel() }
        }
    }
    private func updateLabel() {
        guard let b = item.button else { return }
        let text = model.barText
        b.image = BarIcon.image(gauge: model.barGauge, badge: !model.alerts.isEmpty)
        b.title = text.map { " " + $0 } ?? ""
        b.imagePosition = text == nil ? .imageOnly : .imageLeading
        let length = text.map { BarIcon.itemLength(model.preferences.barValue, $0) } ?? NSStatusItem.squareLength
        if item.length != length { item.length = length }
        b.setAccessibilityLabel(MenuBarLabel.spoken(model))
        let appearance: NSAppearance? = switch model.preferences.look {
        case .system: nil
        case .deep: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        }
        if panel?.appearance != appearance { panel?.appearance = appearance }
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true { showMenu(); return }
        // The same click may already have closed the panel as an outside click.
        if let t = closedByClick, Date().timeIntervalSince(t) < 0.3 { closedByClick = nil; return }
        isOpen ? close() : open()
    }
    private func showMenu() {
        close()
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Orbit", action: #selector(openOrbit), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Menu bar settings", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit menu bar app", action: #selector(quit), keyEquivalent: "").target = self
        if let b = item.button { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.isFlipped ? b.bounds.maxY + 4 : -4), in: b) }
    }
    @objc private func openOrbit() { model.open(nil) }
    @objc private func openSettings() { open(route: .settings) }
    @objc private func quit() { quitApp() }

    // MARK: Panel
    public func open(route: MenuModel.Route = .home) {
        guard let (anchor, screen) = anchor() else { return }
        let panel = panel ?? makePanel()
        self.panel = panel
        model.route = route
        updateLabel()
        panel.setFrame(PanelPlacement.windowFrame(anchor: anchor, screen: screen.frame, visible: screen.visibleFrame, width: Metrics.width), display: true)
        model.panelDidOpen()
        // After the click ends, because the button clears its own highlight then.
        DispatchQueue.main.async { [weak self] in if self?.isOpen == true { self?.item.button?.highlight(true) } }
        panel.orderFrontRegardless()
        panel.makeKey()
        presentation.isShown = true
        installMonitors()
    }

    public func close() { close(animated: true) }
    private func close(animated: Bool) {
        guard presentation.isShown else { return }
        presentation.isShown = false
        item.button?.highlight(false)
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        model.panelDidClose()
        guard animated else { panel?.orderOut(nil); return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(170))
            guard let self, !self.presentation.isShown else { return }
            self.panel?.orderOut(nil)
        }
    }

    /// The menu bar item on the display that was clicked. With several displays the button can report another one.
    private func anchor() -> (NSRect, NSScreen)? {
        let mouse = NSEvent.mouseLocation
        let mouseScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
        var rect: NSRect?
        if let b = item.button, let w = b.window { rect = w.convertToScreen(b.convert(b.bounds, to: nil)) }
        if let rect, let s = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) {
            // Only a click in another display's menu bar moves the panel there.
            guard let m = mouseScreen, m != s, mouse.y > m.frame.maxY - 44 else { return (rect, s) }
            return (NSRect(x: mouse.x - rect.width / 2, y: m.frame.maxY - rect.height, width: rect.width, height: rect.height), m)
        }
        guard let s = mouseScreen ?? NSScreen.main else { return nil }
        return (NSRect(x: s.visibleFrame.maxX - 60, y: s.frame.maxY - 24, width: 40, height: 24), s)
    }

    private func makePanel() -> MenuPanel {
        let p = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false; p.isMovable = false; p.animationBehavior = .none
        p.setAccessibilityLabel("Orbit")
        p.onEscape = { [weak self] in
            guard let self else { return }
            if self.model.pendingQuit?.stage == .asking { self.model.cancelQuit() } else { self.close() }
        }
        let host = NSHostingView(rootView: PanelRoot(model: model, presentation: presentation))
        host.sizingOptions = []
        p.contentView = host
        return p
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closedByClick = Date()
                self?.close()
            }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleLocal(event) }
            return event
        }) { monitors.append(m) }
    }
    private func handleLocal(_ event: NSEvent) {
        if event.window === item.button?.window { return }
        if let panel, event.window === panel {
            // The shadow area belongs to the window but not to the panel the user sees.
            let p = event.locationInWindow, h = panel.frame.height, c = presentation.contentFrame
            if c.insetBy(dx: -1, dy: -1).contains(CGPoint(x: p.x, y: h - p.y)) { return }
        } else if let w = event.window, w.level.rawValue > NSWindow.Level.popUpMenu.rawValue || String(describing: type(of: w)).contains("Menu") && !(w is MenuPanel) { return }
        close()
    }
    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated(action) }))
    }
}

final class MenuPanel: NSPanel {
    var onEscape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape() }
    /// The shadow margin may reach past the display edge.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@Observable @MainActor
final class PanelPresentation {
    var isShown = false
    @ObservationIgnored var contentFrame: CGRect = .zero
}

/// Adds the shadow and the opening motion around the panel.
struct PanelRoot: View {
    let model: MenuModel, presentation: PanelPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let shown = presentation.isShown, m = PanelPlacement.margin
        MenuPanelView(model: model)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { presentation.contentFrame = $0 }
            .background { PanelShadow() }
            .scaleEffect(shown || reduceMotion ? 1 : 0.9, anchor: .top)
            .opacity(shown ? 1 : 0)
            .animation(shown ? reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.34, dampingFraction: 0.74) : .easeIn(duration: 0.13), value: shown)
            .padding(EdgeInsets(top: m.top, leading: m.left, bottom: m.bottom, trailing: m.right))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct PanelShadow: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous).fill(.black)
            .shadow(color: .black.opacity(0.34), radius: 18, y: 12)
            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            // Only the shadow stays; the panel itself may be translucent.
            .mask {
                Rectangle().padding(-60)
                    .overlay { RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous).blendMode(.destinationOut) }
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}
