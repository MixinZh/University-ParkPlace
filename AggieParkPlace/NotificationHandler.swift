import Foundation
import UserNotifications

private final class CompletionOnce<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let completion: (Value) -> Void

    init(_ completion: @escaping (Value) -> Void) {
        self.completion = completion
    }

    func call(_ value: Value) {
        let shouldComplete = lock.withLock {
            guard !completed else { return false }
            completed = true
            return true
        }
        if shouldComplete { completion(value) }
    }
}

final class NotificationResponseHandler: NSObject,
    UNUserNotificationCenterDelegate {
    private let router: GeofenceEventRouter
    private let scheduler: UNReminderNotificationScheduler
    private let settingsReader: NotificationSettingsReading
    private let diagnostics: OperationalDiagnosticsRecording
    private let onAcceptedOpen: () -> Void
    private let onDurableStateChanged: () -> Void

    init(
        router: GeofenceEventRouter,
        scheduler: UNReminderNotificationScheduler,
        settingsReader: NotificationSettingsReading,
        diagnostics: OperationalDiagnosticsRecording,
        onAcceptedOpen: @escaping () -> Void,
        onDurableStateChanged: @escaping () -> Void
    ) {
        self.router = router
        self.scheduler = scheduler
        self.settingsReader = settingsReader
        self.diagnostics = diagnostics
        self.onAcceptedOpen = onAcceptedOpen
        self.onDurableStateChanged = onDurableStateChanged
    }

    func registerCategories(on center: UNUserNotificationCenter) {
        let paid = UNNotificationAction(
            identifier: "PAY_MARK_PAID",
            title: "Paid",
            options: [.authenticationRequired]
        )
        let later = UNNotificationAction(
            identifier: "PAY_REMIND_LATER",
            title: "Remind me later",
            options: [.authenticationRequired]
        )
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: "PAY_DECIDE",
                actions: [paid, later],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: "PAY_OPEN",
                actions: [],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: "REPORT_ALERT",
                actions: [],
                intentIdentifiers: [],
                options: []
            )
        ])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (
            UNNotificationPresentationOptions
        ) -> Void
    ) {
        let completion = CompletionOnce<UNNotificationPresentationOptions>(
            completionHandler
        )
        settingsReader.snapshot { settings in
            let assessment = NotificationDeliveryPolicy.assess(settings)
            guard assessment.canPresentVisibly else {
                completion.call([])
                return
            }
            var options: UNNotificationPresentationOptions = [.banner, .list]
            if settings.sound == .enabled { options.insert(.sound) }
            completion.call(options)
        }
        _ = center
        _ = notification
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let completion = CompletionOnce<Void> { _ in completionHandler() }
        let request = response.notification.request
        let context = ReminderNotificationMetadata.decode(
            userInfo: request.content.userInfo,
            requestID: request.identifier
        )
        let disposition = ReminderNotificationResponsePolicy.classify(
            requestIdentifier: request.identifier,
            categoryIdentifier: request.content.categoryIdentifier,
            actionIdentifier: response.actionIdentifier,
            context: context
        )

        switch disposition {
        case .stateNeutral:
            completion.call(())

        case .rejectMalformedReminder:
            diagnostics.recordReminderSuppression(.malformedActionMetadata)
            completion.call(())

        case .route(let action):
            guard let context else {
                diagnostics.recordReminderSuppression(.malformedActionMetadata)
                completion.call(())
                return
            }
            let finish: (ReminderActionResult) -> Void = { [self] result in
                guard result == .accepted else {
                    completion.call(())
                    return
                }
                scheduler.removeDelivered([request.identifier])
                onDurableStateChanged()
                if action == .open { onAcceptedOpen() }
                completion.call(())
            }
            switch action {
            case .paid:
                router.handleNotificationPaid(context, completion: finish)
            case .snooze:
                router.handleNotificationSnooze(context, completion: finish)
            case .open:
                router.handleNotificationOpen(context, completion: finish)
            }
        }
        _ = center
    }
}
