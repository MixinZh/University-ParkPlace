import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ReminderTriggerDatePolicyTests")
struct ReminderTriggerDatePolicyTests {
    @Test
    func futureRequestIsRoundedUpAndNeverMovedEarlier() throws {
        let now = ReminderFixture.parse("2026-07-10T10:00:00-07:00")
        let requested = now.addingTimeInterval(10.25)
        let candidate = try #require(
            ReminderTriggerDatePolicy.safelyFutureDate(
                requested: requested,
                observedAt: now,
                expiresAt: now.addingTimeInterval(60)
            )
        )
        #expect(candidate >= requested)
        #expect(candidate.timeIntervalSince1970.rounded(.down) == candidate.timeIntervalSince1970)
    }

    @Test
    func delayedPreparationRebasesPastRequestToSafeFutureWholeSecond() throws {
        let now = ReminderFixture.parse("2026-07-10T10:05:00-07:00")
        let requested = ReminderFixture.parse("2026-07-10T10:00:01-07:00")
        let candidate = try #require(
            ReminderTriggerDatePolicy.safelyFutureDate(
                requested: requested,
                observedAt: now.addingTimeInterval(0.2),
                expiresAt: ReminderFixture.parse("2026-07-11T00:00:00-07:00")
            )
        )
        #expect(candidate > now.addingTimeInterval(1))
        #expect(candidate < ReminderFixture.parse("2026-07-11T00:00:00-07:00"))
    }

    @Test
    func wholeSecondSafetyNeverCrossesCapturedPacificBoundary() {
        let expiry = ReminderFixture.parse("2026-07-11T00:00:00-07:00")
        let requested = ReminderFixture.parse("2026-07-10T23:59:59-07:00")

        #expect(
            ReminderTriggerDatePolicy.safelyFutureDate(
                requested: requested,
                observedAt: ReminderFixture.parse("2026-07-10T23:59:58-07:00"),
                expiresAt: expiry
            ) == requested
        )
        #expect(
            ReminderTriggerDatePolicy.safelyFutureDate(
                requested: requested,
                observedAt: ReminderFixture.parse("2026-07-10T23:59:58-07:00")
                    .addingTimeInterval(0.2),
                expiresAt: expiry
            ) == nil
        )
        #expect(
            ReminderTriggerDatePolicy.safelyFutureDate(
                requested: expiry,
                observedAt: requested,
                expiresAt: expiry
            ) == nil
        )
    }

    @Test
    func utilitiesWithoutExpiryStillReceiveFutureDateAndInvalidInputsReject() throws {
        let now = Date(timeIntervalSince1970: 1_000.75)
        let candidate = try #require(
            ReminderTriggerDatePolicy.safelyFutureDate(
                requested: Date(timeIntervalSince1970: 900),
                observedAt: now,
                expiresAt: nil
            )
        )
        #expect(candidate == Date(timeIntervalSince1970: 1_002))
        #expect(
            ReminderTriggerDatePolicy.safelyFutureDate(
                requested: Date(timeIntervalSince1970: .nan),
                observedAt: now,
                expiresAt: nil
            ) == nil
        )
    }
}
