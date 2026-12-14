import AppKit
import UserNotifications

/// Posts macOS notifications and opens the terminal when one is clicked.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Called with a terminal address when the person clicks a notification.
    var onOpen: ((String) -> Void)?

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Log.write("notifications allowed=\(granted) error=\(error.map { "\($0)" } ?? "none")")
        }
    }

    func post(title: String, body: String, address: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["address": address]
        // One notification per terminal: a newer one replaces the older.
        let request = UNNotificationRequest(identifier: "herdr-\(address)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            Log.write("notify \(address) \"\(title)\" error=\(error.map { "\($0)" } ?? "none")")
        }
    }

    /// Clears a terminal's notification once it no longer applies.
    func clear(address: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["herdr-\(address)"])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // A menu bar app counts as "in front" often; show banners anyway.
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let address = response.notification.request.content.userInfo["address"] as? String {
            DispatchQueue.main.async { self.onOpen?(address) }
        }
        completionHandler()
    }
}
