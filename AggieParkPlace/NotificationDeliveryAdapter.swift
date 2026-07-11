import Foundation
import UserNotifications

protocol NotificationSettingsReading {
    func snapshot(
        completion: @escaping (NotificationSettingsSnapshot) -> Void
    )
}

final class NotificationDeliveryAdapter: NotificationSettingsReading {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func snapshot(
        completion: @escaping (NotificationSettingsSnapshot) -> Void
    ) {
        center.getNotificationSettings { settings in
            let snapshot = NotificationSettingsSnapshot(
                authorization: Self.authorization(from: settings.authorizationStatus),
                alert: Self.toggle(from: settings.alertSetting),
                lockScreen: Self.toggle(from: settings.lockScreenSetting),
                notificationCenter: Self.toggle(from: settings.notificationCenterSetting),
                sound: Self.toggle(from: settings.soundSetting),
                scheduledDelivery: Self.scheduledDelivery(from: settings),
                timeSensitive: Self.timeSensitive(from: settings)
            )

            // UNUserNotificationCenter does not document a callback queue.
            // Always hop asynchronously, even if it happened to call us on
            // main, so every adapter consumer gets one predictable contract.
            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    private static func authorization(
        from status: UNAuthorizationStatus
    ) -> NotificationAuthorization {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .authorized:
            return .authorized
        case .provisional:
            return .provisional
        case .ephemeral:
            return .ephemeral
        @unknown default:
            // Unknown authorization states must never be assumed schedulable.
            return .denied
        }
    }

    private static func toggle(
        from setting: UNNotificationSetting
    ) -> NotificationToggle {
        switch setting {
        case .notSupported:
            return .unsupported
        case .disabled:
            return .disabled
        case .enabled:
            return .enabled
        @unknown default:
            return .unsupported
        }
    }

    private static func scheduledDelivery(
        from settings: UNNotificationSettings
    ) -> NotificationToggle {
        if #available(iOS 15.0, macOS 12.0, *) {
            return toggle(from: settings.scheduledDeliverySetting)
        }
        return .unsupported
    }

    private static func timeSensitive(
        from settings: UNNotificationSettings
    ) -> NotificationToggle {
        if #available(iOS 15.0, macOS 12.0, *) {
            return toggle(from: settings.timeSensitiveSetting)
        }
        return .unsupported
    }
}
