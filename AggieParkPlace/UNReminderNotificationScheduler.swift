import Foundation
import UserNotifications

enum NotificationContentDeliveryConfigurator {
    static func configure(
        _ content: UNMutableNotificationContent,
        settings: NotificationSettingsSnapshot,
        preferredSound: UNNotificationSound? = .default
    ) {
        content.sound = settings.sound == .enabled ? preferredSound : nil
        if #available(iOS 15.0, *) {
            content.interruptionLevel = settings.timeSensitive == .enabled
                ? .timeSensitive
                : .active
        }
    }
}

final class UNReminderNotificationScheduler: ReminderNotificationScheduling,
    EnforcementAlertPresenting {
    private enum SchedulerError: Error {
        case notVisiblyDeliverable
        case cancelled
    }

    private let center: UNUserNotificationCenter
    private let settingsReader: NotificationSettingsReading
    private let diagnostics: OperationalDiagnosticsRecording
    private let submissions = NotificationSubmissionCoordinator()
    private let activityLock = NSLock()
    private var activeSubmissionIDs = Set<String>()
    private var cancelledSubmissionIDs = Set<String>()

    init(
        center: UNUserNotificationCenter = .current(),
        settingsReader: NotificationSettingsReading? = nil,
        diagnostics: OperationalDiagnosticsRecording
    ) {
        self.center = center
        self.settingsReader = settingsReader
            ?? NotificationDeliveryAdapter(center: center)
        self.diagnostics = diagnostics
    }

    func prepare(_ identifier: String) {
        activityLock.withLock {
            activeSubmissionIDs.insert(identifier)
            cancelledSubmissionIDs.remove(identifier)
        }
        submissions.register(identifier)
    }

    func preflight(completion: @escaping (Result<Void, Error>) -> Void) {
        let observedAt = Date()
        settingsReader.snapshot { [weak self] settings in
            guard let self else {
                completion(.failure(SchedulerError.cancelled))
                return
            }
            self.diagnostics.recordNotificationAssessment(
                settings,
                observedAt: observedAt
            )
            let assessment = NotificationDeliveryPolicy.assess(settings)
            guard assessment.canSchedule, assessment.canPresentVisibly else {
                completion(.failure(SchedulerError.notVisiblyDeliverable))
                return
            }
            completion(.success(()))
        }
    }

    func schedule(
        _ request: ReminderNotificationRequest,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let attemptedAt = Date()
        settingsReader.snapshot { [weak self] settings in
            guard let self else {
                completion(.failure(SchedulerError.cancelled))
                return
            }
            self.diagnostics.recordNotificationAssessment(
                settings,
                observedAt: attemptedAt
            )
            let assessment = NotificationDeliveryPolicy.assess(settings)
            guard assessment.canSchedule, assessment.canPresentVisibly else {
                self.submissions.discard(request.identifier)
                self.finishSubmission(request.identifier)
                self.recordSchedule(
                    context: .reminder,
                    settings: settings,
                    addErrorOccurred: false,
                    attemptedAt: attemptedAt
                )
                completion(.failure(SchedulerError.notVisiblyDeliverable))
                return
            }
            guard let triggerDate = ReminderTriggerDatePolicy.safelyFutureDate(
                requested: request.deliveryDate,
                observedAt: Date(),
                expiresAt: request.expiresAt
            ) else {
                self.submissions.discard(request.identifier)
                self.finishSubmission(request.identifier)
                self.recordSchedule(
                    context: .reminder,
                    settings: settings,
                    addErrorOccurred: true,
                    attemptedAt: attemptedAt
                )
                completion(.failure(SchedulerError.cancelled))
                return
            }

            let content = UNMutableNotificationContent()
            content.title = request.title
            content.body = request.body
            content.categoryIdentifier = request.categoryIdentifier
            content.userInfo = ReminderNotificationMetadata.encode(request.context)
            NotificationContentDeliveryConfigurator.configure(
                content,
                settings: settings
            )
            let systemRequest = UNNotificationRequest(
                identifier: request.identifier,
                content: content,
                trigger: Self.absoluteTrigger(for: triggerDate)
            )
            let submitted = self.submissions.submitIfRegistered(request.identifier) {
                self.center.add(systemRequest) { error in
                    if self.finishSubmission(request.identifier) {
                        self.center.removePendingNotificationRequests(
                            withIdentifiers: [request.identifier]
                        )
                        self.center.removeDeliveredNotifications(
                            withIdentifiers: [request.identifier]
                        )
                    }
                    self.recordSchedule(
                        context: .reminder,
                        settings: settings,
                        addErrorOccurred: error != nil,
                        attemptedAt: attemptedAt
                    )
                    if let error {
                        completion(.failure(error))
                    } else {
                        completion(.success(()))
                    }
                }
            }
            if !submitted {
                self.finishSubmission(request.identifier)
                completion(.failure(SchedulerError.cancelled))
            }
        }
    }

    func cancelPending(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        activityLock.withLock {
            for identifier in identifiers
                where activeSubmissionIDs.contains(identifier) {
                cancelledSubmissionIDs.insert(identifier)
            }
        }
        submissions.cancel(identifiers) {
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
        }
    }

    func removeDelivered(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func notifyEnforcementReport(count: Int) {
        guard count > 0 else { return }
        let body = count == 1
            ? "A driver reported parking enforcement near you."
            : "\(count) drivers reported parking enforcement near you."
        scheduleUtilityNotification(
            identifier: "report.\(UUID().uuidString)",
            title: "Enforcement reported nearby",
            body: body,
            categoryIdentifier: "REPORT_ALERT",
            context: .enforcement,
            deliveryDate: Date().addingTimeInterval(1)
        )
    }

    func scheduleDiagnosticTest(_ test: DiagnosticTestNotification) {
        scheduleUtilityNotification(
            identifier: test.identifier,
            title: test.title,
            body: test.body,
            categoryIdentifier: test.categoryIdentifier,
            context: nil,
            deliveryDate: Date().addingTimeInterval(test.delay),
            userInfo: test.userInfo
        )
    }

    private func scheduleUtilityNotification(
        identifier: String,
        title: String,
        body: String,
        categoryIdentifier: String,
        context: DiagnosticNotificationContext?,
        deliveryDate: Date,
        userInfo: [AnyHashable: Any] = [:]
    ) {
        let attemptedAt = Date()
        prepare(identifier)
        settingsReader.snapshot { [weak self] settings in
            guard let self else { return }
            self.diagnostics.recordNotificationAssessment(
                settings,
                observedAt: attemptedAt
            )
            let assessment = NotificationDeliveryPolicy.assess(settings)
            guard assessment.canSchedule, assessment.canPresentVisibly else {
                self.submissions.discard(identifier)
                self.finishSubmission(identifier)
                if let context {
                    self.recordSchedule(
                        context: context,
                        settings: settings,
                        addErrorOccurred: false,
                        attemptedAt: attemptedAt
                    )
                }
                return
            }
            guard let triggerDate = ReminderTriggerDatePolicy.safelyFutureDate(
                requested: deliveryDate,
                observedAt: Date(),
                expiresAt: nil
            ) else {
                self.submissions.discard(identifier)
                self.finishSubmission(identifier)
                return
            }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = categoryIdentifier
            content.userInfo = userInfo
            NotificationContentDeliveryConfigurator.configure(
                content,
                settings: settings
            )
            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: Self.absoluteTrigger(for: triggerDate)
            )
            let submitted = self.submissions.submitIfRegistered(identifier) {
                self.center.add(request) { error in
                    if self.finishSubmission(identifier) {
                        self.center.removePendingNotificationRequests(
                            withIdentifiers: [identifier]
                        )
                        self.center.removeDeliveredNotifications(
                            withIdentifiers: [identifier]
                        )
                    }
                    if let context {
                        self.recordSchedule(
                            context: context,
                            settings: settings,
                            addErrorOccurred: error != nil,
                            attemptedAt: attemptedAt
                        )
                    }
                }
            }
            if !submitted {
                self.finishSubmission(identifier)
            }
        }
    }

    private func recordSchedule(
        context: DiagnosticNotificationContext,
        settings: NotificationSettingsSnapshot,
        addErrorOccurred: Bool,
        attemptedAt: Date
    ) {
        diagnostics.recordNotificationSchedule(
            context: context,
            result: DiagnosticScheduleOutcomePolicy.classify(
                settings: settings,
                addErrorOccurred: addErrorOccurred
            ),
            attemptedAt: attemptedAt
        )
    }

    @discardableResult
    private func finishSubmission(_ identifier: String) -> Bool {
        activityLock.withLock {
            activeSubmissionIDs.remove(identifier)
            return cancelledSubmissionIDs.remove(identifier) != nil
        }
    }

    private static func absoluteTrigger(
        for deliveryDate: Date
    ) -> UNCalendarNotificationTrigger {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        var components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: deliveryDate
        )
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        return UNCalendarNotificationTrigger(
            dateMatching: components,
            repeats: false
        )
    }
}
