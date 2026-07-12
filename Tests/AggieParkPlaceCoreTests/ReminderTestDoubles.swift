import Foundation
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

enum ReminderTestError: Error {
    case preflight
    case schedule(ReminderRole)
    case persistence
}

final class MutableClock: AppClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    private var queuedReads: [Date] = []

    var now: Date {
        get {
            lock.withLock {
                guard !queuedReads.isEmpty else { return value }
                return queuedReads.removeFirst()
            }
        }
        set { lock.withLock { value = newValue } }
    }

    init(now: Date) {
        value = now
    }

    func scriptNowReads(_ values: [Date]) {
        lock.withLock { queuedReads.append(contentsOf: values) }
    }

    func enqueueReads(_ dates: [Date]) {
        lock.withLock { queuedReads.append(contentsOf: dates) }
    }

    func enqueueReads(_ dates: Date...) {
        enqueueReads(dates)
    }
}

final class MemoryReminderStore: ReminderChainPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: ReminderChainLoadResult = .empty
    private var storedCleanupSnapshot = ReminderCleanupJournalSnapshot.empty
    var failingSaveCalls: Set<Int> = []
    var failingRecordCleanupCalls: Set<Int> = []
    var failingSubtractCleanupCalls: Set<Int> = []
    var failingClearCleanupCalls: Set<Int> = []
    private(set) var saveCount = 0
    private(set) var recordCleanupCount = 0
    private(set) var subtractCleanupCount = 0
    private(set) var clearCount = 0
    private(set) var clearCleanupJournalCount = 0
    private(set) var clearAllOwnedStateCount = 0
    var onSave: ((ReminderChain) -> Void)?
    var onRecordCleanupCandidates: (([String]) -> Void)?
    var onSubtractCleanupCandidates: (([String]) -> Void)?
    var onRecordCleanupLease: (([String], UUID) -> Void)?
    var onSubtractCleanupLease: (([String], UUID) -> Void)?
    var onClear: (() -> Void)?

    var result: ReminderChainLoadResult {
        get { lock.withLock { storedResult } }
        set { lock.withLock { storedResult = newValue } }
    }

    var cleanupJournal: [String] {
        get { lock.withLock { storedCleanupSnapshot.requestIDs } }
        set {
            lock.withLock {
                let requestIDs = ReminderCleanupJournal.canonicalIDs(newValue)
                storedCleanupSnapshot = requestIDs.isEmpty
                    ? .empty
                    : ReminderCleanupJournalSnapshot(
                        leases: [
                            ReminderCleanupLease(
                                token: ReminderCleanupJournal.legacyLeaseToken,
                                requestIDs: requestIDs
                            )
                        ]
                    )
            }
        }
    }

    var cleanupSnapshot: ReminderCleanupJournalSnapshot {
        get { lock.withLock { storedCleanupSnapshot } }
        set { lock.withLock { storedCleanupSnapshot = newValue } }
    }

    func load() -> ReminderChainLoadResult {
        lock.withLock { storedResult }
    }

    func save(_ chain: ReminderChain) throws {
        try lock.withLock {
            saveCount += 1
            guard !failingSaveCalls.contains(saveCount) else {
                throw ReminderTestError.persistence
            }
            storedResult = .loaded(chain)
        }
        onSave?(chain)
    }

    func loadCleanupJournal() -> ReminderCleanupJournalSnapshot {
        lock.withLock { storedCleanupSnapshot }
    }

    func recordCleanupCandidates(
        _ requestIDs: [String],
        owner: UUID
    ) throws {
        let requested = try ReminderCleanupJournal.validatedCanonicalIDs(
            requestIDs
        )
        guard !requested.isEmpty else { return }
        var didMutate = false
        try lock.withLock {
            guard !storedCleanupSnapshot.requiresReset else {
                throw ReminderChainStoreError.persistenceFailure
            }
            var leases = storedCleanupSnapshot.leases
            if let index = leases.firstIndex(where: { $0.token == owner }) {
                leases[index] = ReminderCleanupLease(
                    token: owner,
                    requestIDs: leases[index].requestIDs + requested
                )
            } else if !requested.isEmpty {
                leases.append(
                    ReminderCleanupLease(token: owner, requestIDs: requested)
                )
            }
            let next = ReminderCleanupJournalSnapshot(leases: leases)
            try ReminderCleanupJournal.validate(next)
            guard next != storedCleanupSnapshot else { return }
            recordCleanupCount += 1
            guard !failingRecordCleanupCalls.contains(recordCleanupCount) else {
                throw ReminderTestError.persistence
            }
            storedCleanupSnapshot = next
            didMutate = true
        }
        guard didMutate else { return }
        onRecordCleanupCandidates?(requested)
        onRecordCleanupLease?(requested, owner)
    }

    func subtractCleanupCandidates(
        _ requestIDs: [String],
        owner: UUID
    ) throws {
        let requested = Set(
            try ReminderCleanupJournal.validatedCanonicalIDs(requestIDs)
        )
        guard !requested.isEmpty else { return }
        var didMutate = false
        try lock.withLock {
            guard !storedCleanupSnapshot.requiresReset else {
                throw ReminderChainStoreError.persistenceFailure
            }
            var leases = storedCleanupSnapshot.leases
            guard let index = leases.firstIndex(
                where: { $0.token == owner }
            ) else { return }
            let remaining = leases[index].requestIDs.filter {
                !requested.contains($0)
            }
            guard remaining != leases[index].requestIDs else { return }
            subtractCleanupCount += 1
            guard !failingSubtractCleanupCalls.contains(subtractCleanupCount) else {
                throw ReminderTestError.persistence
            }
            if remaining.isEmpty {
                leases.remove(at: index)
            } else {
                leases[index] = ReminderCleanupLease(
                    token: owner,
                    requestIDs: remaining
                )
            }
            storedCleanupSnapshot = ReminderCleanupJournalSnapshot(
                leases: leases
            )
            didMutate = true
        }
        guard didMutate else { return }
        onSubtractCleanupCandidates?(requested.sorted())
        onSubtractCleanupLease?(requested.sorted(), owner)
    }

    func clear() {
        onClear?()
        lock.withLock {
            clearCount += 1
            storedResult = .empty
        }
    }

    func clearCleanupJournal() throws {
        try lock.withLock {
            clearCleanupJournalCount += 1
            guard !failingClearCleanupCalls.contains(
                clearCleanupJournalCount
            ) else {
                throw ReminderTestError.persistence
            }
            storedCleanupSnapshot = .empty
        }
    }

    func clearAllOwnedState() {
        onClear?()
        lock.withLock {
            clearAllOwnedStateCount += 1
            storedResult = .empty
            storedCleanupSnapshot = .empty
        }
    }
}

final class FakeReminderScheduler: ReminderNotificationScheduling, @unchecked Sendable {
    struct ScheduleInvocation {
        let request: ReminderNotificationRequest
        let completion: (Result<Void, Error>) -> Void
    }

    private let lock = NSLock()
    var deferredPreflightInvocations: Set<Int> = []
    var preflightResults: [Int: Result<Void, Error>] = [:]
    var deferredScheduleInvocations: Set<Int> = []
    var scheduleResults: [Int: Result<Void, Error>] = [:]
    var beforeSchedule: ((ReminderNotificationRequest) -> Void)?
    var onSchedule: ((ReminderNotificationRequest, Int) -> Void)?
    var onCancel: (() -> Void)?
    var onCancelEntry: (([String]) -> Void)?
    var onRemove: (() -> Void)?
    private var preflightCompletions: [(Result<Void, Error>) -> Void] = []
    private var scheduleInvocations: [ScheduleInvocation] = []
    private var preparedIDs = Set<String>()
    private var pendingCancellations: [[String]] = []
    private var deliveredRemovals: [[String]] = []

    var preflightCount: Int { lock.withLock { preflightCompletions.count } }
    var requests: [ReminderNotificationRequest] {
        lock.withLock { scheduleInvocations.map(\.request) }
    }
    var cancelledIDs: [String] { lock.withLock { pendingCancellations.flatMap { $0 } } }
    var removedDeliveredIDs: [String] { lock.withLock { deliveredRemovals.flatMap { $0 } } }
    var cancellationCalls: [[String]] { lock.withLock { pendingCancellations } }
    var removalCalls: [[String]] { lock.withLock { deliveredRemovals } }

    func prepare(_ identifier: String) {
        lock.withLock { _ = preparedIDs.insert(identifier) }
    }

    func preflight(completion: @escaping (Result<Void, Error>) -> Void) {
        let immediate: Result<Void, Error>? = lock.withLock {
            let invocation = preflightCompletions.count
            preflightCompletions.append(completion)
            if deferredPreflightInvocations.contains(invocation) { return nil }
            return preflightResults[invocation] ?? .success(())
        }
        if let immediate { completion(immediate) }
    }

    func schedule(
        _ request: ReminderNotificationRequest,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        beforeSchedule?(request)
        let wasPrepared = lock.withLock {
            preparedIDs.remove(request.identifier) != nil
        }
        guard wasPrepared else {
            completion(.failure(ReminderTestError.schedule(request.context.role)))
            return
        }
        var invocation = 0
        let immediate: Result<Void, Error>? = lock.withLock {
            invocation = scheduleInvocations.count
            scheduleInvocations.append(
                ScheduleInvocation(request: request, completion: completion)
            )
            if deferredScheduleInvocations.contains(invocation) { return nil }
            return scheduleResults[invocation] ?? .success(())
        }
        onSchedule?(request, invocation)
        if let immediate { completion(immediate) }
    }

    func completePreflight(
        invocation: Int,
        with result: Result<Void, Error>
    ) {
        let completion = lock.withLock { preflightCompletions[invocation] }
        completion(result)
    }

    func completeSchedule(
        invocation: Int,
        with result: Result<Void, Error>
    ) {
        let completion = lock.withLock { scheduleInvocations[invocation].completion }
        completion(result)
    }

    func cancelPending(_ identifiers: [String]) {
        onCancelEntry?(identifiers)
        onCancel?()
        lock.withLock {
            preparedIDs.subtract(identifiers)
            pendingCancellations.append(identifiers)
        }
    }

    func removeDelivered(_ identifiers: [String]) {
        onRemove?()
        lock.withLock { deliveredRemovals.append(identifiers) }
    }
}

final class ReminderFixture: @unchecked Sendable {
    let clock: MutableClock
    let calendar = PacificParkingCalendar()
    let store = MemoryReminderStore()
    let scheduler = FakeReminderScheduler()
    private let diagnosticsLock = NSLock()
    private var recordedDiagnostics: [DiagnosticEvent] = []
    private let eventLock = NSLock()
    private var recordedEvents: [String] = []
    private let stageLock = NSLock()
    private var recordedStages: [DiagnosticReminderStage] = []

    lazy var router = GeofenceEventRouter(
        clock: clock,
        day: calendar,
        store: store,
        scheduler: scheduler,
        recordDiagnostic: { [weak self] event in
            self?.diagnosticsLock.withLock {
                self?.recordedDiagnostics.append(event)
            }
        },
        onDurableStateChanged: { [weak self] stage in
            self?.stageLock.withLock {
                self?.recordedStages.append(stage)
            }
        }
    )

    var diagnostics: [DiagnosticEvent] {
        diagnosticsLock.withLock { recordedDiagnostics }
    }
    var events: [String] { eventLock.withLock { recordedEvents } }
    var publishedStages: [DiagnosticReminderStage] {
        stageLock.withLock { recordedStages }
    }
    var now: Date { clock.now }

    init(now value: String) {
        clock = MutableClock(now: Self.parse(value))
        scheduler.onCancel = { [weak self] in self?.appendEvent("cancel") }
        scheduler.onRemove = { [weak self] in self?.appendEvent("remove") }
        store.onClear = { [weak self] in self?.appendEvent("clear") }
    }

    static func startedAt(_ value: String) -> ReminderFixture {
        let fixture = ReminderFixture(now: value)
        fixture.router.handleRegionEnter(regionID: "privacy-ignored")
        return fixture
    }

    func loadedChain() -> ReminderChain? {
        guard case .loaded(let chain) = store.load() else { return nil }
        return chain
    }

    func context(for role: ReminderRole) -> ReminderActionContext {
        guard let chain = loadedChain(),
              let requestID = chain.pendingRequestIDs[role] else {
            fatalError("Expected a durable \(role.rawValue) identity")
        }
        return ReminderActionContext(
            requestID: requestID,
            chainID: chain.chainID,
            flowDay: chain.flowDay,
            role: role
        )
    }

    @discardableResult
    func seedChain(
        stage: ReminderStage,
        requestIDs: [ReminderRole: String],
        createdAt: Date? = nil
    ) throws -> ReminderChain {
        let createdAt = createdAt ?? now
        let chain = ReminderChain(
            chainID: UUID(),
            flowDay: calendar.identifier(for: createdAt),
            createdAt: createdAt,
            expiresAt: calendar.nextBoundary(after: createdAt),
            stage: stage,
            pendingRequestIDs: requestIDs
        )
        try store.save(chain)
        return chain
    }

    func recordEvent(_ event: String) {
        appendEvent(event)
    }

    func resetEvents() {
        eventLock.withLock { recordedEvents.removeAll() }
    }

    static func parse(_ value: String) -> Date {
        guard let date = ISO8601DateFormatter().date(from: value) else {
            fatalError("Invalid fixture date: \(value)")
        }
        return date
    }

    private func appendEvent(_ event: String) {
        eventLock.withLock { recordedEvents.append(event) }
    }
}

enum ReminderContextMutation: CaseIterable {
    case requestID
    case chainID
    case flowDay
    case role

    func apply(to context: ReminderActionContext) -> ReminderActionContext {
        var copy = context
        switch self {
        case .requestID:
            copy.requestID += ".stale"
        case .chainID:
            copy.chainID = UUID()
        case .flowDay:
            copy.flowDay = "2026-07-09"
        case .role:
            copy.role = context.role == .initial ? .second : .initial
        }
        return copy
    }
}

final class ReminderActionResultRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedValues: [ReminderActionResult] = []

    var values: [ReminderActionResult] {
        lock.withLock { recordedValues }
    }

    func record(_ value: ReminderActionResult) {
        lock.withLock { recordedValues.append(value) }
    }
}

final class ThreadBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private let participants: Int
    private var arrived = 0

    init(participants: Int) {
        self.participants = participants
    }

    func arriveAndWait() {
        condition.lock()
        arrived += 1
        if arrived == participants {
            condition.broadcast()
        } else {
            while arrived < participants { condition.wait() }
        }
        condition.unlock()
    }
}

final class ScheduleEntryGate: @unchecked Sendable {
    private let role: ReminderRole
    private let lock = NSLock()
    private var hasBlocked = false
    private let blocked = DispatchSemaphore(value: 0)
    private let resume = DispatchSemaphore(value: 0)

    init(role: ReminderRole) {
        self.role = role
    }

    func block(_ request: ReminderNotificationRequest) {
        guard request.context.role == role else { return }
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
