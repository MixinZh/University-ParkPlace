import Foundation
import UserNotifications

final class AppReminderServices {
    static let shared = AppReminderServices()

    let scheduler: UNReminderNotificationScheduler
    let router: GeofenceEventRouter
    let notificationResponses: NotificationResponseHandler

    private let center: UNUserNotificationCenter
    private let diagnostics: OperationalDiagnostics

    private init() {
        precondition(
            Thread.isMainThread,
            "AppReminderServices must be initialized on the main thread"
        )
        let center = UNUserNotificationCenter.current()
        let diagnostics = OperationalDiagnostics.shared
        let settingsReader = NotificationDeliveryAdapter(center: center)
        let scheduler = UNReminderNotificationScheduler(
            center: center,
            settingsReader: settingsReader,
            diagnostics: diagnostics
        )
        let router = GeofenceEventRouter(
            clock: SystemClock(),
            day: PacificParkingCalendar(),
            store: ReminderChainStoreFactory.make(),
            scheduler: scheduler,
            recordDiagnostic: diagnostics.record,
            onDurableStateChanged: { _ in
                DispatchQueue.main.async {
                    GeoManager.shared.syncPaidState()
                }
            }
        )
        self.center = center
        self.diagnostics = diagnostics
        self.scheduler = scheduler
        self.router = router
        notificationResponses = NotificationResponseHandler(
            router: router,
            scheduler: scheduler,
            settingsReader: settingsReader,
            diagnostics: diagnostics,
            onAcceptedOpen: {
                DispatchQueue.main.async {
                    GeoManager.shared.openAmp()
                }
            },
            onDurableStateChanged: {
                DispatchQueue.main.async {
                    GeoManager.shared.syncPaidState()
                }
            }
        )
    }

    func configure() {
        center.delegate = notificationResponses
        notificationResponses.registerCategories(on: center)
    }

    func handleLifecycleEntry(_ entry: ReminderLifecycleEntry) {
        router.handleLifecycleEntry(entry)
        publishDurableStage()
    }

    func publishDurableStage() {
        diagnostics.updateReminderStage(router.currentDiagnosticStage())
    }
}
