import Dispatch
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ReminderRouterActionTests", .serialized)
struct ReminderRouterActionTests {
    @Test
    func journalWriteFailureBlocksInitialScheduling() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.store.failingRecordCleanupCalls = [1]

        fixture.router.handleRegionEnter(regionID: "ignored")

        #expect(fixture.scheduler.requests.isEmpty)
        #expect(fixture.store.load() == .empty)
        #expect(fixture.store.cleanupJournal.isEmpty)
        #expect(fixture.diagnostics.hasSuppression(.persistenceFailure))
    }

    @Test
    func journalWriteFailureBlocksPaidBeforeDurableMutation() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let prior = fixture.store.load()
        fixture.store.failingRecordCleanupCalls = [
            fixture.store.recordCleanupCount + 1
        ]
        let result = ReminderActionResultRecorder()

        fixture.router.handleUserMarkedPaid(completion: result.record)

        #expect(result.values == [.rejected])
        #expect(fixture.store.load() == prior)
        #expect(fixture.scheduler.cancelledIDs.isEmpty)
        #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
        #expect(fixture.diagnostics.hasSuppression(.persistenceFailure))
    }

    @Test
    func journalWriteFailureBlocksExistingSecondSnoozeMutation() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let prior = fixture.store.load()
        fixture.store.failingRecordCleanupCalls = [
            fixture.store.recordCleanupCount + 1
        ]
        let result = ReminderActionResultRecorder()

        fixture.router.handleNotificationSnooze(
            fixture.context(for: .initial),
            completion: result.record
        )

        #expect(result.values == [.rejected])
        #expect(fixture.store.load() == prior)
        #expect(fixture.scheduler.cancelledIDs.isEmpty)
        #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
        #expect(fixture.diagnostics.hasSuppression(.persistenceFailure))
    }

    @Test
    func paidKeepsOutstandingCandidateJournaledUntilItsCallbackReturns() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        let candidate = try #require(fixture.scheduler.requests.first?.identifier)
        #expect(fixture.store.cleanupJournal == [candidate])

        let paid = ReminderActionResultRecorder()
        fixture.router.handleUserMarkedPaid(completion: paid.record)

        #expect(paid.values == [.accepted])
        #expect(fixture.loadedChain()?.stage == .completed)
        #expect(fixture.store.cleanupJournal == [candidate])
        #expect(fixture.store.clearAllOwnedStateCount == 0)

        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))

        #expect(fixture.store.cleanupJournal.isEmpty)
        #expect(fixture.loadedChain()?.stage == .completed)
    }

    @Test
    func overlappingReplacementAndPaidKeepTheNewerCleanupOwnership() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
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
        let candidate = try #require(
            fixture.scheduler.requests.first?.identifier
        )

        let gate = ThreeCancellationGate()
        fixture.scheduler.onCancel = gate.blockNext
        let replacementGroup = DispatchGroup()
        replacementGroup.enter()
        DispatchQueue.global().async {
            fixture.scheduler.completeSchedule(
                invocation: 0,
                with: .success(())
            )
            replacementGroup.leave()
        }
        #expect(gate.waitUntilBlocked(index: 0))
        #expect(fixture.loadedChain()?.pendingRequestIDs[.second] == candidate)

        let paid = ReminderActionResultRecorder()
        let paidGroup = DispatchGroup()
        paidGroup.enter()
        DispatchQueue.global().async {
            fixture.router.handleUserMarkedPaid(completion: paid.record)
            paidGroup.leave()
        }
        // Paid first reconciles the replacement transition's orphaned prior
        // identity. Let that reconciliation finish, then stop Paid at its own
        // post-save cancellation boundary.
        #expect(gate.waitUntilBlocked(index: 1))
        gate.release(index: 1)
        #expect(gate.waitUntilBlocked(index: 2))
        #expect(fixture.loadedChain()?.stage == .completed)

        gate.release(index: 0)
        #expect(replacementGroup.wait(timeout: .now() + 2) == .success)

        // Paid has not issued its cancellation yet. The replacement may
        // release only its own lease, so the candidate must remain recoverable.
        #expect(fixture.store.cleanupJournal == [candidate])

        gate.release(index: 2)
        #expect(paidGroup.wait(timeout: .now() + 2) == .success)
        #expect(snooze.values == [.accepted])
        #expect(paid.values == [.accepted])
        #expect(fixture.store.cleanupJournal.isEmpty)
    }

    @Test
    func staleCallbackCannotClearPaidLeaseBeforeCancellationIsIssued() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        let candidate = try #require(
            fixture.scheduler.requests.first?.identifier
        )
        var cancellationEntries = 0
        var journalAfterLateCallback: [String] = []
        fixture.scheduler.onCancel = {
            cancellationEntries += 1
            guard cancellationEntries == 1 else { return }
            fixture.scheduler.completeSchedule(
                invocation: 0,
                with: .success(())
            )
            journalAfterLateCallback = fixture.store.cleanupJournal
        }

        let paid = ReminderActionResultRecorder()
        fixture.router.handleUserMarkedPaid(completion: paid.record)

        #expect(journalAfterLateCallback == [candidate])
        #expect(cancellationEntries >= 2)
        #expect(paid.values == [.accepted])
        #expect(fixture.store.cleanupJournal.isEmpty)
    }

    @Test
    func duplicateSuccessfulCallbackNeverCancelsCurrentDurableCandidate() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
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
        let candidate = try #require(
            fixture.scheduler.requests.first?.identifier
        )
        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        let cancellationsAfterCommit = fixture.scheduler.cancellationCalls

        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))

        #expect(fixture.loadedChain()?.pendingRequestIDs[.second] == candidate)
        #expect(fixture.scheduler.cancellationCalls == cancellationsAfterCommit)
        #expect(snooze.values == [.accepted])
    }

    @Test
    func manualPaidCreatesOnlyADurableTodayCompletedIdentity() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        let result = ReminderActionResultRecorder()

        fixture.router.handleUserMarkedPaid(completion: result.record)

        #expect(result.values == [.accepted])
        let chain = try #require(fixture.loadedChain())
        #expect(chain.stage == .completed)
        #expect(chain.pendingRequestIDs.isEmpty)
        #expect(chain.flowDay == "2026-07-10")
        #expect(chain.expiresAt == fixture.calendar.nextBoundary(after: fixture.now))
        #expect(fixture.scheduler.requests.isEmpty)
        #expect(fixture.router.isPaidToday())
        #expect(!fixture.router.isFlowActiveToday())
        #expect(fixture.router.currentDiagnosticStage() == .completed)
    }

    @Test
    func notificationPaidPersistsBeforeCleaningEveryActionableIdentity() throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let context = fixture.context(for: .initial)
        let prior = try #require(fixture.loadedChain())
        let priorIDs = Set(prior.pendingRequestIDs.values)
        let result = ReminderActionResultRecorder()
        fixture.resetEvents()
        fixture.store.onSave = { _ in fixture.recordEvent("save") }

        fixture.router.handleNotificationPaid(context, completion: result.record)

        #expect(result.values == [.accepted])
        #expect(fixture.loadedChain()?.stage == .completed)
        #expect(fixture.loadedChain()?.pendingRequestIDs.isEmpty == true)
        #expect(fixture.events == ["save", "cancel", "remove"])
        #expect(Set(fixture.scheduler.cancelledIDs) == priorIDs)
        #expect(Set(fixture.scheduler.removedDeliveredIDs) == priorIDs)
    }

    @Test
    func paidPersistenceFailureRetainsPriorChainAndAllNotifications() throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let context = fixture.context(for: .initial)
        let prior = fixture.store.load()
        let result = ReminderActionResultRecorder()
        fixture.store.failingSaveCalls = [fixture.store.saveCount + 1]
        fixture.resetEvents()

        fixture.router.handleNotificationPaid(context, completion: result.record)

        #expect(result.values == [.rejected])
        #expect(fixture.store.load() == prior)
        #expect(fixture.events.isEmpty)
        #expect(fixture.scheduler.cancelledIDs.isEmpty)
        #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
        #expect(fixture.diagnostics.hasSuppression(.persistenceFailure))
    }

    @Test
    func everyIdentityMutationRejectsPaidSnoozeAndOpenWithoutSideEffects() {
        enum Action: CaseIterable { case paid, snooze, open }

        for mutation in ReminderContextMutation.allCases {
            for action in Action.allCases {
                let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
                let stale = mutation.apply(to: fixture.context(for: .initial))
                let before = fixture.store.load()
                let requestCount = fixture.scheduler.requests.count
                let result = ReminderActionResultRecorder()

                switch action {
                case .paid:
                    fixture.router.handleNotificationPaid(stale, completion: result.record)
                case .snooze:
                    fixture.router.handleNotificationSnooze(stale, completion: result.record)
                case .open:
                    fixture.router.handleNotificationOpen(stale, completion: result.record)
                }

                #expect(result.values == [.rejected], "Accepted \(mutation) for \(action)")
                #expect(fixture.store.load() == before)
                #expect(fixture.scheduler.requests.count == requestCount)
                #expect(fixture.scheduler.cancelledIDs.isEmpty)
                #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
                #expect(!fixture.router.isPaidToday())
                #expect(fixture.diagnostics.hasSuppression(.staleAction))
            }
        }
    }

    @Test
    func validOpenIsAcceptedButDurableAndSchedulerStateStayNeutral() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let before = fixture.store.load()
        let requestCount = fixture.scheduler.requests.count
        let result = ReminderActionResultRecorder()

        fixture.router.handleNotificationOpen(
            fixture.context(for: .initial),
            completion: result.record
        )

        #expect(result.values == [.accepted])
        #expect(fixture.store.load() == before)
        #expect(fixture.scheduler.requests.count == requestCount)
        #expect(fixture.scheduler.cancelledIDs.isEmpty)
        #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
    }

    @Test
    func initialSnoozeReusesDurableSecondStoreFirstWithoutDuplicatingIt() throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let initial = fixture.context(for: .initial)
        let secondID = try #require(fixture.loadedChain()?.pendingRequestIDs[.second])
        let requestCount = fixture.scheduler.requests.count
        let result = ReminderActionResultRecorder()
        fixture.resetEvents()
        fixture.store.onSave = { _ in fixture.recordEvent("save") }

        fixture.router.handleNotificationSnooze(initial, completion: result.record)

        #expect(result.values == [.accepted])
        #expect(fixture.scheduler.requests.count == requestCount)
        let chain = try #require(fixture.loadedChain())
        #expect(chain.stage == .secondScheduled)
        #expect(chain.pendingRequestIDs == [.second: secondID])
        #expect(fixture.events == ["save", "cancel", "remove"])
        #expect(fixture.scheduler.cancelledIDs == [initial.requestID])
        #expect(fixture.store.cleanupJournal.isEmpty)
        #expect(fixture.scheduler.removedDeliveredIDs == [initial.requestID])
    }

    @Test
    func initialSnoozeSaveFailureRetainsBothIdentitiesAndCleansNothing() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let prior = fixture.store.load()
        let result = ReminderActionResultRecorder()
        fixture.store.failingSaveCalls = [fixture.store.saveCount + 1]

        fixture.router.handleNotificationSnooze(
            fixture.context(for: .initial),
            completion: result.record
        )

        #expect(result.values == [.rejected])
        #expect(fixture.store.load() == prior)
        #expect(fixture.scheduler.cancelledIDs.isEmpty)
        #expect(fixture.scheduler.removedDeliveredIDs.isEmpty)
        #expect(fixture.diagnostics.hasSuppression(.persistenceFailure))
    }

    @Test
    func initialSnoozeCreatesMissingSecondTransactionallyAndCompletesOnce() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        let prior = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "initial"]
        )
        let initial = fixture.context(for: .initial)
        let result = ReminderActionResultRecorder()
        fixture.scheduler.deferredScheduleInvocations = [0]
        fixture.resetEvents()
        fixture.scheduler.onSchedule = { request, _ in
            fixture.recordEvent("schedule.\(request.context.role.rawValue)")
        }
        fixture.store.onSave = { _ in fixture.recordEvent("save") }

        fixture.router.handleNotificationSnooze(initial, completion: result.record)

        #expect(result.values.isEmpty)
        let request = try #require(fixture.scheduler.requests.first)
        #expect(request.context.role == .second)
        #expect(request.deliveryDate == fixture.now.addingTimeInterval(30 * 60))
        #expect(request.context.chainID == initial.chainID)
        #expect(fixture.store.load() == .loaded(prior))

        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))

        #expect(result.values == [.accepted])
        let chain = try #require(fixture.loadedChain())
        #expect(chain.stage == .secondScheduled)
        #expect(chain.pendingRequestIDs == [.second: request.identifier])
        #expect(fixture.events == ["schedule.second", "save", "cancel", "remove"])
        #expect(fixture.scheduler.cancelledIDs == [initial.requestID])

        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(result.values == [.accepted])
        #expect(fixture.loadedChain() == chain)
        #expect(!fixture.scheduler.cancelledIDs.contains(request.identifier))
    }

    @Test
    func missingSecondAddFailureRollsBackOnlyCandidateAndRetainsInitial() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        let prior = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "initial"]
        )
        fixture.scheduler.scheduleResults[0] = .failure(ReminderTestError.schedule(.second))
        let result = ReminderActionResultRecorder()

        fixture.router.handleNotificationSnooze(
            fixture.context(for: .initial),
            completion: result.record
        )

        let candidate = try #require(fixture.scheduler.requests.first?.identifier)
        #expect(result.values == [.rejected])
        #expect(fixture.loadedChain() == prior)
        #expect(fixture.scheduler.cancelledIDs == [candidate])
        #expect(fixture.scheduler.removedDeliveredIDs == [candidate])
        #expect(fixture.diagnostics.hasSuppression(.schedulingFailed))
    }

    @Test
    func missingSecondSaveFailureRollsBackCandidateButRetainsInitial() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        let prior = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "initial"]
        )
        fixture.store.failingSaveCalls = [fixture.store.saveCount + 1]
        let result = ReminderActionResultRecorder()

        fixture.router.handleNotificationSnooze(
            fixture.context(for: .initial),
            completion: result.record
        )

        let candidate = try #require(fixture.scheduler.requests.first?.identifier)
        #expect(result.values == [.rejected])
        #expect(fixture.loadedChain() == prior)
        #expect(fixture.scheduler.cancelledIDs == [candidate])
        #expect(fixture.scheduler.removedDeliveredIDs == [candidate])
        #expect(!fixture.scheduler.cancelledIDs.contains("initial"))
        #expect(fixture.diagnostics.hasSuppression(.persistenceFailure))
    }

    @Test
    func secondSnoozePersistsFinalBeforeCleaningAllSupersededIdentities() throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        fixture.clock.now = ReminderFixture.parse("2026-07-10T10:30:00-07:00")
        let second = fixture.context(for: .second)
        let priorIDs = Set(try #require(fixture.loadedChain()).pendingRequestIDs.values)
        let invocation = fixture.scheduler.requests.count
        fixture.scheduler.deferredScheduleInvocations = [invocation]
        let result = ReminderActionResultRecorder()
        fixture.resetEvents()
        var journalAtFinalSave: [String] = []
        fixture.scheduler.onSchedule = { request, _ in
            fixture.recordEvent("schedule.\(request.context.role.rawValue)")
        }
        fixture.store.onSave = { chain in
            fixture.recordEvent("save")
            if chain.stage == .finalScheduled {
                journalAtFinalSave = fixture.store.loadCleanupJournal().requestIDs
            }
        }

        fixture.router.handleNotificationSnooze(second, completion: result.record)

        let finalRequest = try #require(fixture.scheduler.requests.last)
        #expect(finalRequest.context.role == .final)
        #expect(finalRequest.deliveryDate == fixture.now.addingTimeInterval(30 * 60))
        #expect(result.values.isEmpty)
        fixture.scheduler.completeSchedule(invocation: invocation, with: .success(()))

        #expect(result.values == [.accepted])
        let chain = try #require(fixture.loadedChain())
        #expect(chain.stage == .finalScheduled)
        #expect(chain.pendingRequestIDs == [.final: finalRequest.identifier])
        #expect(
            Set(journalAtFinalSave)
                == priorIDs.union([finalRequest.identifier])
        )
        #expect(fixture.events == ["schedule.final", "save", "cancel", "remove"])
        #expect(Set(fixture.scheduler.cancelledIDs) == priorIDs)
        #expect(Set(fixture.scheduler.removedDeliveredIDs) == priorIDs)
        #expect(!fixture.scheduler.cancelledIDs.contains(finalRequest.identifier))
        #expect(fixture.store.cleanupJournal.isEmpty)
    }

    @Test(arguments: [false, true])
    func finalAddOrSaveFailureRetainsExactPriorChainAndCleansOnlyCandidate(
        persistenceFailure: Bool
    ) throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        fixture.clock.now = ReminderFixture.parse("2026-07-10T10:30:00-07:00")
        let prior = try #require(fixture.loadedChain())
        let priorIDs = Set(prior.pendingRequestIDs.values)
        let invocation = fixture.scheduler.requests.count
        if persistenceFailure {
            fixture.store.failingSaveCalls = [fixture.store.saveCount + 1]
        } else {
            fixture.scheduler.scheduleResults[invocation] = .failure(
                ReminderTestError.schedule(.final)
            )
        }
        let result = ReminderActionResultRecorder()

        fixture.router.handleNotificationSnooze(
            fixture.context(for: .second),
            completion: result.record
        )

        let candidate = try #require(fixture.scheduler.requests.last?.identifier)
        #expect(result.values == [.rejected])
        #expect(fixture.loadedChain() == prior)
        #expect(fixture.scheduler.cancelledIDs == [candidate])
        #expect(fixture.scheduler.removedDeliveredIDs == [candidate])
        #expect(priorIDs.isDisjoint(with: fixture.scheduler.cancelledIDs))
        #expect(
            fixture.diagnostics.hasSuppression(
                persistenceFailure ? .persistenceFailure : .schedulingFailed
            )
        )
    }

    @Test
    func finalAtBoundaryIsRejectedWithoutSchedulingOrMutatingPriorChain() throws {
        let fixture = ReminderFixture.startedAt("2026-07-10T23:00:00-07:00")
        fixture.clock.now = ReminderFixture.parse("2026-07-10T23:30:00-07:00")
        let prior = try #require(fixture.loadedChain())
        let count = fixture.scheduler.requests.count
        let result = ReminderActionResultRecorder()

        fixture.router.handleNotificationSnooze(
            fixture.context(for: .second),
            completion: result.record
        )

        #expect(result.values == [.rejected])
        #expect(fixture.scheduler.requests.count == count)
        #expect(fixture.loadedChain() == prior)
        #expect(fixture.scheduler.cancelledIDs.isEmpty)
        #expect(fixture.diagnostics.hasSuppression(.crossedDayBoundary))
    }

    @Test
    func paidInvalidatesInitialAddAndLateSuccessCannotResurrectChain() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [0]
        fixture.router.handleRegionEnter(regionID: "ignored")
        let candidate = try #require(fixture.scheduler.requests.first?.identifier)
        let paid = ReminderActionResultRecorder()

        fixture.router.handleUserMarkedPaid(completion: paid.record)

        #expect(paid.values == [.accepted])
        #expect(fixture.loadedChain()?.stage == .completed)
        #expect(fixture.scheduler.cancelledIDs.contains(candidate))
        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(fixture.loadedChain()?.stage == .completed)
        #expect(fixture.scheduler.requests.count == 1)
        #expect(paid.values == [.accepted])
    }

    @Test
    func paidInvalidatesSecondAddAndLateSuccessCannotResurrectChain() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredScheduleInvocations = [1]
        fixture.router.handleRegionEnter(regionID: "ignored")
        let initial = fixture.context(for: .initial)
        let secondCandidate = try #require(fixture.scheduler.requests.last?.identifier)
        let paid = ReminderActionResultRecorder()

        fixture.router.handleNotificationPaid(initial, completion: paid.record)

        #expect(paid.values == [.accepted])
        #expect(fixture.loadedChain()?.stage == .completed)
        #expect(fixture.scheduler.cancelledIDs.contains(initial.requestID))
        #expect(fixture.scheduler.cancelledIDs.contains(secondCandidate))
        fixture.scheduler.completeSchedule(invocation: 1, with: .success(()))
        #expect(fixture.loadedChain()?.stage == .completed)
        #expect(paid.values == [.accepted])
    }

    @Test
    func anotherActionInvalidatesDeferredSnoozeAndReleasesItsCompletionOnce() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        _ = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "initial"]
        )
        fixture.scheduler.deferredScheduleInvocations = [0]
        let snooze = ReminderActionResultRecorder()
        let paid = ReminderActionResultRecorder()
        fixture.router.handleNotificationSnooze(
            fixture.context(for: .initial),
            completion: snooze.record
        )
        let candidate = try #require(fixture.scheduler.requests.first?.identifier)

        fixture.router.handleUserMarkedPaid(completion: paid.record)

        #expect(snooze.values == [.rejected])
        #expect(paid.values == [.accepted])
        #expect(fixture.scheduler.cancelledIDs.contains(candidate))
        fixture.scheduler.completeSchedule(invocation: 0, with: .success(()))
        #expect(snooze.values == [.rejected])
        #expect(fixture.loadedChain()?.stage == .completed)
    }

    @Test
    func simultaneousPaidActionsYieldOneAcceptedAndOneRejectedCompletion() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let context = fixture.context(for: .initial)
        let results = ReminderActionResultRecorder()
        let barrier = ThreadBarrier(participants: 2)

        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            barrier.arriveAndWait()
            fixture.router.handleNotificationPaid(context, completion: results.record)
        }

        #expect(results.values.count == 2)
        #expect(results.values.filter { $0 == .accepted }.count == 1)
        #expect(results.values.filter { $0 == .rejected }.count == 1)
        #expect(fixture.loadedChain()?.stage == .completed)
    }

    @Test
    func paidBetweenInitialPrepareAndSchedulePreventsLateRegistration() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        let gate = ScheduleEntryGate(role: .initial)
        fixture.scheduler.beforeSchedule = gate.block
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            fixture.router.handleRegionEnter(regionID: "ignored")
            group.leave()
        }
        #expect(gate.waitUntilBlocked())

        let paid = ReminderActionResultRecorder()
        fixture.router.handleUserMarkedPaid(completion: paid.record)
        gate.release()
        #expect(group.wait(timeout: .now() + 2) == .success)
        #expect(paid.values == [.accepted])
        #expect(fixture.scheduler.requests.isEmpty)
        #expect(fixture.loadedChain()?.stage == .completed)
    }

    @Test
    func paidBetweenSecondPrepareAndSchedulePreventsLateRegistration() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        let gate = ScheduleEntryGate(role: .second)
        fixture.scheduler.beforeSchedule = gate.block
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            fixture.router.handleRegionEnter(regionID: "ignored")
            group.leave()
        }
        #expect(gate.waitUntilBlocked())
        let initial = fixture.context(for: .initial)

        let paid = ReminderActionResultRecorder()
        fixture.router.handleNotificationPaid(initial, completion: paid.record)
        gate.release()
        #expect(group.wait(timeout: .now() + 2) == .success)
        #expect(paid.values == [.accepted])
        #expect(fixture.scheduler.requests.map(\.context.role) == [.initial])
        #expect(fixture.loadedChain()?.stage == .completed)
    }

    @Test
    func paidBetweenActionPrepareAndScheduleRejectsSnoozeWithoutLateRequest() throws {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        _ = try fixture.seedChain(
            stage: .initialScheduled,
            requestIDs: [.initial: "initial"]
        )
        let gate = ScheduleEntryGate(role: .second)
        fixture.scheduler.beforeSchedule = gate.block
        let snooze = ReminderActionResultRecorder()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            fixture.router.handleNotificationSnooze(
                fixture.context(for: .initial),
                completion: snooze.record
            )
            group.leave()
        }
        #expect(gate.waitUntilBlocked())

        let paid = ReminderActionResultRecorder()
        fixture.router.handleUserMarkedPaid(completion: paid.record)
        gate.release()
        #expect(group.wait(timeout: .now() + 2) == .success)
        #expect(snooze.values == [.rejected])
        #expect(paid.values == [.accepted])
        #expect(fixture.scheduler.requests.isEmpty)
        #expect(fixture.loadedChain()?.stage == .completed)
    }
}

private final class ThreeCancellationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var nextIndex = 0
    private let blocked = [
        DispatchSemaphore(value: 0),
        DispatchSemaphore(value: 0),
        DispatchSemaphore(value: 0)
    ]
    private let resume = [
        DispatchSemaphore(value: 0),
        DispatchSemaphore(value: 0),
        DispatchSemaphore(value: 0)
    ]

    func blockNext() {
        let index = lock.withLock {
            defer { nextIndex += 1 }
            return nextIndex
        }
        guard blocked.indices.contains(index) else { return }
        blocked[index].signal()
        _ = resume[index].wait(timeout: .now() + 2)
    }

    func waitUntilBlocked(index: Int) -> Bool {
        blocked[index].wait(timeout: .now() + 2) == .success
    }

    func release(index: Int) {
        resume[index].signal()
    }
}

private extension Array where Element == DiagnosticEvent {
    func hasSuppression(_ reason: DiagnosticReminderSuppressionReason) -> Bool {
        contains { event in
            guard case .reminderSuppression(_, let actual) = event else { return false }
            return actual == reason
        }
    }
}
