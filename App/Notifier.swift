import AppKit
import DroidbarCore
import os
import UserNotifications

/// Shows user notifications: Droidbar's own messages (a Custom Command failed, Mirroring gave up)
/// and, with Notification Mirroring, a Device's notifications.
///
/// Permission is requested on first use. Droidbar's own messages fall back to an alert when
/// notifications are denied or unavailable; mirrored notifications are dropped instead, and the
/// Device's menu says how to allow them.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private var registered = false
    /// macOS does not allow Droidbar's notifications.
    private(set) var denied = false
    /// Called when `denied` changes, so the menu can show or hide its hint.
    var onPermissionChange: (() -> Void)?
    /// A mirrored notification was clicked: open that app in an App Window.
    var onMuteApp: ((DeviceID, String) -> Void)?
    var onOpenApp: ((DeviceID, String) -> Void)?

    nonisolated private static let deviceKey = "droidbarDevice"
    nonisolated private static let packageKey = "droidbarPackage"

    private func register() -> UNUserNotificationCenter {
        let center = UNUserNotificationCenter.current()
        if !registered {
            center.delegate = self
            let copy = UNNotificationAction(identifier: "copyCode", title: "Copy code", options: [.authenticationRequired])
            let mute = UNNotificationAction(identifier: "muteApp", title: "Mute on Mac", options: [.authenticationRequired])
            center.setNotificationCategories([
                UNNotificationCategory(identifier: "verification", actions: [copy, mute], intentIdentifiers: []),
                UNNotificationCategory(identifier: "mirrored", actions: [mute], intentIdentifiers: [])
            ])
            registered = true
        }
        return center
    }

    func notify(title: String, body: String) {
        let center = register()
        Task {
            do {
                guard try await center.requestAuthorization(options: [.alert]) else {
                    setDenied(true)
                    return fallback(title: title, body: body)
                }
                setDenied(false)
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

    /// Asks for permission now (when Notification Mirroring is switched on), so the prompt comes
    /// at a moment that explains it rather than with the first notification.
    func requestPermission() {
        let center = register()
        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            setDenied(!granted)
        }
    }

    /// Reads the current permission without prompting.
    func refreshPermission() {
        let center = register()
        Task {
            let settings = await center.notificationSettings()
            setDenied(settings.authorizationStatus == .denied)
        }
    }

    /// Shows a Device's notification: "<App> · <Device>", the notification's title as subtitle,
    /// its text as body. Its contents are never logged. Dropped when not allowed.
    func show(_ notification: MirroredNotification) {
        let center = register()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
                setDenied(true)
                return
            }
            setDenied(false)
            let content = UNMutableNotificationContent()
            content.title = notification.macTitle
            if let title = notification.title { content.subtitle = title }
            if let text = notification.text { content.body = text }
            content.categoryIdentifier = "mirrored"
            if oneTimeCode(content.subtitle + " " + content.body) != nil { content.categoryIdentifier = "verification" }
            content.sound = .default
            content.threadIdentifier = notification.deviceID + "|" + notification.package
            content.userInfo = [Self.deviceKey: notification.deviceID, Self.packageKey: notification.package]
            // The same Android notification updated replaces its Mac notification.
            let identifier = "mirror|\(notification.deviceID)|\(notification.key)"
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            } catch {
                Logger.app.notice("could not show a mirrored notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func setDenied(_ value: Bool) {
        guard denied != value else { return }
        denied = value
        onPermissionChange?()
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
        [.banner, .list, .sound]
    }

    /// A click on a mirrored notification opens its app in an App Window.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.actionIdentifier == "copyCode" {
            let content = response.notification.request.content
            guard let code = oneTimeCode(content.subtitle + " " + content.body) else { return }
            await MainActor.run {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
            }
            return
        }
        let info = response.notification.request.content.userInfo
        guard let device = info[Self.deviceKey] as? String, let package = info[Self.packageKey] as? String
        else { return }
        if response.actionIdentifier == "muteApp" {
            await MainActor.run { onMuteApp?(device, package) }
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            await MainActor.run { onOpenApp?(device, package) }
        }
    }
}
