import Combine
import Foundation
import UserNotifications

protocol OperationalDiagnosticsRecording: AnyObject {
    var snapshot: DiagnosticSnapshot { get }
    func record(_ event: DiagnosticEvent)

    func recordRegionStart(role: RegionRole)
    func recordRegionEnter(role: RegionRole)
    func recordRegionInside(role: RegionRole)
    func recordRegionExit(role: RegionRole)
    func recordRegionFailure(
        role: RegionRole?,
        reason: DiagnosticRegionFailureReason
    )
    func recordLocationAccepted(ageSeconds: Double, accuracyMeters: Double)
    func recordLocationRejected(reason: DiagnosticLocationRejectionReason)
    func recordNotificationAssessment(
        _ settings: NotificationSettingsSnapshot,
        observedAt: Date
    )
    func recordNotificationSchedule(
        context: DiagnosticNotificationContext,
        result: DiagnosticScheduleResult,
        attemptedAt: Date
    )
    func recordReminderSuppression(_ reason: DiagnosticReminderSuppressionReason)
    func updateLocationAuthorization(
        _ authorization: DiagnosticLocationAuthorization,
        preciseLocationEnabled: Bool?
    )
    func updateRegionSummary(
        desired: DiagnosticRegionCounts,
        active: DiagnosticRegionCounts,
        obsoleteCount: Int,
        failedCount: Int,
        uncoveredSiteNames: [String],
        maximumRegionRadiusMeters: Double
    )
    func updateReminderStage(_ stage: DiagnosticReminderStage)
    func recordBackgroundLaunch(wasLocationLaunch: Bool)
    func sendTestNotification()
}

private final class UserDefaultsDiagnosticPersistence: DiagnosticDataPersisting {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    @discardableResult
    func persist(_ data: Data, forKey key: String) -> Bool {
        defaults.set(data, forKey: key)
        return defaults.data(forKey: key) == data
    }

    func removeData(forKey key: String) {
        defaults.removeObject(forKey: key)
    }
}

final class OperationalDiagnostics: ObservableObject, OperationalDiagnosticsRecording {
    static let shared = OperationalDiagnostics()

    @Published private(set) var snapshot = DiagnosticSnapshot()

    private let center: UNUserNotificationCenter
    private let settingsReader: NotificationSettingsReading
    private let publicationGate = DiagnosticPublicationGate()
    private var store: DiagnosticStore!

    init(
        defaults: UserDefaults = .standard,
        center: UNUserNotificationCenter = .current()
    ) {
        precondition(
            Thread.isMainThread,
            "OperationalDiagnostics must be initialized on the main thread"
        )
        self.center = center
        settingsReader = NotificationDeliveryAdapter(center: center)

        let persistence = UserDefaultsDiagnosticPersistence(defaults: defaults)
        store = DiagnosticStore(
            persistence: persistence,
            publicationQueue: .main,
            publish: { [weak self] next in
                guard let self,
                      self.publicationGate.accepts(revision: next.revision) else { return }
                dispatchPrecondition(condition: .onQueue(.main))
                self.snapshot = next
            }
        )
        snapshot = store.snapshot
        if snapshot.revision > 0 {
            _ = publicationGate.accepts(revision: snapshot.revision)
        }
    }

    func recordRegionStart(role: RegionRole) {
        record(.regionStart(date: Date(), role: role))
    }

    func recordRegionEnter(role: RegionRole) {
        record(.regionEnter(date: Date(), role: role))
    }

    func recordRegionInside(role: RegionRole) {
        record(.regionInside(date: Date(), role: role))
    }

    func recordRegionExit(role: RegionRole) {
        record(.regionExit(date: Date(), role: role))
    }

    func recordRegionFailure(
        role: RegionRole?,
        reason: DiagnosticRegionFailureReason
    ) {
        record(.regionFailure(date: Date(), role: role, reason: reason))
    }

    func recordLocationAccepted(ageSeconds: Double, accuracyMeters: Double) {
        record(
            .locationAccepted(
                date: Date(),
                ageSeconds: ageSeconds,
                accuracyMeters: accuracyMeters
            )
        )
    }

    func recordLocationRejected(reason: DiagnosticLocationRejectionReason) {
        record(.locationRejected(date: Date(), reason: reason))
    }

    func recordNotificationAssessment(
        _ settings: NotificationSettingsSnapshot,
        observedAt: Date = Date()
    ) {
        store.submit(.notificationAssessment(date: observedAt, settings: settings))
    }

    func recordNotificationSchedule(
        context: DiagnosticNotificationContext,
        result: DiagnosticScheduleResult,
        attemptedAt: Date = Date()
    ) {
        record(
            .notificationSchedule(
                date: attemptedAt,
                context: context,
                result: result
            )
        )
    }

    func recordReminderSuppression(_ reason: DiagnosticReminderSuppressionReason) {
        record(.reminderSuppression(date: Date(), reason: reason))
    }

    func updateLocationAuthorization(
        _ authorization: DiagnosticLocationAuthorization,
        preciseLocationEnabled: Bool?
    ) {
        store.submit(
            .locationAuthorization(
                authorization,
                preciseLocationEnabled: preciseLocationEnabled
            )
        )
    }

    func updateRegionSummary(
        desired: DiagnosticRegionCounts,
        active: DiagnosticRegionCounts,
        obsoleteCount: Int,
        failedCount: Int,
        uncoveredSiteNames: [String],
        maximumRegionRadiusMeters: Double
    ) {
        store.submit(
            .regionSummary(
                desired: desired,
                active: active,
                obsoleteCount: obsoleteCount,
                failedCount: failedCount,
                uncoveredSiteNames: uncoveredSiteNames,
                maximumRegionRadiusMeters: maximumRegionRadiusMeters
            )
        )
    }

    func updateReminderStage(_ stage: DiagnosticReminderStage) {
        store.submit(.reminderState(stage: stage))
    }

    func recordBackgroundLaunch(wasLocationLaunch: Bool) {
        record(
            .backgroundLaunch(
                date: Date(),
                wasLocationLaunch: wasLocationLaunch
            )
        )
    }

    func sendTestNotification() {
        let test = DiagnosticTestNotificationFactory.make()
        let attemptedAt = Date()
        settingsReader.snapshot { [weak self] settings in
            guard let self else { return }
            self.recordNotificationAssessment(settings, observedAt: attemptedAt)
            let preflight = DiagnosticScheduleOutcomePolicy.classify(
                settings: settings,
                addErrorOccurred: false
            )
            guard preflight == .scheduled else {
                self.recordDiagnosticTestSchedule(
                    preflight,
                    attemptedAt: attemptedAt
                )
                return
            }

            let content = UNMutableNotificationContent()
            content.title = test.title
            content.body = test.body
            content.categoryIdentifier = test.categoryIdentifier
            content.userInfo = test.userInfo
            NotificationContentDeliveryConfigurator.configure(
                content,
                settings: settings,
                preferredSound: .default
            )

            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: test.delay,
                repeats: false
            )
            let request = UNNotificationRequest(
                identifier: test.identifier,
                content: content,
                trigger: trigger
            )
            self.center.add(request) { [weak self] error in
                self?.recordDiagnosticTestSchedule(
                    DiagnosticScheduleOutcomePolicy.classify(
                        settings: settings,
                        addErrorOccurred: error != nil
                    ),
                    attemptedAt: attemptedAt
                )
            }
        }
    }

    func record(_ event: DiagnosticEvent) {
        store.submit(.record(event))
    }

    private func recordDiagnosticTestSchedule(
        _ result: DiagnosticScheduleResult,
        attemptedAt: Date
    ) {
        record(.diagnosticTestSchedule(date: attemptedAt, result: result))
    }
}
