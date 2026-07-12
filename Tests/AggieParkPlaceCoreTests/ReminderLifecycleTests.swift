import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ReminderLifecycleTests", .serialized)
struct ReminderLifecycleTests {
    @Test
    func freshLaunchCancelsJournaledInitialAcceptedBeforeChainSave() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.store.cleanupJournal = ["accepted-before-save"]

        fixture.router.handleLifecycleEntry(.applicationLaunch)

        #expect(fixture.store.load() == .empty)
        #expect(fixture.store.cleanupJournal.isEmpty)
        #expect(fixture.scheduler.cancelledIDs == ["accepted-before-save"])
        #expect(fixture.scheduler.removedDeliveredIDs == ["accepted-before-save"])
    }

    @Test
    func freshLaunchFinishesReplacementCleanupAndPreservesReplacement() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:30:00-07:00")
        let replacement = try fixture.seedChain(
            stage: .finalScheduled,
            requestIDs: [.final: "replacement"]
        )
        fixture.store.cleanupJournal = [
            "old-initial", "old-second", "replacement"
        ]

        fixture.router.handleLifecycleEntry(.applicationLaunch)

        #expect(fixture.loadedChain() == replacement)
        #expect(fixture.store.cleanupJournal.isEmpty)
        #expect(
            Set(fixture.scheduler.cancelledIDs)
                == Set(["old-initial", "old-second"])
        )
        #expect(
            Set(fixture.scheduler.removedDeliveredIDs)
                == Set(["old-initial", "old-second"])
        )
        #expect(fixture.store.clearCount == 0)
        #expect(fixture.store.clearAllOwnedStateCount == 0)
    }

    @Test
    func freshLaunchClearsCommittedCandidateMarkerWithoutCancellingCandidate() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:30:00-07:00")
        let replacement = try fixture.seedChain(
            stage: .finalScheduled,
            requestIDs: [.final: "replacement"]
        )
        fixture.store.cleanupJournal = ["replacement"]

        fixture.router.handleLifecycleEntry(.applicationLaunch)

        #expect(fixture.loadedChain() == replacement)
        #expect(fixture.store.cleanupJournal.isEmpty)
        #expect(fixture.scheduler.cancelledIDs.isEmpty)
        #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
    }

    @Test
    func corruptJournalResetPreservesValidMainChainAndCancelsKnownOrphans() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:30:00-07:00")
        let valid = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "valid-current"]
        )
        fixture.store.cleanupSnapshot = ReminderCleanupJournalSnapshot(
            leases: [
                ReminderCleanupLease(
                    token: ReminderCleanupJournal.legacyLeaseToken,
                    requestIDs: ["known-orphan", "valid-current"]
                )
            ],
            requiresReset: true
        )

        fixture.router.handleLifecycleEntry(.applicationLaunch)

        #expect(fixture.loadedChain() == valid)
        #expect(fixture.scheduler.cancelledIDs == ["known-orphan"])
        #expect(fixture.scheduler.removedDeliveredIDs == ["known-orphan"])
        #expect(fixture.store.cleanupSnapshot == .empty)
        #expect(fixture.store.clearCleanupJournalCount == 1)
        #expect(fixture.store.clearCount == 0)
        #expect(fixture.store.clearAllOwnedStateCount == 0)
    }

    @Test
    func fullLeaseJournalCanStillBeReconciledWithoutAnotherDurableLease() {
        let fixture = ReminderFixture(now: "2026-07-10T10:30:00-07:00")
        let leases = (0..<ReminderCleanupJournal.maximumLeaseCount).map {
            index in
            ReminderCleanupLease(
                token: UUID(
                    uuidString: String(
                        format: "00000000-0000-0000-0000-%012X",
                        index + 16
                    )
                )!,
                requestIDs: ["orphan"]
            )
        }
        fixture.store.cleanupSnapshot = ReminderCleanupJournalSnapshot(
            leases: leases
        )

        fixture.router.handleLifecycleEntry(.applicationLaunch)

        #expect(fixture.scheduler.cancelledIDs == ["orphan"])
        #expect(fixture.scheduler.removedDeliveredIDs == ["orphan"])
        #expect(fixture.store.cleanupSnapshot == .empty)
        #expect(!fixture.diagnostics.containsSuppression(.persistenceFailure))
    }

    @Test
    func corruptLaunchCancelsStoreAndJournalUnionBeforeClearingOwnedState() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.store.result = .corrupt(knownRequestIDs: ["payload", "shadow"])
        fixture.store.cleanupJournal = ["accepted-before-save", "shadow"]
        fixture.resetEvents()

        fixture.router.handleLifecycleEntry(.applicationLaunch)

        #expect(
            Set(fixture.scheduler.cancelledIDs)
                == Set(["accepted-before-save", "payload", "shadow"])
        )
        #expect(
            Set(fixture.scheduler.removedDeliveredIDs)
                == Set(["accepted-before-save", "payload", "shadow"])
        )
        #expect(fixture.store.load() == .empty)
        #expect(fixture.store.cleanupJournal.isEmpty)
        #expect(fixture.store.clearCount == 1)
        #expect(fixture.store.clearAllOwnedStateCount == 0)
        #expect(fixture.events == ["cancel", "remove", "clear"])
    }

    @Test
    func sameDayLifecycleDoesNotCancelAStillOutstandingJournaledAdd() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        let candidate = try #require(fixture.scheduler.requests.first?.identifier)
        #expect(fixture.store.cleanupJournal == [candidate])

        fixture.router.handleLifecycleEntry(.foreground)

        #expect(fixture.store.cleanupJournal == [candidate])
        #expect(fixture.scheduler.cancelledIDs.isEmpty)
        #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
        #expect(fixture.store.load() == .empty)

        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(fixture.store.cleanupJournal.isEmpty)
        #expect(fixture.loadedChain()?.stage == .secondScheduled)
    }

    @Test
    func everyLifecycleEntryCleansExpiredIdentitiesInOrderAndIdempotently() throws {
        #expect(ReminderLifecycleEntry.allCases.contains(.significantTimeChange))

        for entry in ReminderLifecycleEntry.allCases {
            let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
            let chain = try #require(fixture.loadedChain())
            let expectedIDs = Set(chain.pendingRequestIDs.values)
            fixture.clock.now = ReminderFixture.parse("2026-07-11T08:00:00-07:00")
            fixture.resetEvents()

            fixture.router.handleLifecycleEntry(entry)

            #expect(fixture.store.load() == .empty, "Entry: \(entry)")
            #expect(Set(fixture.scheduler.cancelledIDs) == expectedIDs)
            #expect(Set(fixture.scheduler.removedDeliveredIDs) == expectedIDs)
            #expect(fixture.events == ["cancel", "remove", "clear"])
            #expect(fixture.diagnostics.containsSuppression(.expiredChainCleanup))

            let cancellationCount = fixture.scheduler.cancellationCalls.count
            let removalCount = fixture.scheduler.removalCalls.count
            let clearCount = fixture.store.clearCount
            fixture.router.handleLifecycleEntry(entry)
            #expect(fixture.scheduler.cancellationCalls.count == cancellationCount)
            #expect(fixture.scheduler.removalCalls.count == removalCount)
            #expect(fixture.store.clearCount == clearCount)
        }
    }

    @Test
    func sameDayLifecycleEntriesRetainTheExactDurableChain() {
        for entry in ReminderLifecycleEntry.allCases {
            let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
            let before = fixture.store.load()

            fixture.router.handleLifecycleEntry(entry)

            #expect(fixture.store.load() == before)
            #expect(fixture.scheduler.cancelledIDs.isEmpty)
            #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
            #expect(fixture.store.clearCount == 0)
        }
    }

    @Test
    func exactPacificMidnightExpiresThePriorDayChain() throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T23:00:00-07:00")
        let ids = Set(try #require(fixture.loadedChain()).pendingRequestIDs.values)
        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:00-07:00")

        fixture.router.handleLifecycleEntry(.significantTimeChange)

        #expect(fixture.store.load() == .empty)
        #expect(Set(fixture.scheduler.cancelledIDs) == ids)
        #expect(Set(fixture.scheduler.removedDeliveredIDs) == ids)
        #expect(!fixture.router.isPaidToday())
        #expect(!fixture.router.isFlowActiveToday())
        #expect(fixture.router.currentDiagnosticStage() == .none)
    }

    @Test
    func corruptRecoveryIDsAreCancelledEverywhereBeforeClear() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.store.result = .corrupt(
            knownRequestIDs: ["legacy", "payload", "shadow"]
        )
        fixture.resetEvents()

        fixture.router.handleLifecycleEntry(.applicationLaunch)

        #expect(fixture.store.load() == .empty)
        #expect(
            Set(fixture.scheduler.cancelledIDs)
                == Set(["legacy", "payload", "shadow"])
        )
        #expect(
            Set(fixture.scheduler.removedDeliveredIDs)
                == Set(["legacy", "payload", "shadow"])
        )
        #expect(fixture.events == ["cancel", "remove", "clear"])
        #expect(fixture.diagnostics.containsSuppression(.corruptStateCleanup))

        fixture.router.handleLifecycleEntry(.foreground)
        #expect(fixture.events == ["cancel", "remove", "clear"])
    }

    @Test
    func notificationActionReconcilesOldDayBeforeIdentityValidation() throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let staleContext = fixture.context(for: .initial)
        let ids = Set(try #require(fixture.loadedChain()).pendingRequestIDs.values)
        fixture.clock.now = ReminderFixture.parse("2026-07-11T08:00:00-07:00")
        fixture.resetEvents()
        let result = ReminderActionResultRecorder()

        fixture.router.handleNotificationPaid(
            staleContext,
            completion: result.record
        )

        #expect(result.values == [.rejected])
        #expect(fixture.store.load() == .empty)
        #expect(Set(fixture.scheduler.cancelledIDs) == ids)
        #expect(Set(fixture.scheduler.removedDeliveredIDs) == ids)
        #expect(fixture.events == ["cancel", "remove", "clear"])
        #expect(!fixture.router.isPaidToday())
        #expect(fixture.diagnostics.containsSuppression(.expiredChainCleanup))
    }

    @Test(arguments: MidnightActionKind.allCases)
    func actionCrossingMidnightRetriesCleanupBeforeReturning(
        action: MidnightActionKind
    ) throws {
        let oldDate = ReminderFixture.parse("2026-07-10T23:59:59-07:00")
        let newDate = ReminderFixture.parse("2026-07-11T00:00:00-07:00")
        let fixture = ReminderFixture(now: "2026-07-10T23:59:59-07:00")
        let old = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "old-initial"],
            createdAt: oldDate
        )
        let context = fixture.context(for: .initial)
        fixture.clock.now = newDate
        fixture.clock.scriptNowReads([oldDate, newDate, newDate, newDate])
        let result = ReminderActionResultRecorder()

        switch action {
        case .notificationPaid:
            fixture.router.handleNotificationPaid(context, completion: result.record)
        case .notificationSnooze:
            fixture.router.handleNotificationSnooze(context, completion: result.record)
        case .notificationOpen:
            fixture.router.handleNotificationOpen(context, completion: result.record)
        case .inAppSnooze:
            fixture.router.handleUserSnooze(completion: result.record)
        }

        #expect(result.values == [.rejected])
        #expect(fixture.store.load() == .empty)
        #expect(
            Set(fixture.scheduler.cancelledIDs)
                == Set(old.pendingRequestIDs.values)
        )
        #expect(
            Set(fixture.scheduler.removedDeliveredIDs)
                == Set(old.pendingRequestIDs.values)
        )
    }

    @Test
    func manualPaidCrossingMidnightCreatesOnlyTheNewDayIdentity() throws {
        let oldDate = ReminderFixture.parse("2026-07-10T23:59:59-07:00")
        let newDate = ReminderFixture.parse("2026-07-11T00:00:00-07:00")
        let fixture = ReminderFixture(now: "2026-07-10T23:59:59-07:00")
        let old = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "old-initial"],
            createdAt: oldDate
        )
        fixture.clock.now = newDate
        fixture.clock.scriptNowReads([oldDate, newDate])
        let result = ReminderActionResultRecorder()

        fixture.router.handleUserMarkedPaid(completion: result.record)

        let completed = try #require(fixture.loadedChain())
        #expect(result.values == [.accepted])
        #expect(completed.stage == .completed)
        #expect(completed.pendingRequestIDs.isEmpty)
        #expect(completed.flowDay == "2026-07-11")
        #expect(completed.createdAt == newDate)
        #expect(completed.expiresAt == fixture.calendar.nextBoundary(after: newDate))
        #expect(
            Set(fixture.scheduler.cancelledIDs)
                == Set(old.pendingRequestIDs.values)
        )
    }

    @Test
    func idleOldDayEntryUsesTheLockedNewDayTimeline() throws {
        let oldDate = ReminderFixture.parse("2026-07-10T23:59:59-07:00")
        let newDate = ReminderFixture.parse("2026-07-11T00:00:00-07:00")
        let fixture = ReminderFixture(now: "2026-07-10T23:59:59-07:00")
        let old = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "old-initial"],
            createdAt: oldDate
        )
        fixture.clock.now = newDate
        fixture.clock.scriptNowReads([oldDate, newDate])

        fixture.router.handleRegionEnter(regionID: "ignored")

        let replacement = try #require(fixture.loadedChain())
        #expect(replacement.flowDay == "2026-07-11")
        #expect(replacement.createdAt == newDate)
        #expect(replacement.expiresAt == fixture.calendar.nextBoundary(after: newDate))
        #expect(
            Set(old.pendingRequestIDs.values).isSubset(
                of: Set(fixture.scheduler.cancelledIDs)
            )
        )
        #expect(
            fixture.scheduler.requests.contains {
                $0.context.flowDay == "2026-07-11"
            }
        )
    }

    @Test(arguments: InFlightMidnightPhase.allCases)
    func oldDayInFlightEntryIsCleanedAndSameEventRetries(
        phase: InFlightMidnightPhase
    ) throws {
        let oldDate = ReminderFixture.parse("2026-07-10T23:00:00-07:00")
        let justBeforeMidnight = ReminderFixture.parse(
            "2026-07-10T23:59:59-07:00"
        )
        let newDate = ReminderFixture.parse("2026-07-11T00:00:00-07:00")
        let fixture = ReminderFixture(now: "2026-07-10T23:00:00-07:00")
        var invalidatedAction: ReminderActionResultRecorder?

        switch phase {
        case .preflighting:
            fixture.scheduler.deferredPreflightInvocations = [0]
            fixture.router.handleRegionEnter(regionID: "old")
        case .addingInitial:
            fixture.scheduler.deferredScheduleInvocations = [0]
            fixture.router.handleRegionEnter(regionID: "old")
        case .addingSecond:
            fixture.scheduler.deferredScheduleInvocations = [1]
            fixture.router.handleRegionEnter(regionID: "old")
        case .addingAction:
            _ = try fixture.seedChain(
                stage: .initialScheduled,
                requestIDs: [.initial: "old-initial"],
                createdAt: oldDate
            )
            fixture.scheduler.deferredScheduleInvocations = [0]
            let result = ReminderActionResultRecorder()
            invalidatedAction = result
            fixture.router.handleNotificationSnooze(
                fixture.context(for: .initial),
                completion: result.record
            )
        }

        let durableOldIDs = fixture.loadedChain().map {
            Set($0.pendingRequestIDs.values)
        } ?? []
        let oldIDs = Set(fixture.store.cleanupJournal).union(durableOldIDs)
        fixture.clock.now = newDate
        fixture.clock.scriptNowReads(
            [justBeforeMidnight, newDate, newDate, newDate, newDate, newDate]
        )

        fixture.router.handleRegionEnter(regionID: "same-event")

        let replacement = try #require(fixture.loadedChain())
        #expect(replacement.flowDay == "2026-07-11")
        #expect(replacement.createdAt == newDate)
        #expect(replacement.expiresAt == fixture.calendar.nextBoundary(after: newDate))
        #expect(oldIDs.isSubset(of: Set(fixture.scheduler.cancelledIDs)))
        #expect(
            fixture.scheduler.requests.contains {
                $0.context.flowDay == "2026-07-11"
            }
        )
        if let invalidatedAction {
            #expect(invalidatedAction.values == [.rejected])
        }
    }

    @Test
    func significantTimeChangeInvalidatesInitialAddAndLateCallbackCannotResurrect() throws {
        let fixture = ReminderFixture(now: "2026-07-10T23:59:58-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        let candidate = try #require(fixture.scheduler.requests.first?.identifier)
        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:00-07:00")

        fixture.router.handleLifecycleEntry(.significantTimeChange)

        #expect(fixture.store.load() == .empty)
        #expect(fixture.scheduler.cancelledIDs.contains(candidate))
        #expect(fixture.scheduler.removedDeliveredIDs.contains(candidate))
        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(fixture.store.load() == .empty)
        #expect(fixture.scheduler.requests.count == 1)
    }

    @Test
    func midnightCleanupInvalidatesDeferredSnoozeAndCompletesItOnce() throws {
        let fixture = ReminderFixture(now: "2026-07-10T23:29:00-07:00")
        _ = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "initial"]
        )
        fixture.scheduler.deferredScheduleInvocations = [0]
        let result = ReminderActionResultRecorder()
        fixture.router.handleNotificationSnooze(
            fixture.context(for: .initial),
            completion: result.record
        )
        let candidate = try #require(fixture.scheduler.requests.first?.identifier)
        #expect(result.values.isEmpty)
        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:00-07:00")

        fixture.router.handleLifecycleEntry(.backgroundLocationLaunch)

        #expect(result.values == [.rejected])
        #expect(fixture.store.load() == .empty)
        #expect(Set(fixture.scheduler.cancelledIDs) == Set(["initial", candidate]))
        #expect(
            Set(fixture.scheduler.removedDeliveredIDs)
                == Set(["initial", candidate])
        )
        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(result.values == [.rejected])
        #expect(fixture.store.load() == .empty)
    }

    @Test
    func completedIdentityPersistsSameDayButExpiresAtNextBoundary() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        let paid = ReminderActionResultRecorder()
        fixture.router.handleUserMarkedPaid(completion: paid.record)
        #expect(paid.values == [.accepted])

        fixture.router.handleLifecycleEntry(.foreground)
        #expect(fixture.router.isPaidToday())
        #expect(fixture.loadedChain()?.stage == .completed)

        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:00-07:00")
        fixture.router.handleLifecycleEntry(.significantTimeChange)
        #expect(!fixture.router.isPaidToday())
        #expect(fixture.store.load() == .empty)
    }

    @Test
    func simultaneousLifecycleReconciliationCannotLoseActionCompletion() throws {
        let fixture = ReminderFixture(now: "2026-07-10T23:29:00-07:00")
        _ = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "initial"]
        )
        fixture.scheduler.deferredScheduleInvocations = [0]
        let result = ReminderActionResultRecorder()
        fixture.router.handleNotificationSnooze(
            fixture.context(for: .initial),
            completion: result.record
        )
        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:00-07:00")

        let gate = FirstCancellationGate()
        fixture.scheduler.onCancel = gate.blockFirst
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            fixture.router.handleLifecycleEntry(.foreground)
            group.leave()
        }
        #expect(gate.waitUntilBlocked())

        fixture.router.handleLifecycleEntry(.significantTimeChange)
        gate.release()
        #expect(group.wait(timeout: .now() + 2) == .success)
        #expect(result.values == [.rejected])
        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(result.values == [.rejected])
    }

    @Test
    func paidDuringReconciliationRejectsThenSucceedsAfterCleanup() throws {
        let fixture = ReminderFixture(now: "2026-07-10T23:29:00-07:00")
        _ = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "initial"]
        )
        fixture.scheduler.deferredScheduleInvocations = [0]
        let snooze = ReminderActionResultRecorder()
        fixture.router.handleNotificationSnooze(
            fixture.context(for: .initial),
            completion: snooze.record
        )
        fixture.clock.now = ReminderFixture.parse("2026-07-11T00:00:00-07:00")

        let gate = FirstCancellationGate()
        fixture.scheduler.onCancel = gate.blockFirst
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            fixture.router.handleLifecycleEntry(.foreground)
            group.leave()
        }
        #expect(gate.waitUntilBlocked())

        let paid = ReminderActionResultRecorder()
        fixture.router.handleUserMarkedPaid(completion: paid.record)
        #expect(paid.values == [.rejected])
        gate.release()
        #expect(group.wait(timeout: .now() + 2) == .success)
        #expect(snooze.values == [.rejected])

        fixture.router.handleUserMarkedPaid(completion: paid.record)

        #expect(paid.values == [.rejected, .accepted])
        #expect(fixture.loadedChain()?.stage == .completed)
    }
}

enum MidnightActionKind: CaseIterable, Sendable {
    case notificationPaid
    case notificationSnooze
    case notificationOpen
    case inAppSnooze
}

enum InFlightMidnightPhase: CaseIterable, Sendable {
    case preflighting
    case addingInitial
    case addingSecond
    case addingAction
}

private final class FirstCancellationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var hasBlocked = false
    private let blocked = DispatchSemaphore(value: 0)
    private let resume = DispatchSemaphore(value: 0)

    func blockFirst() {
        let shouldBlock = lock.withLock {
            guard !hasBlocked else { return false }
            hasBlocked = true
            return true
        }
        guard shouldBlock else { return }
        blocked.signal()
        _ = resume.wait(timeout: .now() + 2)
    }

    func waitUntilBlocked() -> Bool {
        blocked.wait(timeout: .now() + 2) == .success
    }

    func release() {
        resume.signal()
    }
}

private extension Array where Element == DiagnosticEvent {
    func containsSuppression(_ reason: DiagnosticReminderSuppressionReason) -> Bool {
        contains { event in
            guard case .reminderSuppression(_, let actual) = event else { return false }
            return actual == reason
        }
    }
}
