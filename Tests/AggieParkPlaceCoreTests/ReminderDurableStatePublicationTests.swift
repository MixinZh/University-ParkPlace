import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ReminderDurableStatePublicationTests", .serialized)
struct ReminderDurableStatePublicationTests {
    @Test
    func asyncStartPublishesOnlyDurableStagesAfterEachCompletion() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0, 1]
        fixture.router.handleRegionEnter(regionID: "ignored")
        #expect(fixture.publishedStages.isEmpty)

        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(fixture.publishedStages == [.initialScheduled])

        fixture.scheduler.completeSchedule(invocation: 1, with: .success(()))
        #expect(fixture.publishedStages == [.initialScheduled, .secondScheduled])
    }

    @Test
    func paidAndLifecycleCleanupPublishCompletedThenNone() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let beforePaid = fixture.publishedStages.count
        fixture.router.handleUserMarkedPaid { _ in }
        #expect(fixture.publishedStages.dropFirst(beforePaid) == [.completed])

        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:00-07:00")
        fixture.router.handleLifecycleEntry(.significantTimeChange)
        #expect(fixture.publishedStages.last == DiagnosticReminderStage.none)
    }

    @Test
    func failedAddNeverPublishesAnUnstoredStage() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.scheduleResults[0] = .failure(
            ReminderTestError.schedule(.initial)
        )
        fixture.router.handleRegionEnter(regionID: "ignored")
        #expect(fixture.publishedStages.isEmpty)
    }
}
