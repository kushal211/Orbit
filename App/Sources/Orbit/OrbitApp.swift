import AppKit
import OrbitCore
import OrbitLink
import OrbitUI
import OrbitWiring
import SwiftUI

@main
struct OrbitApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model: OrbitAppModel

    init() {
        // A second copy hands over to the first one before it shows anything.
        guard let lock = SingleInstance("main") else {
            MainActor.assumeIsolated { SingleInstance.activateOther(OrbitApps.mainID) }
            exit(0)
        }
        AppDelegate.lock = lock
        let m = Wiring.model()
        AppDelegate.model = m
        _model = State(initialValue: m)
    }

    var body: some Scene {
        Window("Orbit", id: "main") {
            RootView(model: model)
                .onOpenURL { model.follow($0) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.settings.reloadShared() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .commands { OrbitCommands(model: model) }

        Settings { SettingsView(model: model) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    static var lock: SingleInstance?
    static weak var model: OrbitAppModel?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        OrbitApps.startMenu()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { Self.model?.isChangingThings != true && Self.model?.isUpdatingItself != true && Self.model?.deepScan?.isRunning != true }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { true }
    // A scan must not go on without anyone to show its result.
    func applicationWillTerminate(_ n: Notification) { Self.model?.deepScan?.stop(); Self.model?.backup?.stop(); Self.model?.restore?.stop() }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        // Takes a waiting password prompt away, so nothing can start after Orbit has gone. A clean that has begun goes on.
        if case .running(.clean)? = Self.model?.deepScan?.phase, Self.model?.deepScan?.stop() == true { return .terminateNow }
        guard let m = Self.model, m.isChangingThings || m.isUpdatingItself else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Orbit is still working"
        a.informativeText = m.isUpdatingItself ? "The new version is being put in place. This takes a few seconds."
            : m.backup?.isRunning == true ? "If you quit now, the backup stops. Finished archives stay. The unfinished one is left as a .partial file in the folder to save in."
            : m.restore?.isRunning == true ? "If you quit now, only part of the files may be restored. Current files are not lost: replaced ones are in the Orbit replaced files folder. An unpacked copy may stay in a hidden folder named .orbit-restore."
            : m.deepScan?.isCleaning == true ? "Your script is cleaning as administrator. It goes on deleting even if you quit, and Orbit will not show its result." : "If you quit now, the rest of the items stay where they are. Items already moved are in the Trash."
        a.addButton(withTitle: "Keep Working"); a.addButton(withTitle: "Quit Anyway")
        return a.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}
