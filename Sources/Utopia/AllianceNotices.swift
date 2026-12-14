import AppKit
import UserNotifications

/// Tells the owner that something happened to a port: a run started, needs
/// them, left a draft or stopped.
enum AllianceNotices {
    /// Lets a notice show while Utopia is in front, which is where the
    /// owner usually is when a run on another machine changes.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .list])
        }
    }

    private static let presenter = Presenter()

    static func post(title: String, body: String) {
        NSLog("%@", "Utopia: alliance: \(body)")
        // A scripted run only notes it. So does a copy that is not an app
        // bundle, which the system would not let post anything.
        guard ProcessInfo.processInfo.environment["UTOPIA_RUN"] == nil, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = presenter
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
