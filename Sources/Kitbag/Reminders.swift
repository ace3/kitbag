import Foundation
import UserNotifications

/// Notifications, which only an app bundle can have.
enum Reminders {
    private nonisolated static let terminalKey = "terminal"

    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
            let terminal = response.notification.request.content.userInfo[terminalKey] as? String
            await MainActor.run {
                if let terminal { return UUID(uuidString: terminal).map(KitbagApp.model.showTerminal) ?? () }
                KitbagApp.model.openWindow()
                KitbagApp.model.page = .vault
            }
        }

        nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }
    }

    private static let delegate = Delegate()
    private static let center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        return center
    }()

    /// Early, because a click on one can be what starts the app.
    static func prepare() { _ = center }

    static func ask() { Task { _ = try? await center?.requestAuthorization(options: [.alert]) } }

    /// The user said no to macOS, or turned them off later.
    static func areOff() async -> Bool { await center?.notificationSettings().authorizationStatus == .denied }

    static func show(title: String, text: String) {
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (title, text)
        center?.add(UNNotificationRequest(identifier: "locked", content: content, trigger: nil))
    }

    #if DEBUG
    /// Tests see here what would be shown.
    static var record: ((String) -> Void)?
    #endif

    /// From a program in a terminal. A click leads there. macOS asks the user the first time.
    static func show(title: String, subtitle: String, text: String, terminal: UUID) {
        #if DEBUG
        if let record { return record("notification: \(title) | \(subtitle) | \(text)") }
        #endif
        let content = UNMutableNotificationContent()
        (content.title, content.subtitle, content.body) = (title, subtitle, text)
        (content.threadIdentifier, content.userInfo) = (terminal.uuidString, [terminalKey: terminal.uuidString])
        Task {
            guard let center, (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            // It may have been seen while macOS asked.
            guard KitbagApp.model.terminals.sessions.first(where: { $0.id == terminal })?.hasNotice != false else { return }
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    static func remove(terminal: UUID) {
        Task {
            guard let center else { return }
            let old = await center.deliveredNotifications().filter { $0.request.content.threadIdentifier == terminal.uuidString }.map(\.request.identifier)
            center.removeDeliveredNotifications(withIdentifiers: old)
        }
    }
}
