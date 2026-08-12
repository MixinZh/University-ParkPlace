import Foundation
import Testing

@Suite("ReminderAppIntegrationContractTests")
struct ReminderAppIntegrationContractTests {
    @Test
    func compositionHasOneInjectedRouterAndNoLegacySingleton() throws {
        let app = try source("AggieParkPlaceApp.swift")
        let services = try source("AggieParkPlace/AppReminderServices.swift")
        let scheduler = try source("AggieParkPlace/UNReminderNotificationScheduler.swift")
        let responses = try source("AggieParkPlace/NotificationHandler.swift")

        #expect(!app.contains("LegacyGeofenceEventRouter"))
        #expect(!app.contains("final class NotificationHandler"))
        #expect(services.contains("let router: GeofenceEventRouter"))
        #expect(services.contains("router: router"))
        #expect(!scheduler.contains("GeofenceEventRouter"))
        #expect(responses.contains("private let router: GeofenceEventRouter"))
    }

    @Test
    func schedulerUsesAbsolutePacificTriggersAndExactMetadata() throws {
        let scheduler = try source("AggieParkPlace/UNReminderNotificationScheduler.swift")
        #expect(scheduler.contains("America/Los_Angeles"))
        #expect(scheduler.contains("UNCalendarNotificationTrigger"))
        #expect(!scheduler.contains("UNTimeIntervalNotificationTrigger"))
        #expect(scheduler.contains("ReminderNotificationMetadata.encode(request.context)"))
        #expect(scheduler.contains("NotificationSubmissionCoordinator"))
        #expect(scheduler.contains("EnforcementAlertPresenting"))
    }

    @Test
    func responseHandlerClassifiesBeforeRouterOrDeliveredMutation() throws {
        let responses = try source("AggieParkPlace/NotificationHandler.swift")
        let classify = try #require(
            responses.range(of: "ReminderNotificationResponsePolicy.classify")
        )
        let route = try #require(responses.range(of: "switch disposition"))
        let removal = try #require(responses.range(of: "removeDelivered"))

        #expect(classify.lowerBound < route.lowerBound)
        #expect(route.lowerBound < removal.lowerBound)
        #expect(responses.contains("CompletionOnce"))
        #expect(responses.contains(".malformedActionMetadata"))
        #expect(!responses.contains("localizedDescription"))
        #expect(!responses.contains("print("))
    }

    @Test
    func lockScreenStateMutationsRequireDeviceAuthentication() throws {
        let responses = try source("AggieParkPlace/NotificationHandler.swift")
        let paidAction = try segment(
            responses,
            from: "let paid = UNNotificationAction(",
            to: "let later = UNNotificationAction("
        )
        let snoozeAction = try segment(
            responses,
            from: "let later = UNNotificationAction(",
            to: "center.setNotificationCategories"
        )

        #expect(paidAction.contains("options: [.authenticationRequired]"))
        #expect(snoozeAction.contains("options: [.authenticationRequired]"))
    }

    @Test
    func lifecycleRoutesCleanupBeforeBackgroundLocationRecovery() throws {
        let app = try source("AggieParkPlaceApp.swift")
        let background = try #require(
            app.range(of: "handleLifecycleEntry(.backgroundLocationLaunch)")
        )
        let recovery = try #require(
            app.range(of: "geoManager.resumeForBackgroundLocationLaunch()")
        )
        #expect(background.lowerBound < recovery.lowerBound)
        #expect(app.contains("handleLifecycleEntry(.applicationLaunch)"))
        #expect(app.contains("handleLifecycleEntry(.foreground)"))
        #expect(app.contains("handleLifecycleEntry(.significantTimeChange)"))
    }

    @Test
    func userInterfaceReadsDurableStateAfterEveryActionCompletion() throws {
        let app = try source("AggieParkPlaceApp.swift")
        #expect(app.contains("handleUserMarkedPaid { [weak self] _ in"))
        #expect(app.contains("handleUserSnooze { [weak self] _ in"))
        #expect(!app.contains("self.paidToday = true"))
        #expect(!app.contains("handleUserSnooze(requestID:"))
    }

    @Test
    func geofenceCallbacksRequireTwentySecondArrivalConfirmationBeforeRouting() throws {
        let app = try source("AggieParkPlaceApp.swift")
        let didDetermine = try segment(
            app,
            from: "didDetermineState state: CLRegionState",
            to: "func locationManager(_ manager: CLLocationManager, didEnterRegion"
        )
        let didEnter = try segment(
            app,
            from: "func locationManager(_ manager: CLLocationManager, didEnterRegion",
            to: "// Detect when the user leaves a parking lot"
        )
        let didUpdate = try segment(
            app,
            from: "func locationManager(_ manager: CLLocationManager, didUpdateLocations",
            to: "private func nearestRegionDistance"
        )
        let confirmedPreflight = try segment(
            app,
            from: "private func preflightConfirmedParkingArrival()",
            to: "// Make the initializer private"
        )

        #expect(!didDetermine.contains("preflightParkingRegionEvent"))
        #expect(!didEnter.contains("preflightParkingRegionEvent"))
        #expect(didDetermine.contains("beginArrivalConfirmation"))
        #expect(didEnter.contains("beginArrivalConfirmation"))
        #expect(didUpdate.contains("ArrivalLocationObservation("))
        #expect(didUpdate.contains("consumeArrivalObservation"))
        #expect(app.contains("ProcessInfo.processInfo.systemUptime"))
        #expect(app.contains("case .confirmed:"))
        #expect(confirmedPreflight.contains("router.handleRegionEnter"))
        #expect(app.components(separatedBy: "router.handleRegionEnter").count - 1 == 1)
        #expect(!app.contains("router.handleRegionInside"))
        #expect(!app.contains("activatePayFlowIfAlreadyInsideLot"))
        #expect(app.contains("distanceFilter = kCLDistanceFilterNone"))
        #expect(app.contains("text: geo.isConfirmingArrival"))
        #expect(app.contains("Confirming that you parked…"))
        #expect(app.contains("case .arrivalConfirmation(_, let state):"))
    }

    @Test
    func defaultsAdapterIsThinAndUsesTheCoreTransactionalStore() throws {
        let store = try source("AggieParkPlace/ReminderChainStore.swift")
        #expect(store.contains("UserDefaultsReminderKeyValuePersistence"))
        #expect(store.contains("ReminderChainStore("))
        #expect(store.contains("persistence: UserDefaultsReminderKeyValuePersistence"))
        #expect(!store.contains("router.chain.v1"))
    }

    @Test
    func midnightSensitiveMutationsSampleTimeInsideTheRouterLock() throws {
        let engine = try source("Sources/AggieParkPlaceCore/ReminderEngine.swift")
        for method in [
            try segment(
                engine,
                from: "func handleNotificationSnooze(",
                to: "func handleLifecycleEntry("
            ),
            try segment(
                engine,
                from: "func reconcileDayBoundary()",
                to: "private func handlePaid("
            ),
            try segment(
                engine,
                from: "private func handlePaid(",
                to: "private func handleActionCandidateCompletion("
            ),
            try segment(
                engine,
                from: "private func startChainIfEligible()",
                to: "private func runPreflight("
            )
        ] {
            let mutationLock = try #require(method.range(of: "lock.withLock {"))
            let timeSample = try #require(
                method.range(
                    of: "clock.now",
                    range: mutationLock.lowerBound..<method.endIndex
                )
            )
            #expect(mutationLock.lowerBound < timeSample.lowerBound)
        }
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(path),
            encoding: .utf8
        )
    }

    private func segment(
        _ source: String,
        from start: String,
        to end: String
    ) throws -> Substring {
        let startRange = try #require(source.range(of: start))
        let endRange = try #require(
            source.range(
                of: end,
                range: startRange.upperBound..<source.endIndex
            )
        )
        return source[startRange.lowerBound..<endRange.lowerBound]
    }
}
