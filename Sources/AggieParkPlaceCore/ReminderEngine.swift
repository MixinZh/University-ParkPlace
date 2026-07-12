import Foundation

struct ReminderNotificationRequest: Equatable, Sendable {
    let identifier: String
    let deliveryDate: Date
    let expiresAt: Date
    let title: String
    let body: String
    let categoryIdentifier: String
    let context: ReminderActionContext
}

protocol ReminderNotificationScheduling: AnyObject {
    func prepare(_ identifier: String)
    func preflight(completion: @escaping (Result<Void, Error>) -> Void)
    func schedule(
        _ request: ReminderNotificationRequest,
        completion: @escaping (Result<Void, Error>) -> Void
    )
    func cancelPending(_ identifiers: [String])
    func removeDelivered(_ identifiers: [String])
}

protocol GeofenceEntryRouting: AnyObject {
    func handleRegionEnter(regionID: String)
    func handleRegionInside(regionID: String)
    func isFlowActiveToday() -> Bool
}

/// Owns the durable start of a parking-reminder chain.
///
/// The region identifier is deliberately accepted only at the ingress boundary:
/// it is never copied into a request, persisted, or included in diagnostics.
final class GeofenceEventRouter: GeofenceEntryRouting, @unchecked Sendable {
    private struct StartAttempt {
        let token: UUID
        let ingressDate: Date
        let flowDay: String
        let expiresAt: Date
        let chainID: UUID
        let initialID: String
        let secondID: String

        var initialDeliveryDate: Date {
            ingressDate.addingTimeInterval(1)
        }

        var secondDeliveryDate: Date {
            ingressDate.addingTimeInterval(30 * 60)
        }
    }

    private struct ActionAttempt {
        let token: UUID
        let priorChain: ReminderChain
        let candidateRole: ReminderRole
        let candidateID: String
        let deliveryDate: Date
        let completion: (ReminderActionResult) -> Void
    }

    private struct ReconciliationPhase {
        let token: UUID
        let actionCompletion: ((ReminderActionResult) -> Void)?
    }

    private enum Phase {
        case idle
        case cleaning(StartAttempt)
        case reconciling(ReconciliationPhase)
        case preflighting(StartAttempt)
        case addingInitial(StartAttempt)
        case addingSecond(StartAttempt, durableInitial: ReminderChain)
        case addingAction(ActionAttempt)
    }

    private enum InitialCompletionAction {
        case ignore
        case cancelCandidate(StartAttempt, DiagnosticReminderSuppressionReason)
        case finish
        case addSecond(StartAttempt, ReminderChain)
    }

    private enum SecondCompletionAction {
        case ignore
        case cancelCandidate(StartAttempt, DiagnosticReminderSuppressionReason)
        case clearExpired(StartAttempt, ReminderChain)
        case finish
    }

    private enum ActionStart {
        case reject(DiagnosticReminderSuppressionReason)
        case accept(cleanupIDs: [String], owner: UUID)
        case schedule(ActionAttempt)
    }

    private enum PaidAction {
        case reject(DiagnosticReminderSuppressionReason)
        case accept(
            cleanupIDs: [String],
            owner: UUID,
            invalidatedCompletion: ((ReminderActionResult) -> Void)?
        )
    }

    private enum ActionCandidateCompletionAction {
        case ignore
        case reject(ActionAttempt, DiagnosticReminderSuppressionReason)
        case accept(ActionAttempt, cleanupIDs: [String])
        case expire(ActionAttempt, cleanupIDs: [String])
    }

    private struct PhaseInvalidation {
        var identifiers: [String] = []
        var actionCompletion: ((ReminderActionResult) -> Void)?
    }

    private struct PhaseReconciliationState {
        var requiresCleanup = false
        var identifiers: [String] = []
        var actionCompletion: ((ReminderActionResult) -> Void)?
    }

    private let clock: AppClock
    private let day: ParkingDayCalculating
    private let store: ReminderChainPersisting
    private let scheduler: ReminderNotificationScheduling
    private let recordDiagnostic: (DiagnosticEvent) -> Void
    private let onDurableStateChanged: (DiagnosticReminderStage) -> Void
    private let lock = NSLock()
    private var phase: Phase = .idle

    init(
        clock: AppClock,
        day: ParkingDayCalculating,
        store: ReminderChainPersisting,
        scheduler: ReminderNotificationScheduling,
        recordDiagnostic: @escaping (DiagnosticEvent) -> Void,
        onDurableStateChanged: @escaping (DiagnosticReminderStage) -> Void = { _ in }
    ) {
        self.clock = clock
        self.day = day
        self.store = store
        self.scheduler = scheduler
        self.recordDiagnostic = recordDiagnostic
        self.onDurableStateChanged = onDurableStateChanged
    }

    func handleRegionEnter(regionID _: String) {
        startChainIfEligible()
    }

    func handleRegionInside(regionID _: String) {
        startChainIfEligible()
    }

    func isFlowActiveToday() -> Bool {
        lock.withLock {
            let now = clock.now
            guard isSupported(now),
                  case .loaded(let chain) = store.load(),
                  chain.flowDay == day.identifier(for: now),
                  now < chain.expiresAt else {
                return false
            }
            return chain.stage != .completed
        }
    }

    func isPaidToday() -> Bool {
        lock.withLock {
            let now = clock.now
            guard isSupported(now),
                  case .loaded(let chain) = store.load(),
                  chain.flowDay == day.identifier(for: now),
                  now < chain.expiresAt else {
                return false
            }
            return chain.stage == .completed
        }
    }

    func currentDiagnosticStage() -> DiagnosticReminderStage {
        lock.withLock {
            guard case .loaded(let chain) = store.load() else { return .none }
            switch chain.stage {
            case .initialScheduled: return .initialScheduled
            case .secondScheduled: return .secondScheduled
            case .finalScheduled: return .finalScheduled
            case .completed: return .completed
            }
        }
    }

    func handleUserMarkedPaid(
        completion: @escaping (ReminderActionResult) -> Void
    ) {
        handlePaid(context: nil, completion: completion)
    }

    func handleUserSnooze(
        completion: @escaping (ReminderActionResult) -> Void
    ) {
        reconcileDayBoundary()
        let context: ReminderActionContext? = lock.withLock {
            let now = clock.now
            guard isSupported(now),
                  case .loaded(let chain) = store.load(),
                  chain.flowDay == day.identifier(for: now),
                  now < chain.expiresAt else { return nil }
            let role: ReminderRole
            let requestID: String
            if let initial = chain.pendingRequestIDs[.initial] {
                role = .initial
                requestID = initial
            } else if let second = chain.pendingRequestIDs[.second] {
                role = .second
                requestID = second
            } else {
                return nil
            }
            return ReminderActionContext(
                requestID: requestID,
                chainID: chain.chainID,
                flowDay: chain.flowDay,
                role: role
            )
        }
        guard let context else {
            // Midnight can occur after the first reconciliation but before
            // this locked validation. Retry cleanup before returning stale.
            reconcileDayBoundary()
            diagnose(.staleAction, at: clock.now)
            completion(.rejected)
            return
        }
        handleNotificationSnooze(context, completion: completion)
    }

    func handleNotificationPaid(
        _ context: ReminderActionContext,
        completion: @escaping (ReminderActionResult) -> Void
    ) {
        handlePaid(context: context, completion: completion)
    }

    func handleNotificationOpen(
        _ context: ReminderActionContext,
        completion: @escaping (ReminderActionResult) -> Void
    ) {
        reconcileDayBoundary()
        let accepted = lock.withLock {
            let now = clock.now
            return validatedChainLocked(for: context, now: now) != nil
        }
        if accepted {
            completion(.accepted)
        } else {
            reconcileDayBoundary()
            diagnose(.staleAction, at: clock.now)
            completion(.rejected)
        }
    }

    func handleNotificationSnooze(
        _ context: ReminderActionContext,
        completion: @escaping (ReminderActionResult) -> Void
    ) {
        reconcileDayBoundary()
        var observedAt: Date?
        let action: ActionStart = lock.withLock {
            let now = clock.now
            observedAt = now
            guard isSupported(now) else {
                return .reject(.crossedDayBoundary)
            }
            guard case .idle = phase,
                  let chain = validatedChainLocked(for: context, now: now) else {
                return .reject(.staleAction)
            }

            switch context.role {
            case .initial:
                if let durableSecond = chain.pendingRequestIDs[.second] {
                    let owner = UUID()
                    var next = chain
                    next.stage = .secondScheduled
                    next.pendingRequestIDs = [.second: durableSecond]
                    do {
                        try store.recordCleanupCandidates(
                            [context.requestID],
                            owner: owner
                        )
                        try store.save(next)
                        return .accept(
                            cleanupIDs: [context.requestID],
                            owner: owner
                        )
                    } catch {
                        try? store.subtractCleanupCandidates(
                            [context.requestID],
                            owner: owner
                        )
                        return .reject(.persistenceFailure)
                    }
                }
                let deliveryDate = now.addingTimeInterval(30 * 60)
                guard deliveryDate < chain.expiresAt else {
                    return .reject(.crossedDayBoundary)
                }
                let attempt = ActionAttempt(
                    token: UUID(),
                    priorChain: chain,
                    candidateRole: .second,
                    candidateID: UUID().uuidString,
                    deliveryDate: deliveryDate,
                    completion: completion
                )
                do {
                    try store.recordCleanupCandidates(
                        Array(chain.pendingRequestIDs.values)
                            + [attempt.candidateID],
                        owner: attempt.token
                    )
                } catch {
                    return .reject(.persistenceFailure)
                }
                scheduler.prepare(attempt.candidateID)
                phase = .addingAction(attempt)
                return .schedule(attempt)

            case .second:
                let deliveryDate = now.addingTimeInterval(30 * 60)
                guard deliveryDate < chain.expiresAt else {
                    return .reject(.crossedDayBoundary)
                }
                let attempt = ActionAttempt(
                    token: UUID(),
                    priorChain: chain,
                    candidateRole: .final,
                    candidateID: UUID().uuidString,
                    deliveryDate: deliveryDate,
                    completion: completion
                )
                do {
                    try store.recordCleanupCandidates(
                        Array(chain.pendingRequestIDs.values)
                            + [attempt.candidateID],
                        owner: attempt.token
                    )
                } catch {
                    return .reject(.persistenceFailure)
                }
                scheduler.prepare(attempt.candidateID)
                phase = .addingAction(attempt)
                return .schedule(attempt)

            case .final:
                return .reject(.staleAction)
            }
        }
        let actionDate = observedAt ?? clock.now

        switch action {
        case .reject(let reason):
            reconcileDayBoundary()
            diagnose(reason, at: actionDate)
            completion(.rejected)

        case .accept(let cleanupIDs, let owner):
            cancelEverywhere(cleanupIDs)
            releaseCleanupLease(cleanupIDs, owner: owner, at: actionDate)
            onDurableStateChanged(.secondScheduled)
            completion(.accepted)

        case .schedule(let attempt):
            let request = request(
                role: attempt.candidateRole,
                id: attempt.candidateID,
                deliveryDate: attempt.deliveryDate,
                chain: attempt.priorChain
            )
            scheduler.schedule(request) { [weak self] result in
                self?.handleActionCandidateCompletion(result, attempt: attempt)
            }
        }
    }

    func handleLifecycleEntry(_ entry: ReminderLifecycleEntry) {
        _ = entry
        reconcileDayBoundary()
    }

    func reconcileDayBoundary() {
        let reconciliationToken = UUID()

        struct Reconciliation {
            let identifiers: [String]
            let journalLeases: [ReminderCleanupLease]
            let resetCorruptJournal: Bool
            let clearMainChain: Bool
            let publishesNoDurableChain: Bool
            let reason: DiagnosticReminderSuppressionReason?
            let actionCompletion: ((ReminderActionResult) -> Void)?
            let observedAt: Date
        }

        var unsupportedDate: Date?
        let reconciliation: Reconciliation? = lock.withLock {
            guard case .reconciling = phase else {
                let now = clock.now
                guard isSupported(now) else {
                    unsupportedDate = now
                    return nil
                }
                return buildReconciliationLocked(now: now)
            }
            return nil
        }

        func buildReconciliationLocked(now: Date) -> Reconciliation? {
            let currentDay = day.identifier(for: now)
            let loadResult = store.load()
            let storeCleanup: Bool
            let storeIDs: [String]
            let validPendingIDs: Set<String>
            let reason: DiagnosticReminderSuppressionReason
            switch loadResult {
            case .empty:
                storeCleanup = false
                storeIDs = []
                validPendingIDs = []
                reason = .expiredChainCleanup
            case .corrupt(let knownRequestIDs):
                storeCleanup = true
                storeIDs = knownRequestIDs
                validPendingIDs = []
                reason = .corruptStateCleanup
            case .loaded(let chain):
                storeCleanup = chain.flowDay != currentDay || now >= chain.expiresAt
                storeIDs = storeCleanup
                    ? Array(chain.pendingRequestIDs.values)
                    : []
                validPendingIDs = storeCleanup
                    ? []
                    : Set(chain.pendingRequestIDs.values)
                reason = .expiredChainCleanup
            }

            let phaseState = phaseReconciliationStateLocked(
                now: now,
                currentDay: currentDay
            )
            let cleanupJournal = store.loadCleanupJournal()
            let phaseIsIdle: Bool
            if case .idle = phase {
                phaseIsIdle = true
            } else {
                phaseIsIdle = false
            }
            let recoverJournal = phaseIsIdle
                && (!cleanupJournal.isEmpty || cleanupJournal.requiresReset)
            let orphanedJournalIDs = recoverJournal
                ? cleanupJournal.requestIDs.filter {
                    !validPendingIDs.contains($0)
                }
                : []
            let requiresFullCleanup = storeCleanup || phaseState.requiresCleanup
            guard requiresFullCleanup || recoverJournal else { return nil }

            let identifiers = canonicalIdentifiers(
                storeIDs
                    + phaseState.identifiers
                    + (requiresFullCleanup
                        ? cleanupJournal.requestIDs
                        : orphanedJournalIDs)
            )
            phase = .reconciling(
                ReconciliationPhase(
                    token: reconciliationToken,
                    actionCompletion: phaseState.actionCompletion
                )
            )
            return Reconciliation(
                identifiers: identifiers,
                journalLeases: cleanupJournal.leases,
                resetCorruptJournal: cleanupJournal.requiresReset,
                clearMainChain: requiresFullCleanup,
                publishesNoDurableChain: requiresFullCleanup,
                reason: requiresFullCleanup
                    ? reason
                    : (orphanedJournalIDs.isEmpty ? nil : .corruptStateCleanup),
                actionCompletion: phaseState.actionCompletion,
                observedAt: now
            )
        }

        if let unsupportedDate {
            diagnose(.crossedDayBoundary, at: unsupportedDate)
            return
        }
        guard let reconciliation else { return }
        cancelEverywhere(reconciliation.identifiers)
        var journalPersistenceFailed = false
        let completed = lock.withLock {
            guard case .reconciling(let current) = phase,
                  current.token == reconciliationToken else { return false }
            if reconciliation.clearMainChain {
                store.clear()
            }
            if reconciliation.resetCorruptJournal {
                do {
                    try store.clearCleanupJournal()
                } catch {
                    journalPersistenceFailed = true
                }
            } else {
                for lease in reconciliation.journalLeases {
                    do {
                        try store.subtractCleanupCandidates(
                            lease.requestIDs,
                            owner: lease.token
                        )
                    } catch {
                        journalPersistenceFailed = true
                    }
                }
            }
            phase = .idle
            return true
        }
        guard completed else { return }
        if reconciliation.publishesNoDurableChain {
            onDurableStateChanged(.none)
        }
        reconciliation.actionCompletion?(.rejected)
        if let reason = reconciliation.reason {
            diagnose(reason, at: reconciliation.observedAt)
        }
        if journalPersistenceFailed {
            diagnose(.persistenceFailure, at: reconciliation.observedAt)
        }
    }

    private func handlePaid(
        context: ReminderActionContext?,
        completion: @escaping (ReminderActionResult) -> Void
    ) {
        reconcileDayBoundary()
        var observedAt: Date?
        let action: PaidAction = lock.withLock {
            let now = clock.now
            observedAt = now
            guard isSupported(now) else {
                return .reject(.crossedDayBoundary)
            }
            switch phase {
            case .reconciling, .cleaning:
                return .reject(.staleAction)
            default:
                break
            }
            let currentChain: ReminderChain?
            switch store.load() {
            case .loaded(let chain):
                currentChain = chain
            case .empty, .corrupt:
                currentChain = nil
            }

            if let context,
               validatedChainLocked(for: context, now: now) == nil {
                return .reject(.staleAction)
            }

            let completed: ReminderChain
            if let currentChain,
               currentChain.flowDay == day.identifier(for: now),
               now < currentChain.expiresAt {
                completed = ReminderChain(
                    chainID: currentChain.chainID,
                    flowDay: currentChain.flowDay,
                    createdAt: currentChain.createdAt,
                    expiresAt: currentChain.expiresAt,
                    stage: .completed,
                    pendingRequestIDs: [:]
                )
            } else {
                completed = ReminderChain(
                    chainID: UUID(),
                    flowDay: day.identifier(for: now),
                    createdAt: now,
                    expiresAt: day.nextBoundary(after: now),
                    stage: .completed,
                    pendingRequestIDs: [:]
                )
            }

            let invalidation = phaseInvalidationLocked()
            let durableIDs = currentChain.map {
                Array($0.pendingRequestIDs.values)
            } ?? []
            let cleanupIDs = canonicalIdentifiers(
                durableIDs + invalidation.identifiers
            )
            let cleanupOwner = UUID()
            do {
                try store.recordCleanupCandidates(
                    cleanupIDs,
                    owner: cleanupOwner
                )
                try store.save(completed)
            } catch {
                try? store.subtractCleanupCandidates(
                    cleanupIDs,
                    owner: cleanupOwner
                )
                return .reject(.persistenceFailure)
            }

            phase = .idle
            return .accept(
                cleanupIDs: cleanupIDs,
                owner: cleanupOwner,
                invalidatedCompletion: invalidation.actionCompletion
            )
        }
        let actionDate = observedAt ?? clock.now

        switch action {
        case .reject(let reason):
            reconcileDayBoundary()
            diagnose(reason, at: actionDate)
            completion(.rejected)

        case .accept(
            let cleanupIDs,
            let owner,
            let invalidatedCompletion
        ):
            cancelEverywhere(cleanupIDs)
            releaseCleanupLease(cleanupIDs, owner: owner, at: actionDate)
            onDurableStateChanged(.completed)
            invalidatedCompletion?(.rejected)
            completion(.accepted)
        }
    }

    private func handleActionCandidateCompletion(
        _ result: Result<Void, Error>,
        attempt: ActionAttempt
    ) {
        var staleCallback = false
        var staleCandidateIsDurable = false
        let action: ActionCandidateCompletionAction = lock.withLock {
            guard case .addingAction(let current) = phase,
                  current.token == attempt.token else {
                staleCallback = true
                let now = clock.now
                if isSupported(now),
                   case .loaded(let chain) = store.load(),
                   chain.flowDay == day.identifier(for: now),
                   now < chain.expiresAt,
                   chain.pendingRequestIDs[attempt.candidateRole]
                    == attempt.candidateID {
                    staleCandidateIsDurable = true
                }
                return .ignore
            }

            let now = clock.now
            guard isSupported(now),
                  now < attempt.priorChain.expiresAt,
                  day.identifier(for: now) == attempt.priorChain.flowDay else {
                phase = .reconciling(
                    ReconciliationPhase(
                        token: attempt.token,
                        actionCompletion: attempt.completion
                    )
                )
                return .expire(
                    attempt,
                    cleanupIDs: canonicalIdentifiers(
                        Array(attempt.priorChain.pendingRequestIDs.values)
                            + [attempt.candidateID]
                    )
                )
            }

            guard case .success = result else {
                phase = .idle
                return .reject(attempt, .schedulingFailed)
            }

            var next = attempt.priorChain
            switch attempt.candidateRole {
            case .second:
                next.stage = .secondScheduled
                next.pendingRequestIDs = [.second: attempt.candidateID]
            case .final:
                next.stage = .finalScheduled
                next.pendingRequestIDs = [.final: attempt.candidateID]
            case .initial:
                phase = .idle
                return .reject(attempt, .schedulingFailed)
            }

            do {
                try store.save(next)
                phase = .idle
                return .accept(
                    attempt,
                    cleanupIDs: Array(
                        attempt.priorChain.pendingRequestIDs.values
                    )
                )
            } catch {
                phase = .idle
                return .reject(attempt, .persistenceFailure)
            }
        }

        let callbackDate = clock.now
        if staleCallback {
            if !staleCandidateIsDurable {
                cancelEverywhere([attempt.candidateID])
            }
            releaseCleanupLease(
                [attempt.candidateID],
                owner: attempt.token,
                at: callbackDate
            )
            diagnose(.staleOrDuplicateCallback, at: callbackDate)
        }

        switch action {
        case .ignore:
            return

        case .reject(let attempt, let reason):
            cancelEverywhere([attempt.candidateID])
            releaseCleanupLease(
                Array(attempt.priorChain.pendingRequestIDs.values)
                    + [attempt.candidateID],
                owner: attempt.token,
                at: callbackDate
            )
            diagnose(reason, at: callbackDate)
            attempt.completion(.rejected)

        case .accept(let attempt, let cleanupIDs):
            cancelEverywhere(cleanupIDs)
            releaseCleanupLease(
                cleanupIDs + [attempt.candidateID],
                owner: attempt.token,
                at: callbackDate
            )
            onDurableStateChanged(
                attempt.candidateRole == .final
                    ? .finalScheduled
                    : .secondScheduled
            )
            attempt.completion(.accepted)

        case .expire(let attempt, let cleanupIDs):
            cancelEverywhere(cleanupIDs)
            let completed = lock.withLock {
                guard case .reconciling(let token) = phase,
                      token.token == attempt.token else { return false }
                store.clear()
                phase = .idle
                return true
            }
            guard completed else { return }
            releaseCleanupLease(
                cleanupIDs,
                owner: attempt.token,
                at: callbackDate
            )
            onDurableStateChanged(.none)
            diagnose(.crossedDayBoundary, at: callbackDate)
            attempt.completion(.rejected)
        }
    }

    private func validatedChainLocked(
        for context: ReminderActionContext,
        now: Date
    ) -> ReminderChain? {
        guard isSupported(now),
              case .loaded(let chain) = store.load(),
              chain.flowDay == day.identifier(for: now),
              now < chain.expiresAt,
              chain.flowDay == context.flowDay,
              chain.chainID == context.chainID,
              chain.pendingRequestIDs[context.role] == context.requestID else {
            return nil
        }
        return chain
    }

    private func phaseInvalidationLocked() -> PhaseInvalidation {
        switch phase {
        case .idle:
            return PhaseInvalidation()
        case .reconciling(let reconciliation):
            return PhaseInvalidation(
                actionCompletion: reconciliation.actionCompletion
            )
        case .cleaning(let attempt):
            return PhaseInvalidation(
                identifiers: [attempt.initialID, attempt.secondID]
            )
        case .preflighting:
            return PhaseInvalidation()
        case .addingInitial(let attempt):
            return PhaseInvalidation(
                identifiers: [attempt.initialID]
            )
        case .addingSecond(let attempt, let durableInitial):
            return PhaseInvalidation(
                identifiers: Array(durableInitial.pendingRequestIDs.values)
                    + [attempt.secondID]
            )
        case .addingAction(let attempt):
            return PhaseInvalidation(
                identifiers: Array(attempt.priorChain.pendingRequestIDs.values)
                    + [attempt.candidateID],
                actionCompletion: attempt.completion
            )
        }
    }

    private func phaseReconciliationStateLocked(
        now: Date,
        currentDay: String
    ) -> PhaseReconciliationState {
        func expired(flowDay: String, expiresAt: Date) -> Bool {
            flowDay != currentDay || now >= expiresAt
        }

        switch phase {
        case .idle, .reconciling:
            return PhaseReconciliationState()

        case .cleaning(let attempt),
             .preflighting(let attempt),
             .addingInitial(let attempt):
            guard expired(
                flowDay: attempt.flowDay,
                expiresAt: attempt.expiresAt
            ) else { return PhaseReconciliationState() }
            let identifiers: [String]
            if case .addingInitial = phase {
                identifiers = [attempt.initialID]
            } else {
                identifiers = []
            }
            return PhaseReconciliationState(
                requiresCleanup: true,
                identifiers: identifiers
            )

        case .addingSecond(let attempt, let durableInitial):
            guard expired(
                flowDay: attempt.flowDay,
                expiresAt: attempt.expiresAt
            ) else { return PhaseReconciliationState() }
            return PhaseReconciliationState(
                requiresCleanup: true,
                identifiers: Array(durableInitial.pendingRequestIDs.values)
                    + [attempt.secondID]
            )

        case .addingAction(let attempt):
            guard expired(
                flowDay: attempt.priorChain.flowDay,
                expiresAt: attempt.priorChain.expiresAt
            ) else { return PhaseReconciliationState() }
            return PhaseReconciliationState(
                requiresCleanup: true,
                identifiers: Array(attempt.priorChain.pendingRequestIDs.values)
                    + [attempt.candidateID],
                actionCompletion: attempt.completion
            )
        }
    }

    private func canonicalIdentifiers(_ identifiers: [String]) -> [String] {
        Array(Set(identifiers.filter { !$0.isEmpty })).sorted()
    }

    private func startChainIfEligible() {
        enum StartAction {
            case busy(Date)
            case suppress(Date)
            case unsupported(Date)
            case preflight(StartAttempt)
            case clean(
                StartAttempt,
                identifiers: [String],
                snapshot: ReminderCleanupJournalSnapshot,
                reason: DiagnosticReminderSuppressionReason
            )
        }

        var busyRetryRemaining = 1
        while true {
            reconcileDayBoundary()
            let action: StartAction = lock.withLock {
                // The attempt timeline is captured only after this decision
                // owns the router lock; a pre-lock time sample can become stale
                // while another transition is finishing at midnight.
                let ingressDate = clock.now
                guard isSupported(ingressDate) else {
                    return .unsupported(ingressDate)
                }
                guard case .idle = phase else {
                    return .busy(ingressDate)
                }

                let attempt = StartAttempt(
                    token: UUID(),
                    ingressDate: ingressDate,
                    flowDay: day.identifier(for: ingressDate),
                    expiresAt: day.nextBoundary(after: ingressDate),
                    chainID: UUID(),
                    initialID: UUID().uuidString,
                    secondID: UUID().uuidString
                )

                switch store.load() {
                case .empty:
                    phase = .preflighting(attempt)
                    return .preflight(attempt)

                case .corrupt(let knownRequestIDs):
                    return prepareStartCleanupLocked(
                        attempt: attempt,
                        storeIDs: knownRequestIDs,
                        reason: .corruptStateCleanup
                    )

                case .loaded(let chain):
                    if chain.flowDay == attempt.flowDay,
                       ingressDate < chain.expiresAt {
                        return .suppress(ingressDate)
                    }
                    return prepareStartCleanupLocked(
                        attempt: attempt,
                        storeIDs: Array(chain.pendingRequestIDs.values),
                        reason: .expiredChainCleanup
                    )
                }
            }

            func prepareStartCleanupLocked(
                attempt: StartAttempt,
                storeIDs: [String],
                reason: DiagnosticReminderSuppressionReason
            ) -> StartAction {
                let snapshot = store.loadCleanupJournal()
                let identifiers = canonicalIdentifiers(
                    storeIDs + snapshot.requestIDs
                )
                phase = .cleaning(attempt)
                return .clean(
                    attempt,
                    identifiers: identifiers,
                    snapshot: snapshot,
                    reason: reason
                )
            }

            switch action {
            case .busy(let observedAt):
                guard busyRetryRemaining > 0 else {
                    diagnose(.chainAlreadyActiveOrCapped, at: observedAt)
                    return
                }
                busyRetryRemaining -= 1
                continue

            case .suppress(let observedAt):
                diagnose(.chainAlreadyActiveOrCapped, at: observedAt)
                return

            case .unsupported(let observedAt):
                diagnose(.schedulingFailed, at: observedAt)
                return

            case .preflight(let attempt):
                runPreflight(for: attempt)
                return

            case .clean(
                let attempt,
                let identifiers,
                let snapshot,
                let reason
            ):
                cancelEverywhere(identifiers)
                var journalPersistenceFailed = false
                var corruptJournalResetFailed = false
                let shouldContinue = lock.withLock {
                    guard case .cleaning(let current) = phase,
                          current.token == attempt.token else { return false }
                    store.clear()
                    if snapshot.requiresReset {
                        do {
                            try store.clearCleanupJournal()
                        } catch {
                            journalPersistenceFailed = true
                            corruptJournalResetFailed = true
                        }
                    } else {
                        for lease in snapshot.leases {
                            do {
                                try store.subtractCleanupCandidates(
                                    lease.requestIDs,
                                    owner: lease.token
                                )
                            } catch {
                                journalPersistenceFailed = true
                            }
                        }
                    }
                    phase = corruptJournalResetFailed
                        ? .idle
                        : .preflighting(attempt)
                    return true
                }
                guard shouldContinue else { return }
                onDurableStateChanged(.none)
                diagnose(reason, at: attempt.ingressDate)
                if journalPersistenceFailed {
                    diagnose(.persistenceFailure, at: attempt.ingressDate)
                }
                guard !corruptJournalResetFailed else { return }
                runPreflight(for: attempt)
                return
            }
        }
    }

    private func runPreflight(for attempt: StartAttempt) {
        scheduler.preflight { [weak self] result in
            self?.handlePreflightCompletion(result, attempt: attempt)
        }
    }

    private func handlePreflightCompletion(
        _ result: Result<Void, Error>,
        attempt: StartAttempt
    ) {
        var suppression: DiagnosticReminderSuppressionReason?
        let shouldSchedule: Bool = lock.withLock {
            guard case .preflighting(let current) = phase,
                  current.token == attempt.token else {
                suppression = .staleOrDuplicateCallback
                return false
            }

            guard case .success = result else {
                phase = .idle
                suppression = .notificationSettings
                return false
            }

            let now = clock.now
            guard isSupported(now),
                  now < attempt.expiresAt,
                  day.identifier(for: now) == attempt.flowDay,
                  attempt.initialDeliveryDate < attempt.expiresAt else {
                phase = .idle
                suppression = .crossedDayBoundary
                return false
            }

            do {
                try store.recordCleanupCandidates(
                    [attempt.initialID],
                    owner: attempt.token
                )
            } catch {
                phase = .idle
                suppression = .persistenceFailure
                return false
            }
            scheduler.prepare(attempt.initialID)
            phase = .addingInitial(attempt)
            return true
        }

        if let suppression {
            diagnose(suppression, at: clock.now)
        }
        guard shouldSchedule else { return }

        let chain = initialChain(for: attempt)
        let request = request(
            role: .initial,
            id: attempt.initialID,
            deliveryDate: attempt.initialDeliveryDate,
            chain: chain
        )
        scheduler.schedule(request) { [weak self] result in
            self?.handleInitialCompletion(result, attempt: attempt)
        }
    }

    private func handleInitialCompletion(
        _ result: Result<Void, Error>,
        attempt: StartAttempt
    ) {
        var staleCallback = false
        var staleCandidateIsDurable = false
        var journalPersistenceFailed = false
        let action: InitialCompletionAction = lock.withLock {
            guard case .addingInitial(let current) = phase,
                  current.token == attempt.token else {
                staleCallback = true
                let now = clock.now
                if isSupported(now),
                   case .loaded(let chain) = store.load(),
                   chain.flowDay == day.identifier(for: now),
                   now < chain.expiresAt,
                   chain.pendingRequestIDs[.initial] == attempt.initialID {
                    staleCandidateIsDurable = true
                }
                return .ignore
            }

            let now = clock.now
            guard isSupported(now),
                  now < attempt.expiresAt,
                  day.identifier(for: now) == attempt.flowDay else {
                phase = .idle
                return .cancelCandidate(attempt, .crossedDayBoundary)
            }

            guard case .success = result else {
                phase = .idle
                return .cancelCandidate(attempt, .schedulingFailed)
            }

            let durableInitial = initialChain(for: attempt)
            do {
                try store.save(durableInitial)
            } catch {
                // A failed first save must never leave a request that the app
                // cannot identify and cancel on the next lifecycle boundary.
                store.clear()
                phase = .idle
                return .cancelCandidate(attempt, .persistenceFailure)
            }

            do {
                try store.subtractCleanupCandidates(
                    [attempt.initialID],
                    owner: attempt.token
                )
            } catch {
                journalPersistenceFailed = true
            }

            guard attempt.secondDeliveryDate < attempt.expiresAt else {
                phase = .idle
                return .finish
            }

            do {
                try store.recordCleanupCandidates(
                    [attempt.secondID],
                    owner: attempt.token
                )
            } catch {
                journalPersistenceFailed = true
                phase = .idle
                return .finish
            }
            scheduler.prepare(attempt.secondID)
            phase = .addingSecond(attempt, durableInitial: durableInitial)
            return .addSecond(attempt, durableInitial)
        }

        let callbackDate = clock.now
        if staleCallback {
            if !staleCandidateIsDurable {
                cancelEverywhere([attempt.initialID])
            }
            releaseCleanupLease(
                [attempt.initialID],
                owner: attempt.token,
                at: callbackDate
            )
            diagnose(.staleOrDuplicateCallback, at: callbackDate)
        }
        if journalPersistenceFailed {
            diagnose(.persistenceFailure, at: callbackDate)
        }

        switch action {
        case .ignore:
            return

        case .finish:
            onDurableStateChanged(.initialScheduled)
            return

        case .cancelCandidate(let attempt, let reason):
            cancelEverywhere([attempt.initialID])
            releaseCleanupLease(
                [attempt.initialID],
                owner: attempt.token,
                at: callbackDate
            )
            if reason == .persistenceFailure {
                onDurableStateChanged(.none)
            }
            diagnose(reason, at: callbackDate)

        case .addSecond(let attempt, let durableInitial):
            onDurableStateChanged(.initialScheduled)
            let request = request(
                role: .second,
                id: attempt.secondID,
                deliveryDate: attempt.secondDeliveryDate,
                chain: durableInitial
            )
            scheduler.schedule(request) { [weak self] result in
                self?.handleSecondCompletion(result, attempt: attempt)
            }
        }
    }

    private func handleSecondCompletion(
        _ result: Result<Void, Error>,
        attempt: StartAttempt
    ) {
        var staleCallback = false
        var staleCandidateIsDurable = false
        let action: SecondCompletionAction = lock.withLock {
            guard case .addingSecond(let current, let durableInitial) = phase,
                  current.token == attempt.token else {
                staleCallback = true
                let now = clock.now
                if isSupported(now),
                   case .loaded(let chain) = store.load(),
                   chain.flowDay == day.identifier(for: now),
                   now < chain.expiresAt,
                   chain.pendingRequestIDs[.second] == attempt.secondID {
                    staleCandidateIsDurable = true
                }
                return .ignore
            }

            let now = clock.now
            guard isSupported(now),
                  now < attempt.expiresAt,
                  day.identifier(for: now) == attempt.flowDay else {
                phase = .cleaning(attempt)
                return .clearExpired(attempt, durableInitial)
            }

            guard case .success = result else {
                phase = .idle
                return .cancelCandidate(attempt, .schedulingFailed)
            }

            var complete = durableInitial
            complete.stage = .secondScheduled
            complete.pendingRequestIDs[.second] = attempt.secondID
            do {
                try store.save(complete)
                phase = .idle
                return .finish
            } catch {
                // The store contract is atomic: a failed update retains the
                // exact durable initial chain written above.
                phase = .idle
                return .cancelCandidate(attempt, .persistenceFailure)
            }
        }

        let callbackDate = clock.now
        if staleCallback {
            if !staleCandidateIsDurable {
                cancelEverywhere([attempt.secondID])
            }
            releaseCleanupLease(
                [attempt.secondID],
                owner: attempt.token,
                at: callbackDate
            )
            diagnose(.staleOrDuplicateCallback, at: callbackDate)
        }

        if case .cancelCandidate(let attempt, let reason) = action {
            cancelEverywhere([attempt.secondID])
            releaseCleanupLease(
                [attempt.secondID],
                owner: attempt.token,
                at: callbackDate
            )
            diagnose(reason, at: callbackDate)
        } else if case .finish = action {
            releaseCleanupLease(
                [attempt.secondID],
                owner: attempt.token,
                at: callbackDate
            )
            onDurableStateChanged(.secondScheduled)
        } else if case .clearExpired(let attempt, let durableInitial) = action {
            cancelEverywhere(
                Array(durableInitial.pendingRequestIDs.values) + [attempt.secondID]
            )
            let cleared = lock.withLock {
                guard case .cleaning(let current) = phase,
                      current.token == attempt.token else { return false }
                store.clear()
                phase = .idle
                return true
            }
            guard cleared else { return }
            releaseCleanupLease(
                Array(durableInitial.pendingRequestIDs.values)
                    + [attempt.secondID],
                owner: attempt.token,
                at: callbackDate
            )
            onDurableStateChanged(.none)
            diagnose(.crossedDayBoundary, at: callbackDate)
        }
    }

    private func initialChain(for attempt: StartAttempt) -> ReminderChain {
        ReminderChain(
            chainID: attempt.chainID,
            flowDay: attempt.flowDay,
            createdAt: attempt.ingressDate,
            expiresAt: attempt.expiresAt,
            stage: .initialScheduled,
            pendingRequestIDs: [.initial: attempt.initialID]
        )
    }

    private func request(
        role: ReminderRole,
        id: String,
        deliveryDate: Date,
        chain: ReminderChain
    ) -> ReminderNotificationRequest {
        let copy: (title: String, body: String, category: String)
        switch role {
        case .initial:
            copy = (
                "Entered UC Davis parking",
                "Tap to pay for parking.",
                "PAY_DECIDE"
            )
        case .second:
            copy = (
                "Pay for parking?",
                "Mark as paid or get one more reminder.",
                "PAY_DECIDE"
            )
        case .final:
            copy = (
                "Reminder: pay for parking",
                "Final reminder today.",
                "PAY_OPEN"
            )
        }
        return ReminderNotificationRequest(
            identifier: id,
            deliveryDate: deliveryDate,
            expiresAt: chain.expiresAt,
            title: copy.title,
            body: copy.body,
            categoryIdentifier: copy.category,
            context: ReminderActionContext(
                requestID: id,
                chainID: chain.chainID,
                flowDay: chain.flowDay,
                role: role
            )
        )
    }

    private func cancelEverywhere(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        scheduler.cancelPending(identifiers)
        scheduler.removeDelivered(identifiers)
    }

    private func releaseCleanupLease(
        _ identifiers: [String],
        owner: UUID,
        at date: Date
    ) {
        guard !identifiers.isEmpty else { return }
        do {
            try store.subtractCleanupCandidates(
                identifiers,
                owner: owner
            )
        } catch {
            // Keeping the marker is fail-safe: the next lifecycle reconciliation
            // will retry cleanup instead of losing an actionable identity.
            diagnose(.persistenceFailure, at: date)
        }
    }

    private func diagnose(
        _ reason: DiagnosticReminderSuppressionReason,
        at date: Date
    ) {
        recordDiagnostic(.reminderSuppression(date: date, reason: reason))
    }

    private func isSupported(_ date: Date) -> Bool {
        let value = date.timeIntervalSince1970
        let supportedRange = ReminderChainCodec.minimumSupportedTimestamp...ReminderChainCodec.maximumSupportedTimestamp
        return value.isFinite && supportedRange.contains(value)
    }
}
