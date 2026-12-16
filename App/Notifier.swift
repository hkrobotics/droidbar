import AppKit
import os
import UserNotifications

/// Shows a Custom Command's failure as a user notification. Permission is requested on first
/// use; when notifications are denied or unavailable (common for an ad-hoc signed app), an alert
/// is shown instead.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private var registered = false

    func notify(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        if !registered {
            center.delegate = self
            registered = true
        }
        Task {
            do {
                guard try await center.requestAuthorization(options: [.alert]) else {
                    return fallback(title: title, body: body)
                }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            } catch {
                Logger.app.notice("notification unavailable: \(error.localizedDescription, privacy: .public)")
                fallback(title: title, body: body)
            }
        }
    }

    private func fallback(title: String, body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        NSApp.activate()
        alert.runModal()
    }

    /// Show banners even while the app happens to be active (for example with the Pair window open).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions
    {
        [.banner, .list]
    }
}
