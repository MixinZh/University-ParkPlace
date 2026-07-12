import Foundation

struct ReminderNotificationRequest: Equatable, Sendable {
    let identifier: String
    let deliveryDate: Date
    let title: String
    let body: String
    let categoryIdentifier: String
    let context: ReminderActionContext
}

protocol ReminderNotificationScheduling: AnyObject {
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

    private enum Phase {
        case idle
        case cleaning(StartAttempt)
        case preflighting(StartAttempt)
        case addingInitial(StartAttempt)
        case addingSecond(StartAttempt, durableInitial: ReminderChain)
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

    private let clock: AppClock
    private let day: ParkingDayCalculating
    private let store: ReminderChainPersisting
    private let scheduler: ReminderNotificationScheduling
    private let recordDiagnostic: (DiagnosticEvent) -> Void
    private let lock = NSLock()
    private var phase: Phase = .idle

    init(
        clock: AppClock,
        day: ParkingDayCalculating,
        store: ReminderChainPersisting,
        scheduler: ReminderNotificationScheduling,
        recordDiagnostic: @escaping (DiagnosticEvent) -> Void
    ) {
        self.clock = clock
        self.day = day
        self.store = store
        self.scheduler = scheduler
        self.recordDiagnostic = recordDiagnostic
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

    private func startChainIfEligible() {
        let ingressDate = clock.now
        guard isSupported(ingressDate) else {
            diagnose(.schedulingFailed, at: ingressDate)
            return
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

        enum StartAction {
            case suppress
            case preflight
            case clean([String], DiagnosticReminderSuppressionReason)
        }

        let action: StartAction = lock.withLock {
            guard case .idle = phase else { return .suppress }

            switch store.load() {
            case .empty:
                phase = .preflighting(attempt)
                return .preflight

            case .corrupt(let knownRequestIDs):
                phase = .cleaning(attempt)
                return .clean(knownRequestIDs, .corruptStateCleanup)

            case .loaded(let chain):
                if chain.flowDay == attempt.flowDay,
                   ingressDate < chain.expiresAt {
                    return .suppress
                }
                phase = .cleaning(attempt)
                return .clean(
                    Array(chain.pendingRequestIDs.values),
                    .expiredChainCleanup
                )
            }
        }

        switch action {
        case .suppress:
            diagnose(.chainAlreadyActiveOrCapped, at: ingressDate)

        case .preflight:
            runPreflight(for: attempt)

        case .clean(let identifiers, let reason):
            cancelEverywhere(identifiers)
            let shouldContinue = lock.withLock {
                guard case .cleaning(let current) = phase,
                      current.token == attempt.token else { return false }
                store.clear()
                phase = .preflighting(attempt)
                return true
            }
            if shouldContinue {
                diagnose(reason, at: ingressDate)
                runPreflight(for: attempt)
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
        let action: InitialCompletionAction = lock.withLock {
            guard case .addingInitial(let current) = phase,
                  current.token == attempt.token else {
                staleCallback = true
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

            guard attempt.secondDeliveryDate < attempt.expiresAt else {
                phase = .idle
                return .finish
            }

            phase = .addingSecond(attempt, durableInitial: durableInitial)
            return .addSecond(attempt, durableInitial)
        }

        if staleCallback {
            diagnose(.staleOrDuplicateCallback, at: clock.now)
        }

        switch action {
        case .ignore, .finish:
            return

        case .cancelCandidate(let attempt, let reason):
            cancelEverywhere([attempt.initialID])
            diagnose(reason, at: clock.now)

        case .addSecond(let attempt, let durableInitial):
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
        let action: SecondCompletionAction = lock.withLock {
            guard case .addingSecond(let current, let durableInitial) = phase,
                  current.token == attempt.token else {
                staleCallback = true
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

        if staleCallback {
            diagnose(.staleOrDuplicateCallback, at: clock.now)
        }

        if case .cancelCandidate(let attempt, let reason) = action {
            cancelEverywhere([attempt.secondID])
            diagnose(reason, at: clock.now)
        } else if case .clearExpired(let attempt, let durableInitial) = action {
            cancelEverywhere(
                Array(durableInitial.pendingRequestIDs.values) + [attempt.secondID]
            )
            lock.withLock {
                guard case .cleaning(let current) = phase,
                      current.token == attempt.token else { return }
                store.clear()
                phase = .idle
            }
            diagnose(.crossedDayBoundary, at: clock.now)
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
