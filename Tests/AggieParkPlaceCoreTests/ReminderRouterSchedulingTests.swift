import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ReminderRouterSchedulingTests", .serialized)
struct ReminderRouterSchedulingTests {
    @Test
    func successUsesOneCapturedTimelineAndPersistsOnlyAfterEachAdd() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0, 1]

        fixture.router.handleRegionEnter(regionID: "must-not-persist")
        #expect(fixture.scheduler.requests.map(\.context.role) == [.initial])
        #expect(fixture.store.load() == .empty)

        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        let initial = try #require(fixture.loadedChain())
        #expect(initial.stage == .initialScheduled)
        #expect(fixture.scheduler.requests.map(\.context.role) == [.initial, .second])
        #expect(fixture.scheduler.requests[0].deliveryDate == fixture.now.addingTimeInterval(1))
        #expect(fixture.scheduler.requests[1].deliveryDate == fixture.now.addingTimeInterval(30 * 60))

        fixture.scheduler.completeSchedule(invocation: 1, with: .success(()))
        let complete = try #require(fixture.loadedChain())
        #expect(complete.stage == .secondScheduled)
        #expect(Set(complete.pendingRequestIDs.keys) == Set([.initial, .second]))
        let requestIDs = fixture.scheduler.requests.map(\.identifier)
        #expect(requestIDs.allSatisfy { !$0.isEmpty })
        #expect(Set(requestIDs).count == 2)
        #expect(complete.pendingRequestIDs == [
            .initial: requestIDs[0],
            .second: requestIDs[1]
        ])
        #expect(complete.flowDay == fixture.calendar.identifier(for: fixture.now))
        #expect(complete.expiresAt == fixture.calendar.nextBoundary(after: fixture.now))
        #expect(fixture.scheduler.requests.allSatisfy { request in
            request.identifier == request.context.requestID
                && request.context.chainID == complete.chainID
                && request.context.flowDay == complete.flowDay
                && request.deliveryDate < complete.expiresAt
        })
    }

    @Test
    func everyCandidateIsDurablyJournaledBeforeSchedulerSubmission() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        var observedRoles: [ReminderRole] = []
        fixture.scheduler.beforeSchedule = { request in
            #expect(
                fixture.store.loadCleanupJournal().requestIDs.contains(
                    request.identifier
                )
            )
            observedRoles.append(request.context.role)
        }

        fixture.router.handleRegionEnter(regionID: "ignored")

        #expect(observedRoles == [.initial, .second])
        #expect(fixture.store.cleanupJournal.isEmpty)
    }

    @Test
    func existingDurableChainBlocksNewEntryAndDefinesActiveState() throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let count = fixture.scheduler.requests.count
        #expect(fixture.router.isFlowActiveToday())

        fixture.router.handleRegionInside(regionID: "ignored")
        #expect(fixture.scheduler.requests.count == count)

        var completed = try #require(fixture.loadedChain())
        completed.stage = .completed
        completed.pendingRequestIDs = [:]
        try fixture.store.save(completed)
        #expect(!fixture.router.isFlowActiveToday())
    }

    @Test
    func enterInsideAndConcurrentIngressCreateOneAttempt() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredPreflightInvocations = [0]
        let router = fixture.router
        let participants = 2
        let barrier = ThreadBarrier(participants: participants)
        DispatchQueue.concurrentPerform(iterations: participants) { index in
            barrier.arriveAndWait()
            if index.isMultiple(of: 2) {
                router.handleRegionEnter(regionID: "ignored")
            } else {
                router.handleRegionInside(regionID: "ignored")
            }
        }
        #expect(fixture.scheduler.preflightCount == 1)
        #expect(fixture.scheduler.requests.isEmpty)
    }

    @Test
    func entryWhileInitialAddIsInFlightDoesNotStartAgainOrLookDurable() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        fixture.router.handleRegionInside(regionID: "ignored")

        #expect(fixture.scheduler.preflightCount == 1)
        #expect(fixture.scheduler.requests.count == 1)
        #expect(fixture.store.load() == .empty)
        #expect(!fixture.router.isFlowActiveToday())
    }

    @Test
    func sameDayDeferredPreflightKeepsIngressDatesInsteadOfRebasing() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        let ingress = fixture.now
        fixture.scheduler.deferredPreflightInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        fixture.clock.now = ingress.addingTimeInterval(5 * 60)
        fixture.scheduler.completePreflight(invocation: 0, with: .success(()))

        #expect(fixture.scheduler.requests[0].deliveryDate == ingress.addingTimeInterval(1))
        #expect(fixture.scheduler.requests[1].deliveryDate == ingress.addingTimeInterval(30 * 60))
        #expect(fixture.loadedChain()?.createdAt == ingress)
    }

    @Test
    func requestCopyIdentityAndDiagnosticsExcludeIngressRegionID() throws {
        let privateRegion = "parking.dynamic.385401.-1217500"
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.router.handleRegionEnter(regionID: privateRegion)
        let requests = fixture.scheduler.requests

        #expect(requests.map(\.title) == ["Entered UC Davis parking", "Pay for parking?"])
        #expect(requests.map(\.body) == [
            "Tap to pay for parking.",
            "Mark as paid or get one more reminder."
        ])
        #expect(requests.map(\.categoryIdentifier) == ["PAY_DECIDE", "PAY_DECIDE"])
        let payload = try ReminderChainCodec.encode(#require(fixture.loadedChain()))
        #expect(!String(decoding: payload.data, as: UTF8.self).contains(privateRegion))
        #expect(!String(describing: fixture.diagnostics).contains(privateRegion))
    }

    @Test
    func preflightFailureAndDuplicateCallbackLeaveRetryEligible() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredPreflightInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        fixture.scheduler.completePreflight(
            invocation: 0,
            with: .failure(ReminderTestError.preflight)
        )
        fixture.scheduler.completePreflight(invocation: 0, with: .success(()))
        #expect(fixture.scheduler.requests.isEmpty)
        #expect(fixture.store.load() == .empty)

        fixture.router.handleRegionEnter(regionID: "ignored")
        #expect(fixture.loadedChain() != nil)
        #expect(fixture.diagnostics.contains(reminderSuppression: .notificationSettings))
        #expect(fixture.diagnostics.contains(reminderSuppression: .staleOrDuplicateCallback))
    }

    @Test
    func initialFailureAndPersistenceFailureCancelBothSurfacesAndAllowRetry() {
        let addFailure = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        addFailure.scheduler.scheduleResults[0] = .failure(
            ReminderTestError.schedule(.initial)
        )
        addFailure.router.handleRegionEnter(regionID: "ignored")
        let failedID = addFailure.scheduler.requests[0].identifier
        #expect(addFailure.store.load() == .empty)
        #expect(addFailure.scheduler.cancelledIDs == [failedID])
        #expect(addFailure.scheduler.removedDeliveredIDs == [failedID])
        addFailure.scheduler.scheduleResults[0] = nil
        addFailure.router.handleRegionEnter(regionID: "ignored")
        #expect(addFailure.loadedChain() != nil)

        let saveFailure = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        saveFailure.store.failingSaveCalls = [1]
        saveFailure.router.handleRegionEnter(regionID: "ignored")
        let untrackedID = saveFailure.scheduler.requests[0].identifier
        #expect(saveFailure.store.load() == .empty)
        #expect(saveFailure.scheduler.cancelledIDs == [untrackedID])
        #expect(saveFailure.scheduler.removedDeliveredIDs == [untrackedID])
        #expect(saveFailure.diagnostics.contains(reminderSuppression: .persistenceFailure))
        saveFailure.store.failingSaveCalls = []
        saveFailure.router.handleRegionEnter(regionID: "ignored")
        #expect(saveFailure.loadedChain() != nil)
    }

    @Test
    func secondAddOrSaveFailureRetainsExactDurableInitialAndCancelsOnlyCandidate() throws {
        let addFailure = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        addFailure.scheduler.scheduleResults[1] = .failure(
            ReminderTestError.schedule(.second)
        )
        addFailure.router.handleRegionEnter(regionID: "ignored")
        let initial = try #require(addFailure.loadedChain())
        let secondID = addFailure.scheduler.requests[1].identifier
        #expect(initial.stage == .initialScheduled)
        #expect(addFailure.scheduler.cancelledIDs == [secondID])
        #expect(addFailure.scheduler.removedDeliveredIDs == [secondID])

        let saveFailure = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        saveFailure.store.failingSaveCalls = [2]
        saveFailure.router.handleRegionEnter(regionID: "ignored")
        let retained = try #require(saveFailure.loadedChain())
        let failedSecondID = saveFailure.scheduler.requests[1].identifier
        #expect(retained.stage == .initialScheduled)
        #expect(retained.pendingRequestIDs == [.initial: saveFailure.scheduler.requests[0].identifier])
        #expect(saveFailure.scheduler.cancelledIDs == [failedSecondID])
        #expect(saveFailure.scheduler.removedDeliveredIDs == [failedSecondID])
    }

    @Test
    func staleAndDuplicateSameRoleCallbacksCannotMutateReplacementAttempt() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0, 1, 2]
        fixture.router.handleRegionEnter(regionID: "ignored")
        fixture.scheduler.completeSchedule(
            invocation: 0,
            with: .failure(ReminderTestError.schedule(.initial))
        )

        fixture.router.handleRegionEnter(regionID: "ignored")
        #expect(fixture.scheduler.requests.count == 2)
        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(fixture.store.load() == .empty)

        fixture.scheduler.completeSchedule(invocation: 1, with: .success(()))
        #expect(fixture.scheduler.requests.map(\.context.role) == [.initial, .initial, .second])
        let before = fixture.loadedChain()
        fixture.scheduler.completeSchedule(invocation: 1, with: .success(()))
        #expect(fixture.loadedChain() == before)
        #expect(fixture.diagnostics.contains(reminderSuppression: .staleOrDuplicateCallback))
    }

    @Test
    func duplicateSecondCompletionIsIdempotent() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [1]
        fixture.router.handleRegionEnter(regionID: "ignored")
        fixture.scheduler.completeSchedule(invocation: 1, with: .success(()))
        let saved = fixture.loadedChain()
        let saves = fixture.store.saveCount

        fixture.scheduler.completeSchedule(invocation: 1, with: .success(()))
        #expect(fixture.loadedChain() == saved)
        #expect(fixture.store.saveCount == saves)
        #expect(fixture.diagnostics.contains(reminderSuppression: .staleOrDuplicateCallback))
    }

    @Test
    func corruptExpiredAndCrossedDayChainsCancelBothSurfacesBeforeRetry() throws {
        let corrupt = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        corrupt.store.result = .corrupt(knownRequestIDs: ["a", "b"])
        corrupt.router.handleRegionEnter(regionID: "ignored")
        #expect(Set(corrupt.scheduler.cancelledIDs).isSuperset(of: ["a", "b"]))
        #expect(Set(corrupt.scheduler.removedDeliveredIDs).isSuperset(of: ["a", "b"]))
        #expect(corrupt.loadedChain() != nil)
        #expect(Array(corrupt.events.prefix(3)) == ["cancel", "remove", "clear"])

        for (start, advanced) in [
            ("2026-07-10T10:00:00-07:00", "2026-07-11T00:00:00-07:00"),
            ("2026-03-08T10:00:00-07:00", "2026-03-09T00:01:00-07:00")
        ] {
            let fixture = ReminderFixture.startedAt(start)
            let oldIDs = Set(try #require(fixture.loadedChain()).pendingRequestIDs.values)
            fixture.clock.now = ReminderFixture.parse(advanced)
            fixture.router.handleRegionEnter(regionID: "ignored")
            #expect(oldIDs.isSubset(of: Set(fixture.scheduler.cancelledIDs)))
            #expect(oldIDs.isSubset(of: Set(fixture.scheduler.removedDeliveredIDs)))
            #expect(fixture.diagnostics.contains(reminderSuppression: .expiredChainCleanup))
            #expect(fixture.loadedChain()?.flowDay == fixture.calendar.identifier(for: fixture.clock.now))
        }
    }

    @Test(arguments: [
        ("2026-07-10T23:29:59-07:00", [ReminderRole.initial, .second]),
        ("2026-07-10T23:30:00-07:00", [ReminderRole.initial]),
        ("2026-07-10T23:59:58-07:00", [ReminderRole.initial]),
        ("2026-07-10T23:59:59-07:00", []),
        ("2026-07-11T00:00:00-07:00", [ReminderRole.initial, .second])
    ])
    func midnightEligibilityIsStrict(
        start: String,
        expectedRoles: [ReminderRole]
    ) {
        let fixture = ReminderFixture(now: start)
        fixture.router.handleRegionEnter(regionID: "ignored")
        #expect(fixture.scheduler.requests.map(\.context.role) == expectedRoles)
        if let chain = fixture.loadedChain() {
            #expect(fixture.scheduler.requests.allSatisfy { $0.deliveryDate < chain.expiresAt })
        } else if start == "2026-07-10T23:59:59-07:00" {
            #expect(fixture.store.load() == .empty)
        }
    }

    @Test
    func deferredPreflightCannotRebaseOldDayEventIntoNewDay() {
        let fixture = ReminderFixture(now: "2026-07-10T23:59:58-07:00")
        fixture.scheduler.deferredPreflightInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:01-07:00")
        fixture.scheduler.completePreflight(invocation: 0, with: .success(()))
        #expect(fixture.scheduler.requests.isEmpty)
        #expect(fixture.store.load() == .empty)
        #expect(fixture.diagnostics.contains(reminderSuppression: .crossedDayBoundary))

        fixture.router.handleRegionEnter(regionID: "ignored")
        #expect(fixture.loadedChain()?.flowDay == "2026-07-11")
    }

    @Test
    func initialAddCompletionAfterMidnightCannotPersistOldDayChain() {
        let fixture = ReminderFixture(now: "2026-07-10T23:59:58-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        let initialID = fixture.scheduler.requests[0].identifier

        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:01-07:00")
        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))

        #expect(fixture.store.load() == .empty)
        #expect(fixture.scheduler.cancelledIDs == [initialID])
        #expect(fixture.scheduler.removedDeliveredIDs == [initialID])
        #expect(fixture.diagnostics.contains(reminderSuppression: .crossedDayBoundary))
    }

    @Test
    func secondAddCompletionAfterMidnightClearsEntireOldDayChain() throws {
        let fixture = ReminderFixture(now: "2026-07-10T23:29:59-07:00")
        fixture.scheduler.deferredScheduleInvocations = [1]
        fixture.router.handleRegionEnter(regionID: "ignored")
        let requestIDs = Set(fixture.scheduler.requests.map(\.identifier))
        #expect(try #require(fixture.loadedChain()).stage == .initialScheduled)

        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:01-07:00")
        fixture.scheduler.completeSchedule(invocation: 1, with: .success(()))

        #expect(fixture.store.load() == .empty)
        #expect(Set(fixture.scheduler.cancelledIDs) == requestIDs)
        #expect(Set(fixture.scheduler.removedDeliveredIDs) == requestIDs)
        #expect(fixture.events == ["cancel", "remove", "clear"])
        #expect(fixture.diagnostics.contains(reminderSuppression: .crossedDayBoundary))
    }
}

private extension Array where Element == DiagnosticEvent {
    func contains(reminderSuppression reason: DiagnosticReminderSuppressionReason) -> Bool {
        contains { event in
            guard case .reminderSuppression(_, let actual) = event else { return false }
            return actual == reason
        }
    }
}
