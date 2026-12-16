import AppKit
import UserNotifications

/// Posts macOS notifications and opens the terminal when one is clicked.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Called with a terminal address when the person clicks a notification.
    var onOpen: ((String) -> Void)?
    /// Called with a terminal address and the text typed into a notification's Reply field.
    var onReply: ((String, String) -> Void)?

    /// Notifications that take a reply: only "Finished", where the agent waits
    /// for its next message. Blocked and error alerts never get one, so a reply
    /// can't answer a permission prompt.
    static let replyCategory = "herdr-reply"
    private static let replyAction = "herdr-reply-action"

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // No .foreground option: replying sends from the background and leaves
        // Herdr where it is.
        let reply = UNTextInputNotificationAction(
            identifier: Self.replyAction, title: "Reply", options: [],
            textInputButtonTitle: "Send", textInputPlaceholder: "Message the agent"
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.replyCategory, actions: [reply], intentIdentifiers: [], options: [])
        ])
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Log.write("notifications allowed=\(granted) error=\(error.map { "\($0)" } ?? "none")")
        }
    }

    /// How much an alert may interrupt.
    enum Urgency {
        /// Blocked or error: the agent can't go on without the person.
        /// Time sensitive, so it can break through a Focus that allows it.
        case needsYou
        /// A finished turn: worth a banner, not worth breaking a Focus.
        case finished
        /// Notes about the app's own actions ("Reply not sent").
        case info
    }

    /// Posts one alert for a terminal. Alerts from one space share a thread,
    /// so Notification Center stacks them by project.
    func post(title: String, subtitle: String? = nil, body: String, address: String,
              thread: String? = nil, urgency: Urgency = .info, category: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = subtitle }
        content.body = body
        content.sound = .default
        content.userInfo = ["address": address]
        if let thread { content.threadIdentifier = thread }
        if let category { content.categoryIdentifier = category }
        switch urgency {
        case .needsYou:
            content.interruptionLevel = .timeSensitive
            content.relevanceScore = 1
        case .finished:
            content.interruptionLevel = .active
            content.relevanceScore = 0.6
        case .info:
            content.interruptionLevel = .active
            content.relevanceScore = 0.3
        }
        // One notification per terminal: a newer one replaces the older.
        let request = UNNotificationRequest(identifier: "herdr-\(address)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            Log.write("notify \(address) \"\(title)\" \"\(subtitle ?? "")\" error=\(error.map { "\($0)" } ?? "none")")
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
        // Return at once: a send can take up to a minute and runs on its own.
        defer { completionHandler() }
        guard let address = response.notification.request.content.userInfo["address"] as? String else { return }
        Log.write("notification clicked \(address) action=\(response.actionIdentifier)")
        switch response.actionIdentifier {
        case Self.replyAction:
            guard let text = (response as? UNTextInputNotificationResponse)?.userText else { return }
            DispatchQueue.main.async { self.onReply?(address, text) }
        case UNNotificationDefaultActionIdentifier:
            DispatchQueue.main.async { self.onOpen?(address) }
        default:
            // Dismissed: nothing to do.
            break
        }
    }
}
