import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("LocationLifecyclePlannerTests")
struct LocationLifecyclePlannerTests {
    @Test
    func backgroundLocationLaunchRestartsAndReconcilesWithoutPrompting() {
        let plan = LocationLifecyclePlanner.plan(
            context: .backgroundLocation,
            authorization: .always,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )

        #expect(!plan.requestWhenInUse)
        #expect(!plan.requestAlwaysUpgrade)
        #expect(plan.startSignificantChanges)
        #expect(plan.reconcilePersistentRegions)
        #expect(plan.requestRegionStates)
        #expect(!plan.startForegroundFixBurst)
        #expect(!LaunchPromptPolicy.allowsNotificationAuthorizationRequest(context: .backgroundLocation))
    }

    @Test
    func everyBackgroundAuthorizationStateIsLocationAndNotificationPromptFree() {
        let states: [LocationAuthorization] = [
            .notDetermined, .whenInUse, .always, .denied, .restricted
        ]

        for authorization in states {
            let plan = LocationLifecyclePlanner.plan(
                context: .backgroundLocation,
                authorization: authorization,
                regionMonitoringAvailable: true,
                significantChangesAvailable: true
            )
            #expect(!plan.requestWhenInUse)
            #expect(!plan.requestAlwaysUpgrade)
        }
        #expect(!LaunchPromptPolicy.allowsNotificationAuthorizationRequest(context: .backgroundLocation))
        #expect(LaunchPromptPolicy.allowsNotificationAuthorizationRequest(context: .foreground))
    }

    @Test
    func restrictedStopsServicesWithoutSettingsPromise() {
        let plan = LocationLifecyclePlanner.plan(
            context: .foreground,
            authorization: .restricted,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )

        #expect(plan.stopAllServices)
        #expect(!plan.offerSettingsRepair)
    }

    @Test
    func deniedOffersSettingsRepairOnlyInForeground() {
        let foreground = LocationLifecyclePlanner.plan(
            context: .foreground,
            authorization: .denied,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )
        let background = LocationLifecyclePlanner.plan(
            context: .backgroundLocation,
            authorization: .denied,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )

        #expect(foreground.stopAllServices)
        #expect(foreground.offerSettingsRepair)
        #expect(background.stopAllServices)
        #expect(!background.offerSettingsRepair)
    }

    @Test
    func lifecycleAvailabilityMatrixSuppressesUnavailableOperations() {
        let plan = LocationLifecyclePlanner.plan(
            context: .backgroundLocation,
            authorization: .always,
            regionMonitoringAvailable: false,
            significantChangesAvailable: false
        )

        #expect(!plan.startSignificantChanges)
        #expect(!plan.reconcilePersistentRegions)
        #expect(!plan.requestRegionStates)
        #expect(!plan.refreshRegions)

        let foregroundPlan = LocationLifecyclePlanner.plan(
            context: .foreground,
            authorization: .always,
            regionMonitoringAvailable: false,
            significantChangesAvailable: true
        )
        let spy = LocationLifecycleActionSpy()
        LocationLifecycleExecutor.execute(foregroundPlan, using: spy)

        #expect(foregroundPlan.startForegroundFixBurst)
        #expect(foregroundPlan.reportRegionMonitoringUnavailable)
        #expect(!foregroundPlan.refreshRegions)
        #expect(!spy.actions.contains(.reconcilePersistentRegions))
        #expect(!spy.actions.contains(.requestRegionStates))
        #expect(!spy.actions.contains(.refreshRegions))
        #expect(spy.actions.contains(.reportRegionMonitoringUnavailable))
    }

    @Test
    func authorizationDowngradeActivelyStopsSignificantAndPrecisionServices() {
        let plan = LocationLifecyclePlanner.plan(
            context: .foreground,
            authorization: .whenInUse,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )
        let spy = LocationLifecycleActionSpy()

        LocationLifecycleExecutor.execute(plan, using: spy)

        #expect(spy.actions.prefix(2) == [.stopSignificantChanges, .stopPrecisionMode])
        #expect(spy.actions.contains(.requestAlwaysUpgrade))
        #expect(spy.actions.contains(.reconcilePersistentRegions))
        #expect(spy.actions.contains(.requestRegionStates))
        #expect(spy.actions.contains(.startForegroundFixBurst))
    }

    @Test
    func farAwayInvalidationRejectsOutstandingDynamicSearchAndOnlyCurrentCanClearState() {
        let gate = DynamicSearchGate()
        let staleGeneration = gate.beginSearch()
        gate.invalidate()

        #expect(!gate.accepts(staleGeneration))
        #expect(!gate.completeIfCurrent(staleGeneration))

        let currentGeneration = gate.beginSearch()
        #expect(gate.accepts(currentGeneration))
        #expect(gate.isSearching)
        #expect(gate.completeIfCurrent(currentGeneration))
        #expect(!gate.isSearching)
        #expect(!gate.accepts(currentGeneration))
    }

    @Test
    func backgroundExecutorPerformsExactRecoveryWithoutPermissionActions() {
        let plan = LocationLifecyclePlanner.plan(
            context: .backgroundLocation,
            authorization: .always,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )
        let spy = LocationLifecycleActionSpy()

        LocationLifecycleExecutor.execute(plan, using: spy)

        #expect(
            spy.actions == [
                .startSignificantChanges,
                .reconcilePersistentRegions,
                .requestRegionStates
            ]
        )
        #expect(!spy.actions.contains(.requestWhenInUse))
        #expect(!spy.actions.contains(.requestAlwaysUpgrade))
    }

    @Test
    func foregroundLifecycleSeparatesFixBurstFromRegionRefresh() {
        let plan = LocationLifecyclePlanner.plan(
            context: .foreground,
            authorization: .always,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )
        let spy = LocationLifecycleActionSpy()

        LocationLifecycleExecutor.execute(plan, using: spy)

        #expect(plan.startForegroundFixBurst)
        #expect(plan.refreshRegions)
        #expect(spy.actions.contains(.startForegroundFixBurst))
        #expect(spy.actions.contains(.refreshRegions))
    }

    @Test
    func lifecycleContextResolverSeparatesLaunchProvenanceFromTransientAppState() {
        #expect(
            LocationLaunchContextResolver.resolve(
                event: .regionCallback,
                backgroundRecoveryOnly: false,
                applicationState: .background
            ) == .backgroundLocation
        )
        #expect(
            LocationLaunchContextResolver.resolve(
                event: .authorizationChanged,
                backgroundRecoveryOnly: false,
                applicationState: .inactive
            ) == .foreground
        )
        #expect(
            LocationLaunchContextResolver.resolve(
                event: .authorizationChanged,
                backgroundRecoveryOnly: true,
                applicationState: .inactive
            ) == .backgroundLocation
        )
        #expect(
            LocationLaunchContextResolver.resolve(
                event: .userInterfaceAppeared,
                backgroundRecoveryOnly: true,
                applicationState: .inactive
            ) == .foreground
        )
        #expect(
            LocationLaunchContextResolver.resolve(
                event: .userInterfaceAppeared,
                backgroundRecoveryOnly: true,
                applicationState: .background
            ) == .backgroundLocation
        )
    }

    @Test
    func notificationAuthorizationGateDefersBackgroundAndDeduplicatesForegroundRequests() {
        let gate = NotificationAuthorizationRequestGate()

        #expect(!gate.beginIfAllowed(context: .backgroundLocation))
        #expect(gate.beginIfAllowed(context: .foreground))
        #expect(!gate.beginIfAllowed(context: .foreground))

        gate.finish()
        #expect(gate.beginIfAllowed(context: .foreground))
    }
}

private final class LocationLifecycleActionSpy: LocationLifecycleActionApplying {
    private(set) var actions: [LocationLifecycleAction] = []

    func apply(_ action: LocationLifecycleAction) {
        actions.append(action)
    }
}
