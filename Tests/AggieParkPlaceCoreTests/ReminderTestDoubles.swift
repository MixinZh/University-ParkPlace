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

    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }

    init(now: Date) {
        value = now
    }
}

final class MemoryReminderStore: ReminderChainPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: ReminderChainLoadResult = .empty
    var failingSaveCalls: Set<Int> = []
    private(set) var saveCount = 0
    private(set) var clearCount = 0
    var onClear: (() -> Void)?

    var result: ReminderChainLoadResult {
        get { lock.withLock { storedResult } }
        set { lock.withLock { storedResult = newValue } }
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
    }

    func clear() {
        onClear?()
        lock.withLock {
            clearCount += 1
            storedResult = .empty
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
    var onCancel: (() -> Void)?
    var onRemove: (() -> Void)?
    private var preflightCompletions: [(Result<Void, Error>) -> Void] = []
    private var scheduleInvocations: [ScheduleInvocation] = []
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
        let immediate: Result<Void, Error>? = lock.withLock {
            let invocation = scheduleInvocations.count
            scheduleInvocations.append(
                ScheduleInvocation(request: request, completion: completion)
            )
            if deferredScheduleInvocations.contains(invocation) { return nil }
            return scheduleResults[invocation] ?? .success(())
        }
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
        onCancel?()
        lock.withLock { pendingCancellations.append(identifiers) }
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

    lazy var router = GeofenceEventRouter(
        clock: clock,
        day: calendar,
        store: store,
        scheduler: scheduler,
        recordDiagnostic: { [weak self] event in
            self?.diagnosticsLock.withLock {
                self?.recordedDiagnostics.append(event)
            }
        }
    )

    var diagnostics: [DiagnosticEvent] {
        diagnosticsLock.withLock { recordedDiagnostics }
    }
    var events: [String] { eventLock.withLock { recordedEvents } }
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
