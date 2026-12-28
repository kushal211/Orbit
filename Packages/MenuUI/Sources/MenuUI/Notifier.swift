import AppKit
import OrbitCore
import UserNotifications

@MainActor
public protocol AlertNotifying: AnyObject {
    /// Called when the user clicks a notification.
    var onOpen: () -> Void { get set }
    /// Current permission. Shows the system prompt only when `ask` is true and the user has not answered yet.
    func permission(ask: Bool) async -> MenuModel.NotificationState
    func post(_ alert: SystemAlert)
}

/// Posts alerts through Notification Center. Works only from a real app bundle.
@MainActor
public final class SystemNotifier: NSObject, AlertNotifying, UNUserNotificationCenterDelegate {
    public var onOpen: () -> Void = {}
    /// Called with the id of a message from `post(title:body:id:)`. Returns false to do what alerts do.
    public var onOpenMessage: (String) -> Bool = { _ in false }
    private let center: UNUserNotificationCenter

    private override init() {
        center = .current()
        super.init()
        center.delegate = self
    }
    /// Nil outside an app bundle, where the system has no notification center for the process.
    public static func ifAvailable() -> SystemNotifier? {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" ? SystemNotifier() : nil
    }

    public func permission(ask: Bool) async -> MenuModel.NotificationState {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return .allowed
        case .notDetermined:
            guard ask else { return .unknown }
            return (try? await center.requestAuthorization(options: [.alert, .sound])) == true ? .allowed : .denied
        default: return .denied
        }
    }
    public func post(_ alert: SystemAlert) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.message
        content.threadIdentifier = alert.type.rawValue
        center.add(UNNotificationRequest(identifier: alert.ignoreKey, content: content, trigger: nil))
    }
    /// A message that is not one of the system alerts, such as the result of a scheduled deep scan.
    public func post(title: String, body: String, id: String) {
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.threadIdentifier = id
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run { if !onOpenMessage(id) { onOpen() } }
    }
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner] }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
}
