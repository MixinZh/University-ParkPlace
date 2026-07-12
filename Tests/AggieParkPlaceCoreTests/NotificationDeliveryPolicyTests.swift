import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("NotificationDeliveryPolicyTests")
struct NotificationDeliveryPolicyTests {
    @Test
    func fullyEnabledSettingsAreReady() {
        let result = NotificationDeliveryPolicy.assess(.fullyEnabled)

        #expect(result.canSchedule)
        #expect(result.canPresentVisibly)
        #expect(result.canInterruptImmediately)
        #expect(result.limitations.isEmpty)
    }

    @Test
    func authorizedButHiddenDestinationsAreNotVisible() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.alert = .disabled
        settings.lockScreen = .disabled
        settings.notificationCenter = .disabled

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canSchedule)
        #expect(!result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(result.limitations.contains(.noVisibleDestination))
    }

    @Test
    func deniedAuthorizationCannotScheduleOrPresent() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.authorization = .denied

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(!result.canSchedule)
        #expect(!result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(result.limitations.contains(.notAuthorized))
    }

    @Test
    func alertDisabledButNotificationCenterEnabledIsVisibleNotInterruptive() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.alert = .disabled

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canSchedule)
        #expect(result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(result.limitations.contains(.alertsDisabled))
    }

    @Test
    func scheduledSummaryAndDisabledTimeSensitiveAreReported() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.scheduledDelivery = .enabled
        settings.timeSensitive = .disabled

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(Set(result.limitations) == Set([.scheduledSummary, .timeSensitiveDisabled]))
    }

    @Test
    func enabledTimeSensitiveDeliveryBypassesScheduledSummary() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.scheduledDelivery = .enabled

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canInterruptImmediately)
        #expect(!result.limitations.contains(.scheduledSummary))
    }

    @Test
    func provisionalAuthorizationIsNotClassifiedAsImmediate() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.authorization = .provisional

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canSchedule)
        #expect(result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(result.limitations.contains(.provisionalDelivery))
    }

    @Test
    func notDeterminedAuthorizationIsNotSchedulable() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.authorization = .notDetermined

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(!result.canSchedule)
        #expect(!result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(result.limitations == [.notAuthorized])
    }

    @Test
    func soundDisabledIsVisibleAndImmediateButReported() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.sound = .disabled

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canSchedule)
        #expect(result.canPresentVisibly)
        #expect(result.canInterruptImmediately)
        #expect(result.limitations == [.soundDisabled])
    }

    @Test
    func timeSensitiveDisabledWithoutSummaryUsesOrdinaryImmediateDelivery() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.timeSensitive = .disabled

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canSchedule)
        #expect(result.canPresentVisibly)
        #expect(result.canInterruptImmediately)
        #expect(result.limitations == [.timeSensitiveDisabled])
    }

    @Test
    func unsupportedTimeSensitiveWithSummaryCannotBypassSummary() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.scheduledDelivery = .enabled
        settings.timeSensitive = .unsupported

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canSchedule)
        #expect(result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(result.limitations == [.scheduledSummary])
        #expect(settings.timeSensitive == .unsupported)
    }

    @Test
    func lockScreenOnlyIsVisibleButNotImmediatelyInterruptive() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.alert = .disabled
        settings.notificationCenter = .disabled

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(result.limitations == [.alertsDisabled])
    }

    @Test
    func notificationCenterOnlyIsVisibleButNotImmediatelyInterruptive() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.alert = .disabled
        settings.lockScreen = .disabled

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canPresentVisibly)
        #expect(!result.canInterruptImmediately)
        #expect(result.limitations == [.alertsDisabled])
    }

    @Test
    func ephemeralAuthorizationCanScheduleAndPresent() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.authorization = .ephemeral

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(result.canSchedule)
        #expect(result.canPresentVisibly)
        #expect(result.canInterruptImmediately)
        #expect(result.limitations.isEmpty)
    }

    @Test
    func limitationsUseDeterministicDiagnosticOrder() {
        let settings = NotificationSettingsSnapshot(
            authorization: .provisional,
            alert: .disabled,
            lockScreen: .disabled,
            notificationCenter: .disabled,
            sound: .disabled,
            scheduledDelivery: .enabled,
            timeSensitive: .disabled
        )

        let result = NotificationDeliveryPolicy.assess(settings)

        #expect(
            result.limitations == [
                .provisionalDelivery,
                .noVisibleDestination,
                .alertsDisabled,
                .soundDisabled,
                .scheduledSummary,
                .timeSensitiveDisabled
            ]
        )
    }

    @Test
    func settingsSnapshotRoundTripsThroughCodableWithoutCollapsingUnsupported() throws {
        let original = NotificationSettingsSnapshot(
            authorization: .ephemeral,
            alert: .enabled,
            lockScreen: .unsupported,
            notificationCenter: .disabled,
            sound: .unsupported,
            scheduledDelivery: .enabled,
            timeSensitive: .unsupported
        )

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(NotificationSettingsSnapshot.self, from: encoded)

        #expect(decoded == original)
        #expect(decoded.lockScreen == .unsupported)
        #expect(decoded.timeSensitive == .unsupported)
    }

    @Test
    func cancellationBeforeDelayedSubmissionPreventsStaleAdd() {
        let coordinator = NotificationSubmissionCoordinator()
        var operations: [String] = []
        coordinator.register("t0")

        coordinator.cancel(["t0"]) {
            operations.append("remove")
        }
        let submitted = coordinator.submitIfRegistered("t0") {
            operations.append("add")
        }

        #expect(!submitted)
        #expect(operations == ["remove"])
    }

    @Test
    func submissionBeforeCancellationPreservesAddThenRemoveOrdering() {
        let coordinator = NotificationSubmissionCoordinator()
        var operations: [String] = []
        coordinator.register("t0")

        let submitted = coordinator.submitIfRegistered("t0") {
            operations.append("add")
        }
        coordinator.cancel(["t0"]) {
            operations.append("remove")
        }

        #expect(submitted)
        #expect(operations == ["add", "remove"])
    }

    @Test
    func discardedIneligibleSubmissionCannotAddLater() {
        let coordinator = NotificationSubmissionCoordinator()
        var didAdd = false
        coordinator.register("t0")

        coordinator.discard("t0")
        let submitted = coordinator.submitIfRegistered("t0") {
            didAdd = true
        }

        #expect(!submitted)
        #expect(!didAdd)
    }
}
