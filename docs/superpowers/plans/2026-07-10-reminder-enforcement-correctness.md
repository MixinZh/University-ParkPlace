# Reminder and Enforcement Correctness Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Prevent stale notification actions and cross-day reminders from corrupting parking state, make scheduling transactional, and correct optional Firebase enforcement submission, priming, proximity, privacy, and background-delivery behavior.

**Architecture:** Add a pure, injected reminder engine and enforcement policies to `AggieParkPlaceCore`, with production adapters for `UserDefaults`, `UNUserNotificationCenter`, and optional Firestore. Every notification carries chain identity and an absolute delivery date. Enforcement report submission and snapshot processing become deterministic state machines tested without Firebase.

**Tech Stack:** Swift 5 language mode, Swift Package Manager, XCTest, User Notifications, Foundation Calendar, SwiftUI, optional Firebase Firestore, privacy manifests.

## Global Constraints

- Execute this plan after the arrival-notification reliability plan.
- Reuse `GeoPoint`, `LocationSamplePolicy`, `NotificationDeliveryPolicy`, and `OperationalDiagnostics` from the arrival plan.
- Preserve iOS 15 as the minimum deployment target.
- Preserve the existing responsive `ContentView` UI edit; modify only the enforcement subsection and diagnostics integration.
- Execute after the arrival plan in the same clean task worktree. Keep the original dirty checkout untouched, and repeat final verification in the disposable combined overlay containing the user's responsive-layout diff.
- Keep Firebase optional and keep both conditional compilation branches API-compatible.
- Fix the parking-arrival flow locally; do not add APNs, FCM, Cloud Functions, credentials, or Firestore security-rule deployment.
- Use `America/Los_Angeles` for every parking-day decision.
- Never deliver a follow-up whose intended date is at or after the next Pacific day boundary.
- Validate every notification action using request ID, chain ID, flow day, and role.
- Use test-first red/green cycles for all production behavior.
- Before every commit, run `git diff --cached --check` and inspect `git diff --cached`; never stage the pre-existing responsive-layout hunk while selecting task-owned app integration changes.
- After every incremental project membership edit, lint the pbxproj and shared scheme before committing.

---

### Task 1: Define Pacific parking days and durable chain identity

**Files:**
- Create: `Sources/AggieParkPlaceCore/ReminderModels.swift`
- Create: `Tests/AggieParkPlaceCoreTests/PacificParkingCalendarTests.swift`
- Create: `Tests/AggieParkPlaceCoreTests/ReminderChainStoreContractTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`

**Interfaces:**
- Produces: `ParkingDayCalculating`, `PacificParkingCalendar`, `ReminderChain`, `ReminderActionContext`, and persistence protocol.
- Consumes: Foundation only.

- [ ] **Step 1: Write failing Pacific calendar tests**

```swift
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class PacificParkingCalendarTests: XCTestCase {
    private let parkingCalendar = PacificParkingCalendar()

    func testIdentifierAndNextBoundaryUsePacificTime() {
        let date = makeDate("2026-07-10T23:50:00-07:00")
        XCTAssertEqual(parkingCalendar.identifier(for: date), "2026-07-10")
        XCTAssertEqual(
            parkingCalendar.nextBoundary(after: date),
            makeDate("2026-07-11T00:00:00-07:00")
        )
    }

    func testSpringForwardDayEndsAtNextCivilMidnight() {
        let date = makeDate("2026-03-08T00:30:00-08:00")
        XCTAssertEqual(
            parkingCalendar.nextBoundary(after: date),
            makeDate("2026-03-09T00:00:00-07:00")
        )
    }

    func testFallBackDayEndsAtNextCivilMidnight() {
        let date = makeDate("2026-11-01T00:30:00-07:00")
        XCTAssertEqual(
            parkingCalendar.nextBoundary(after: date),
            makeDate("2026-11-02T00:00:00-08:00")
        )
    }

    private func makeDate(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}
```

- [ ] **Step 2: Write the failing reminder model round-trip test**

```swift
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class ReminderChainStoreContractTests: XCTestCase {
    func testReminderChainRoundTripsThroughCodec() throws {
        let chain = ReminderChain(
            chainID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            flowDay: "2026-07-10",
            createdAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date(timeIntervalSince1970: 200),
            stage: .secondScheduled,
            pendingRequestIDs: [.initial: "t0", .second: "t30"]
        )

        let payload = try ReminderChainCodec.encode(chain)
        XCTAssertEqual(
            ReminderChainCodec.decode(
                data: payload.data,
                shadowPendingIDs: payload.shadowPendingIDs
            ),
            .loaded(chain)
        )
    }

    func testCorruptOrMissingPayloadReturnsShadowIDsForCancellation() {
        let ids = ["t0", "t30"]
        XCTAssertEqual(
            ReminderChainCodec.decode(
                data: Data("not-json".utf8),
                shadowPendingIDs: ids
            ),
            .corrupt(knownRequestIDs: ids)
        )
        XCTAssertEqual(
            ReminderChainCodec.decode(data: nil, shadowPendingIDs: ids),
            .corrupt(knownRequestIDs: ids)
        )
    }

    func testPayloadShadowMismatchReturnsUnionForCancellation() throws {
        let chain = ReminderChain(
            chainID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            flowDay: "2026-07-10",
            createdAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date(timeIntervalSince1970: 200),
            stage: .initialScheduled,
            pendingRequestIDs: [.initial: "t0"]
        )
        let payload = try ReminderChainCodec.encode(chain)
        XCTAssertEqual(
            ReminderChainCodec.decode(
                data: payload.data,
                shadowPendingIDs: ["t0", "orphan"]
            ),
            .corrupt(knownRequestIDs: ["orphan", "t0"])
        )
    }

    func testLegacyMigrationCollectsEveryKnownPendingID() {
        XCTAssertEqual(
            ReminderLegacyMigration.pendingIDs(in: [
                "router.pendingT0ID": "t0",
                "router.pending30ID": "t30",
                "router.pending60ID": "t60"
            ]),
            ["t0", "t30", "t60"]
        )
    }
}
```

- [ ] **Step 3: Run and verify RED**

Run: `swift test --filter 'PacificParkingCalendarTests|ReminderChainStoreContractTests'`

Expected: compilation fails because the reminder types do not exist.

- [ ] **Step 4: Implement the day and chain models**

```swift
// Sources/AggieParkPlaceCore/ReminderModels.swift
import Foundation

protocol AppClock {
    var now: Date { get }
}

struct SystemClock: AppClock {
    var now: Date { Date() }
}

protocol ParkingDayCalculating {
    func identifier(for date: Date) -> String
    func nextBoundary(after date: Date) -> Date
}

struct PacificParkingCalendar: ParkingDayCalculating {
    private let timeZone = TimeZone(identifier: "America/Los_Angeles")!

    func identifier(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    func nextBoundary(after date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateInterval(of: .day, for: date)!.end
    }
}

enum ReminderRole: String, Codable, CaseIterable, Hashable, Sendable {
    case initial
    case second
    case final
}

enum ReminderStage: String, Codable, Equatable, Sendable {
    case initialScheduled
    case secondScheduled
    case finalScheduled
    case completed
    case reminded
}

struct ReminderChain: Codable, Equatable, Sendable {
    var chainID: UUID
    var flowDay: String
    var createdAt: Date
    var expiresAt: Date
    var stage: ReminderStage
    var pendingRequestIDs: [ReminderRole: String]
}

struct ReminderActionContext: Codable, Equatable, Sendable {
    var requestID: String
    var chainID: UUID
    var flowDay: String
    var role: ReminderRole
}

enum ReminderChainLoadResult: Equatable {
    case empty
    case loaded(ReminderChain)
    case corrupt(knownRequestIDs: [String])
}

protocol ReminderChainPersisting {
    func load() -> ReminderChainLoadResult
    func save(_ chain: ReminderChain) throws
    func clear()
}

protocol EnforcementAlertPresenting: AnyObject {
    func notifyEnforcementReport(count: Int)
}

struct ReminderChainPayload: Equatable, Sendable {
    let data: Data
    let shadowPendingIDs: [String]
}

enum ReminderChainCodec {
    static func encode(_ chain: ReminderChain) throws -> ReminderChainPayload {
        ReminderChainPayload(
            data: try JSONEncoder().encode(chain),
            shadowPendingIDs: chain.pendingRequestIDs.values.sorted()
        )
    }

    static func decode(
        data: Data?,
        shadowPendingIDs: [String]
    ) -> ReminderChainLoadResult {
        guard let data else {
            return shadowPendingIDs.isEmpty
                ? .empty
                : .corrupt(knownRequestIDs: shadowPendingIDs)
        }
        do {
            let chain = try JSONDecoder().decode(ReminderChain.self, from: data)
            let payloadIDs = Set(chain.pendingRequestIDs.values)
            let shadowIDs = Set(shadowPendingIDs)
            guard payloadIDs == shadowIDs else {
                return .corrupt(knownRequestIDs: payloadIDs.union(shadowIDs).sorted())
            }
            return .loaded(chain)
        } catch {
            return .corrupt(knownRequestIDs: shadowPendingIDs)
        }
    }
}

enum ReminderLegacyMigration {
    static let pendingKeys = [
        "router.pendingT0ID",
        "router.pending30ID",
        "router.pending60ID"
    ]

    static func pendingIDs(in values: [String: String]) -> [String] {
        pendingKeys.compactMap { values[$0] }
    }
}
```

- [ ] **Step 5: Run focused tests and verify GREEN**

Run: `swift test --filter 'PacificParkingCalendarTests|ReminderChainStoreContractTests'`

Expected: 7 tests pass, 0 failures.

- [ ] **Step 6: Commit the domain models**

Before committing, add `ReminderModels.swift` to the app Sources phase and both new tests only to the existing test Sources phase.

```bash
git add Sources/AggieParkPlaceCore/ReminderModels.swift Tests/AggieParkPlaceCoreTests/PacificParkingCalendarTests.swift Tests/AggieParkPlaceCoreTests/ReminderChainStoreContractTests.swift AggieParkPlace.xcodeproj/project.pbxproj
git commit -m "test: define parking reminder identity"
```

### Task 2: Make reminder scheduling transactional and midnight-safe

**Files:**
- Create: `Sources/AggieParkPlaceCore/ReminderEngine.swift`
- Create: `Tests/AggieParkPlaceCoreTests/ReminderRouterSchedulingTests.swift`
- Create: `Tests/AggieParkPlaceCoreTests/ReminderTestDoubles.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: clock, Pacific day calculator, store, scheduler, diagnostics.
- Produces: T0/follow-up transaction behavior and query methods for UI.

```swift
struct ReminderNotificationRequest: Equatable {
    let identifier: String
    let deliveryDate: Date
    let title: String
    let body: String
    let categoryIdentifier: String
    let context: ReminderActionContext
}

protocol ReminderNotificationScheduling {
    func preflight(completion: @escaping (Result<Void, Error>) -> Void)
    func schedule(
        _ request: ReminderNotificationRequest,
        completion: @escaping (Result<Void, Error>) -> Void
    )
    func cancelPending(_ identifiers: [String])
    func removeDelivered(_ identifiers: [String])
}
```

- [ ] **Step 1: Write failing transaction tests**

Use immediate test doubles so callbacks are deterministic:

```swift
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class ReminderRouterSchedulingTests: XCTestCase {
    func testSuccessfulT0PersistsChainAndSchedulesEligibleSecondReminder() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")

        XCTAssertEqual(fixture.scheduler.requests.map(\.context.role), [.initial, .second])
        XCTAssertEqual(
            fixture.scheduler.requests[1].deliveryDate,
            fixture.now.addingTimeInterval(30 * 60)
        )
        guard case .loaded(let chain) = fixture.store.load() else {
            return XCTFail("Expected persisted chain")
        }
        XCTAssertEqual(chain.stage, .secondScheduled)
    }

    func testT0FailureLeavesSameDayRetryEligible() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.failRoles = [.initial]
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        XCTAssertEqual(fixture.store.load(), .empty)

        fixture.scheduler.failRoles = []
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        XCTAssertEqual(fixture.scheduler.successfulRoles, [.initial, .second])
    }

    func testPreflightFailureLeavesRetryEligibleAndRecordsReason() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.preflightResult = .failure(ReminderTestError.preflight)
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        XCTAssertTrue(fixture.scheduler.requests.isEmpty)
        XCTAssertEqual(fixture.store.load(), .empty)
        XCTAssertTrue(fixture.diagnostics.contains { $0.kind == .reminderSuppression })

        fixture.scheduler.preflightResult = .success(())
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        guard case .loaded = fixture.store.load() else {
            return XCTFail("Expected retry after preflight repair")
        }
    }

    func testFollowUpFailureKeepsValidT0Chain() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.failRoles = [.second]
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        guard case .loaded(let chain) = fixture.store.load() else {
            return XCTFail("Expected active chain")
        }
        XCTAssertEqual(chain.stage, .initialScheduled)
        XCTAssertEqual(
            Set(chain.pendingRequestIDs.keys),
            Set([ReminderRole.initial])
        )
    }

    func testLateT0OmitsNextDayFollowUp() {
        let fixture = ReminderFixture(now: "2026-07-10T23:50:00-07:00")
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        XCTAssertEqual(fixture.scheduler.requests.map(\.context.role), [.initial])
        XCTAssertTrue(fixture.scheduler.requests.allSatisfy {
            $0.deliveryDate < fixture.calendar.nextBoundary(after: fixture.now)
        })
    }

    func testPairedEnterAndInsideWhileT0IsInFlightCreateOneAttempt() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.scheduler.deferredRoles = [.initial]

        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        fixture.router.handleRegionInside(regionID: "parking.v2.test")

        XCTAssertEqual(
            fixture.scheduler.requests.filter { $0.context.role == .initial }.count,
            1
        )
        fixture.scheduler.complete(role: .initial, with: .success(()))
        guard case .loaded = fixture.store.load() else {
            return XCTFail("Expected completed start attempt")
        }
    }

    func testT0PersistenceFailureCancelsRequestAndLeavesRetryEligible() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.store.failingSaveCalls = [1]
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")

        XCTAssertEqual(fixture.store.load(), .empty)
        XCTAssertEqual(fixture.scheduler.cancelledIDs.count, 1)
        XCTAssertEqual(fixture.scheduler.removedDeliveredIDs.count, 1)

        fixture.store.failingSaveCalls = []
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        guard case .loaded = fixture.store.load() else {
            return XCTFail("Expected retry to persist")
        }
    }

    func testFollowUpPersistenceFailureCancelsOnlyUntrackedFollowUp() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.store.failingSaveCalls = [2]
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")

        guard case .loaded(let chain) = fixture.store.load() else {
            return XCTFail("Expected T0 chain to remain")
        }
        XCTAssertEqual(chain.stage, .initialScheduled)
        XCTAssertEqual(Set(chain.pendingRequestIDs.keys), Set([ReminderRole.initial]))
        XCTAssertEqual(fixture.scheduler.cancelledIDs.last, fixture.scheduler.requests.last?.identifier)
    }

    func testT0AtPacificMidnightIsNotScheduled() {
        let fixture = ReminderFixture(now: "2026-07-10T23:59:59-07:00")
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        XCTAssertTrue(fixture.scheduler.requests.isEmpty)
        XCTAssertEqual(fixture.store.load(), .empty)
    }

    func testCorruptStoreCancelsShadowIDsBeforeRetry() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.store.result = .corrupt(knownRequestIDs: ["orphan", "t0"])
        fixture.scheduler.failRoles = [.initial]
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        XCTAssertTrue(Set(["orphan", "t0"]).isSubset(of: Set(fixture.scheduler.cancelledIDs)))
        XCTAssertTrue(Set(["orphan", "t0"]).isSubset(of: Set(fixture.scheduler.removedDeliveredIDs)))
        XCTAssertEqual(fixture.store.load(), .empty)
        XCTAssertTrue(fixture.diagnostics.contains { $0.kind == .reminderSuppression })
    }
}
```

Define the shared test doubles in `ReminderTestDoubles.swift` so the tests above and the action tests in Task 3 compile without hidden helpers:

```swift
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

final class MutableClock: AppClock {
    var now: Date

    init(now: Date) {
        self.now = now
    }
}

final class MemoryReminderStore: ReminderChainPersisting {
    var result: ReminderChainLoadResult = .empty
    var failingSaveCalls: Set<Int> = []
    private(set) var saveCount = 0

    func load() -> ReminderChainLoadResult { result }

    func save(_ chain: ReminderChain) throws {
        saveCount += 1
        guard !failingSaveCalls.contains(saveCount) else {
            throw ReminderTestError.persistence
        }
        result = .loaded(chain)
    }

    func clear() {
        result = .empty
    }
}

final class FakeReminderScheduler: ReminderNotificationScheduling {
    var preflightResult: Result<Void, Error> = .success(())
    var failRoles: Set<ReminderRole> = []
    var deferredRoles: Set<ReminderRole> = []
    private(set) var requests: [ReminderNotificationRequest] = []
    private(set) var successfulRoles: [ReminderRole] = []
    private(set) var cancelledIDs: [String] = []
    private(set) var removedDeliveredIDs: [String] = []
    private var deferredCompletions: [ReminderRole: (Result<Void, Error>) -> Void] = [:]

    func preflight(completion: @escaping (Result<Void, Error>) -> Void) {
        completion(preflightResult)
    }

    func schedule(
        _ request: ReminderNotificationRequest,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        requests.append(request)
        guard !failRoles.contains(request.context.role) else {
            completion(.failure(ReminderTestError.schedule(request.context.role)))
            return
        }
        guard !deferredRoles.contains(request.context.role) else {
            deferredCompletions[request.context.role] = completion
            return
        }
        successfulRoles.append(request.context.role)
        completion(.success(()))
    }

    func complete(role: ReminderRole, with result: Result<Void, Error>) {
        deferredRoles.remove(role)
        guard let completion = deferredCompletions.removeValue(forKey: role) else {
            fatalError("No deferred completion for \(role)")
        }
        if case .success = result {
            successfulRoles.append(role)
        }
        completion(result)
    }

    func cancelPending(_ identifiers: [String]) {
        cancelledIDs.append(contentsOf: identifiers)
    }

    func removeDelivered(_ identifiers: [String]) {
        removedDeliveredIDs.append(contentsOf: identifiers)
    }
}

final class ReminderFixture {
    let clock: MutableClock
    let calendar = PacificParkingCalendar()
    let store = MemoryReminderStore()
    let scheduler = FakeReminderScheduler()
    private(set) var diagnostics: [DiagnosticEvent] = []

    lazy var router = GeofenceEventRouter(
        clock: clock,
        day: calendar,
        store: store,
        scheduler: scheduler,
        recordDiagnostic: { [weak self] event in
            self?.diagnostics.append(event)
        }
    )

    var now: Date { clock.now }

    init(now value: String) {
        clock = MutableClock(now: Self.parse(value))
    }

    static func startedAt(_ value: String) -> ReminderFixture {
        let fixture = ReminderFixture(now: value)
        fixture.router.handleRegionEnter(regionID: "parking.v2.test")
        return fixture
    }

    func context(for role: ReminderRole) -> ReminderActionContext {
        guard case .loaded(let chain) = store.load(),
              let requestID = chain.pendingRequestIDs[role] else {
            fatalError("Expected active request for \(role)")
        }
        return ReminderActionContext(
            requestID: requestID,
            chainID: chain.chainID,
            flowDay: chain.flowDay,
            role: role
        )
    }

    private static func parse(_ value: String) -> Date {
        guard let date = ISO8601DateFormatter().date(from: value) else {
            fatalError("Invalid fixture date: \(value)")
        }
        return date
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
            copy.chainID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        case .flowDay:
            copy.flowDay = "2026-07-09"
        case .role:
            copy.role = .second
        }
        return copy
    }
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter ReminderRouterSchedulingTests`

Expected: compilation fails because the scheduler and engine do not exist.

- [ ] **Step 3: Implement the scheduler protocol and engine start transaction**

The engine serializes state changes, and its production scheduler adapter returns every completion on that same executor. The fake supports both immediate and deferred callbacks so races are deterministic. `handleRegionEnter` and `handleRegionInside` call one private `startChainIfEligible(source:)`. Use this public routing surface and the exact labeled initializer exercised by `ReminderFixture`:

```swift
protocol GeofenceEntryRouting: AnyObject {
    func handleRegionEnter(regionID: String)
    func handleRegionInside(regionID: String)
    func isFlowActiveToday() -> Bool
}
```

`GeofenceEventRouter` conforms to `GeofenceEntryRouting` in this task and exposes `init(clock:day:store:scheduler:recordDiagnostic:)`, with the dependency types shown in `ReminderFixture`. Task 3 then adds the action, lifecycle, and paid-state methods to the same concrete type after their models and tests exist.

1. Load and reconcile the stored chain.
2. Return if an unexpired chain already exists today or a start attempt is already in flight.
3. Store a fresh `startAttemptID`, then run scheduler preflight while capturing that token.
4. Every asynchronous completion first verifies its token still equals the active attempt; stale or repeated completions are diagnosed and ignored.
5. Build chain ID/day/expiration and `t0Date = now + 1 second`. If `t0Date >= expiresAt`, clear the attempt and do not schedule anything.
6. Schedule T0. On preflight or T0 failure, cancel candidate IDs, clear the attempt, and leave same-day retry eligible.
7. Persist `.initialScheduled` only after T0 succeeds. If persistence throws, cancel pending and delivered T0, clear the attempt, and leave the store empty.
8. After the initial chain is durable, clear the attempt guard and schedule the second request only when `now + 30 minutes < expiresAt`.
9. If the second add fails, keep the already durable `.initialScheduled` chain. If the second add succeeds but persisting `.secondScheduled` throws, cancel that untracked second request and retain the initial chain.

Use these request contents:

```swift
private func request(
    role: ReminderRole,
    id: String,
    deliveryDate: Date,
    chain: ReminderChain
) -> ReminderNotificationRequest {
    let copy: (String, String, String)
    switch role {
    case .initial:
        copy = ("Entered UC Davis parking", "Tap to pay for parking.", "PAY_DECIDE")
    case .second:
        copy = ("Pay for parking?", "Mark as paid or get one more reminder.", "PAY_DECIDE")
    case .final:
        copy = ("Reminder: pay for parking", "Final reminder today.", "PAY_OPEN")
    }
    return ReminderNotificationRequest(
        identifier: id,
        deliveryDate: deliveryDate,
        title: copy.0,
        body: copy.1,
        categoryIdentifier: copy.2,
        context: ReminderActionContext(
            requestID: id,
            chainID: chain.chainID,
            flowDay: chain.flowDay,
            role: role
        )
    )
}
```

- [ ] **Step 4: Run focused tests and verify GREEN**

Run: `swift test --filter ReminderRouterSchedulingTests`

Expected: 10 tests pass, 0 failures.

- [ ] **Step 5: Commit the transaction engine**

Add `ReminderEngine.swift` to the app Sources phase and both new test files only to the test Sources phase.

```bash
git add Sources/AggieParkPlaceCore/ReminderEngine.swift Tests/AggieParkPlaceCoreTests/ReminderRouterSchedulingTests.swift Tests/AggieParkPlaceCoreTests/ReminderTestDoubles.swift AggieParkPlace.xcodeproj/project.pbxproj
git commit -m "fix: make reminder scheduling transactional"
```

### Task 3: Reject stale actions and reconcile every lifecycle boundary

**Files:**
- Modify: `Sources/AggieParkPlaceCore/ReminderModels.swift`
- Create: `Tests/AggieParkPlaceCoreTests/ReminderRouterActionTests.swift`
- Create: `Tests/AggieParkPlaceCoreTests/ReminderLifecycleTests.swift`
- Create: `AggieParkPlace/ReminderChainStore.swift`
- Create: `AggieParkPlace/UNReminderNotificationScheduler.swift`
- Create: `AggieParkPlace/NotificationHandler.swift`
- Create: `AggieParkPlace/AppReminderServices.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `AggieParkPlaceApp.swift:696-1054, 1056-1090, 1330-1359, 1510-1550, 2021-2189`

**Interfaces:**
- Produces: validated Paid/Snooze/Open entry points and production adapters.
- Consumes: `ReminderActionContext` decoded from exact user-info keys.

- [ ] **Step 1: Write failing stale-action tests**

```swift
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class ReminderRouterActionTests: XCTestCase {
    func testManualPaidWithoutActiveChainSuppressesTodayOnly() {
        let fixture = ReminderFixture(now: "2026-07-10T10:00:00-07:00")
        fixture.router.handleUserMarkedPaid()
        XCTAssertTrue(fixture.router.isPaidToday())
        XCTAssertTrue(fixture.scheduler.requests.isEmpty)

        fixture.clock.now = ISO8601DateFormatter().date(
            from: "2026-07-11T08:00:00-07:00"
        )!
        fixture.router.reconcileDayBoundary()
        XCTAssertFalse(fixture.router.isPaidToday())
    }

    func testCurrentPaidActionCompletesCurrentChain() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        fixture.router.handleNotificationPaid(fixture.context(for: .initial))
        XCTAssertTrue(fixture.router.isPaidToday())
    }

    func testStaleIdentityCannotReachPaidSnoozeOrOpenPaths() {
        let actions: [(ReminderFixture, ReminderActionContext) -> Void] = [
            { $0.router.handleNotificationPaid($1) },
            { $0.router.handleNotificationSnooze($1) },
            { $0.router.handleNotificationOpen($1) }
        ]
        for mutation in ReminderContextMutation.allCases {
            for action in actions {
                let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
                let before = fixture.store.load()
                let requestCount = fixture.scheduler.requests.count
                let stale = mutation.apply(to: fixture.context(for: .initial))
                action(fixture, stale)
                XCTAssertEqual(fixture.store.load(), before, "Mutation accepted: \(mutation)")
                XCTAssertEqual(fixture.scheduler.requests.count, requestCount)
                XCTAssertFalse(fixture.router.isPaidToday())
                XCTAssertTrue(
                    fixture.diagnostics.contains { $0.kind == .reminderSuppression },
                    "Missing rejection diagnostic for \(mutation)"
                )
            }
        }
    }

    func testSecondSnoozeSchedulesFinalOnlyBeforeMidnight() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        fixture.clock.now = ISO8601DateFormatter().date(
            from: "2026-07-10T10:30:00-07:00"
        )!
        fixture.router.handleNotificationSnooze(fixture.context(for: .second))
        XCTAssertEqual(fixture.scheduler.requests.last?.context.role, .final)
        XCTAssertEqual(
            fixture.scheduler.requests.last?.deliveryDate,
            ISO8601DateFormatter().date(from: "2026-07-10T11:00:00-07:00")!
        )
    }

    func testLateSecondSnoozeDoesNotCrossPacificMidnight() {
        let fixture = ReminderFixture.startedAt("2026-07-10T23:00:00-07:00")
        let secondContext = fixture.context(for: .second)
        fixture.clock.now = ISO8601DateFormatter().date(
            from: "2026-07-10T23:50:00-07:00"
        )!

        fixture.router.handleNotificationSnooze(secondContext)

        XCTAssertFalse(fixture.scheduler.requests.contains { $0.context.role == .final })
    }

    func testFinalPersistenceFailureCancelsCandidateAndRetainsPriorChain() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let secondContext = fixture.context(for: .second)
        let before = fixture.store.load()
        fixture.clock.now = ISO8601DateFormatter().date(
            from: "2026-07-10T10:30:00-07:00"
        )!
        fixture.store.failingSaveCalls = [3]

        fixture.router.handleNotificationSnooze(secondContext)

        let finalID = fixture.scheduler.requests.last?.identifier
        XCTAssertEqual(fixture.store.load(), before)
        XCTAssertEqual(fixture.scheduler.cancelledIDs.last, finalID)
        XCTAssertEqual(fixture.scheduler.removedDeliveredIDs.last, finalID)
        XCTAssertFalse(fixture.scheduler.cancelledIDs.contains(secondContext.requestID))
    }

    func testInitialSnoozeDoesNotDuplicatePrescheduledSecondReminder() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let initialContext = fixture.context(for: .initial)
        fixture.clock.now = ISO8601DateFormatter().date(
            from: "2026-07-10T10:00:01-07:00"
        )!
        XCTAssertEqual(
            fixture.scheduler.requests.filter { $0.context.role == .second }.count,
            1
        )

        fixture.router.handleNotificationSnooze(initialContext)

        XCTAssertEqual(
            fixture.scheduler.requests.filter { $0.context.role == .second }.count,
            1
        )
        guard case .loaded(let chain) = fixture.store.load() else {
            return XCTFail("Expected active chain")
        }
        XCTAssertNil(chain.pendingRequestIDs[.initial])
        XCTAssertNotNil(chain.pendingRequestIDs[.second])
    }

    func testMalformedNotificationMetadataIsRejected() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let context = fixture.context(for: .initial)
        let keys = [
            ReminderNotificationMetadata.chainIDKey,
            ReminderNotificationMetadata.flowDayKey,
            ReminderNotificationMetadata.roleKey
        ]

        for key in keys {
            var payload = ReminderNotificationMetadata.encode(context)
            payload.removeValue(forKey: key)
            XCTAssertNil(
                ReminderNotificationMetadata.decode(
                    userInfo: payload,
                    requestID: context.requestID
                ),
                "Accepted payload missing \(key)"
            )
        }

        var invalid = ReminderNotificationMetadata.encode(context)
        invalid[ReminderNotificationMetadata.chainIDKey] = "not-a-uuid"
        XCTAssertNil(
            ReminderNotificationMetadata.decode(
                userInfo: invalid,
                requestID: context.requestID
            )
        )

        invalid = ReminderNotificationMetadata.encode(context)
        invalid[ReminderNotificationMetadata.roleKey] = "unknown-role"
        XCTAssertNil(
            ReminderNotificationMetadata.decode(
                userInfo: invalid,
                requestID: context.requestID
            )
        )
        XCTAssertNil(
            ReminderNotificationMetadata.decode(
                userInfo: ReminderNotificationMetadata.encode(context),
                requestID: ""
            )
        )
    }
}
```

The mutation cases must cover request ID, chain ID, flow day, and role independently.

- [ ] **Step 2: Write failing lifecycle cleanup tests**

Use concrete lifecycle tests:

```swift
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class ReminderLifecycleTests: XCTestCase {
    func testEveryAppLifecycleEntryCleansExpiredChainIdempotently() {
        for entry in ReminderLifecycleEntry.allCases {
            let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
            guard case .loaded(let chain) = fixture.store.load() else {
                return XCTFail("Expected active chain")
            }
            let expectedIDs = Set(chain.pendingRequestIDs.values)
            fixture.clock.now = ISO8601DateFormatter().date(
                from: "2026-07-11T08:00:00-07:00"
            )!

            fixture.router.handleLifecycleEntry(entry)

            XCTAssertEqual(fixture.store.load(), .empty, "Entry: \(entry)")
            XCTAssertEqual(Set(fixture.scheduler.cancelledIDs), expectedIDs)
            XCTAssertEqual(Set(fixture.scheduler.removedDeliveredIDs), expectedIDs)

            let cancelCount = fixture.scheduler.cancelledIDs.count
            fixture.router.handleLifecycleEntry(entry)
            XCTAssertEqual(fixture.scheduler.cancelledIDs.count, cancelCount)
        }
    }

    func testNotificationActionReconcilesOldDayBeforeValidation() {
        let fixture = ReminderFixture.startedAt("2026-07-10T10:00:00-07:00")
        let staleContext = fixture.context(for: .initial)
        fixture.clock.now = ISO8601DateFormatter().date(
            from: "2026-07-11T08:00:00-07:00"
        )!

        fixture.router.handleNotificationPaid(staleContext)

        XCTAssertEqual(fixture.store.load(), .empty)
        XCTAssertFalse(fixture.router.isPaidToday())
    }
}
```

- [ ] **Step 3: Run and verify RED**

Run: `swift test --filter 'ReminderRouterActionTests|ReminderLifecycleTests'`

Expected: failures show unvalidated actions and missing boundary cleanup.

- [ ] **Step 4: Implement context validation and absolute-date snooze**

Add `ReminderLifecycleEntry` to `ReminderModels.swift` and route each entry to the same cleanup transaction:

```swift
enum ReminderLifecycleEntry: String, CaseIterable, Equatable, Sendable {
    case applicationLaunch
    case foreground
    case backgroundLocationLaunch
}
```

`AppDelegate` calls `.applicationLaunch` after composition, the SwiftUI scene-active handler calls `.foreground`, and `resumeForBackgroundLocationLaunch()` calls `.backgroundLocationLaunch`. Every Paid, Snooze, and Open notification-action method invokes `reconcileDayBoundary()` before validating its context.

Then add:

```swift
private func validatedChain(for context: ReminderActionContext) -> ReminderChain? {
    guard case .loaded(let chain) = store.load(),
          chain.flowDay == day.identifier(for: clock.now),
          chain.flowDay == context.flowDay,
          chain.chainID == context.chainID,
          chain.pendingRequestIDs[context.role] == context.requestID,
          clock.now < chain.expiresAt else {
        return nil
    }
    return chain
}
```

Every action mutation is store-first: build and save the next durable chain before canceling/removing any superseded ID. Paid saves `.completed` with an empty pending-request map and then cancels the old IDs. `handleUserMarkedPaid()` first reconciles the day and creates a completed identity expiring at the next Pacific boundary even when no chain existed, so a manual payment suppresses later same-day entry reminders. Open records engagement without completing. Snooze accepts only initial or second roles. For an initial Snooze, save a map without `.initial`, reuse the already scheduled `.second`, and only then remove the initial request; schedule a new second request only when the original follow-up add failed and the chain has no `.second` ID. A second Snooze schedules one `.final` candidate, saves the new map, and only then removes the second request. If candidate persistence throws, cancel/remove the candidate and retain the prior durable chain and superseded ID. Delete the current 35-minute same-day reset; only midnight or explicit completion ends the daily identity.

Update the in-app button caller from `handleUserSnooze(requestID: nil)` to `handleUserSnooze()`. Notification response callers no longer pass an optional ID; after decoding metadata they call `handleNotificationSnooze(_:)`. Remove the old optional-request-ID overload so stale notification actions cannot fall through to the trusted in-app path.

- [ ] **Step 5: Implement production persistence**

`ReminderChainStore` uses `ReminderChainCodec`, storing chain JSON at `router.chain.v2` and a shadow `[String]` at `router.chain.v2.pendingIDs`. Encode before mutating defaults; then write the shadow IDs before the JSON payload, so a crash between writes still leaves cancellable identities. On corrupt or missing JSON with a nonempty shadow it returns `.corrupt(knownRequestIDs:)`; the router cancels those pending and delivered IDs before clearing both keys. Migration likewise cancels IDs from legacy keys `router.pendingT0ID`, `router.pending30ID`, and `router.pending60ID`, then removes all legacy router keys.

- [ ] **Step 6: Move and harden the notification adapter**

Add the platform-neutral codec to `ReminderModels.swift`, and make `NotificationHandler` use it rather than reading loosely typed values itself:

```swift
enum ReminderNotificationMetadata {
    static let chainIDKey = "reminder.chainID"
    static let flowDayKey = "reminder.flowDay"
    static let roleKey = "reminder.role"

    static func encode(_ context: ReminderActionContext) -> [AnyHashable: Any] {
        [
            chainIDKey: context.chainID.uuidString,
            flowDayKey: context.flowDay,
            roleKey: context.role.rawValue
        ]
    }

    static func decode(
        userInfo: [AnyHashable: Any],
        requestID: String
    ) -> ReminderActionContext? {
        guard !requestID.isEmpty,
              let chainString = userInfo[chainIDKey] as? String,
              let chainID = UUID(uuidString: chainString),
              let flowDay = userInfo[flowDayKey] as? String,
              !flowDay.isEmpty,
              let roleString = userInfo[roleKey] as? String,
              let role = ReminderRole(rawValue: roleString) else {
            return nil
        }
        return ReminderActionContext(
            requestID: requestID,
            chainID: chainID,
            flowDay: flowDay,
            role: role
        )
    }
}

content.userInfo = ReminderNotificationMetadata.encode(request.context)
```

It decodes all three plus the actual request identifier before routing any Paid, Snooze, or default-open action. A decode failure records `.reminderSuppression` with reason `malformedMetadata`, calls the system completion handler, and never invokes the router. Use an absolute `UNCalendarNotificationTrigger`:

```swift
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
var components = calendar.dateComponents(
    [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second],
    from: request.deliveryDate
)
components.timeZone = calendar.timeZone
let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
```

Set `.timeSensitive` when the arrival plan's assessment prefers it; otherwise use ordinary interruption.

Make `UNReminderNotificationScheduler` conform to the `EnforcementAlertPresenting` seam already defined in `ReminderModels.swift`, so the later enforcement integration can inject it without introducing a dependency cycle.

Keep scheduling and response routing acyclic:

```swift
final class AppReminderServices {
    static let shared = AppReminderServices()

    let scheduler: UNReminderNotificationScheduler
    let router: GeofenceEventRouter
    let notificationResponses: NotificationResponseHandler

    private init() {
        let scheduler = UNReminderNotificationScheduler(
            center: .current(),
            deliveryAdapter: NotificationDeliveryAdapter(),
            diagnostics: OperationalDiagnostics.shared
        )
        let router = GeofenceEventRouter(
            clock: SystemClock(),
            day: PacificParkingCalendar(),
            store: ReminderChainStore(defaults: .standard),
            scheduler: scheduler,
            recordDiagnostic: OperationalDiagnostics.shared.record
        )
        self.scheduler = scheduler
        self.router = router
        self.notificationResponses = NotificationResponseHandler(
            router: router,
            diagnostics: OperationalDiagnostics.shared
        )
    }

    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = notificationResponses
        notificationResponses.registerCategories(on: center)
    }
}
```

`UNReminderNotificationScheduler` implements only scheduling, cancellation, test/enforcement presentation, and delivery preflight; it never references the router. It also conforms to `EnforcementAlertPresenting { func notifyEnforcementReport(count: Int) }`, which Task 6 injects into `TicketManager`. `NotificationResponseHandler` implements `UNUserNotificationCenterDelegate`, owns the injected router, decodes metadata, and never schedules by calling itself. Its `willPresent` method returns the visible banner/list and sound options allowed by the current assessment, so a foreground entry is not silently swallowed.

At the start of `didFinishLaunching`, `AppDelegate` obtains `AppReminderServices.shared`, calls `configure()`, and routes `.applicationLaunch`. For a location relaunch it then routes `.backgroundLocationLaunch` before `GeoManager.resumeForBackgroundLocationLaunch()`. Configuration registers delegates/categories only; the arrival plan's background path still makes no permission request.

Remove `GeofenceEventRouter.shared`. Replace every current occurrence in `GeoManager`, the payment UI, lifecycle hooks, and notification response code with `AppReminderServices.shared.router`; notification responses specifically call the injected `router` property. Preserve in-app `handleUserMarkedPaid()`/`handleUserSnooze()` calls, while notification actions use their context-validating counterparts.

- [ ] **Step 7: Run tests and commit**

Run: `swift test`

Expected: all reminder tests pass.

Add the four new app adapters/composition source files to the app Sources phase and the two new tests only to the test Sources phase.

```bash
git add Sources/AggieParkPlaceCore/ReminderModels.swift Sources/AggieParkPlaceCore/ReminderEngine.swift Tests/AggieParkPlaceCoreTests/ReminderRouterActionTests.swift Tests/AggieParkPlaceCoreTests/ReminderLifecycleTests.swift AggieParkPlace/ReminderChainStore.swift AggieParkPlace/UNReminderNotificationScheduler.swift AggieParkPlace/NotificationHandler.swift AggieParkPlace/AppReminderServices.swift AggieParkPlace.xcodeproj/project.pbxproj
git add AggieParkPlaceApp.swift
git commit -m "fix: reject stale parking reminder actions"
```

### Task 4: Model recoverable enforcement submission

**Files:**
- Create: `Sources/AggieParkPlaceCore/EnforcementReportingCore.swift`
- Create: `Tests/AggieParkPlaceCoreTests/EnforcementSubmissionMachineTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify later: `TicketManager.swift`

**Interfaces:**
- Produces: `EnforcementSubmissionState` and `EnforcementSubmissionMachine`.

- [ ] **Step 1: Write failing submission-state tests**

```swift
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class EnforcementSubmissionMachineTests: XCTestCase {
    func testQueuedWriteStartsCooldownWithoutWaitingForServer() {
        var machine = EnforcementSubmissionMachine()
        let now = Date(timeIntervalSince1970: 1_000)
        machine.queued(documentID: "doc-1", at: now, cooldown: 60)
        XCTAssertEqual(machine.state, .queued(documentID: "doc-1", queuedAt: now))
        XCTAssertFalse(machine.canSubmit(at: now.addingTimeInterval(59)))
        XCTAssertTrue(machine.canSubmit(at: now.addingTimeInterval(60)))
    }

    func testOnlyMatchingCompletionCanAcknowledgeOrFailCurrentWrite() {
        var machine = EnforcementSubmissionMachine()
        let now = Date(timeIntervalSince1970: 1_000)
        machine.queued(documentID: "doc-2", at: now, cooldown: 60)
        machine.acknowledged(documentID: "doc-1", at: now)
        XCTAssertEqual(machine.state, .queued(documentID: "doc-2", queuedAt: now))
        machine.failed(documentID: "doc-2", message: "offline")
        XCTAssertEqual(machine.state, .failed(message: "offline"))
        XCTAssertFalse(machine.canSubmit(at: now.addingTimeInterval(59)))
        XCTAssertTrue(machine.canSubmit(at: now.addingTimeInterval(60)))
    }

    func testMatchingAcknowledgementRetainsBoundedCooldown() {
        var machine = EnforcementSubmissionMachine()
        let now = Date(timeIntervalSince1970: 1_000)
        machine.queued(documentID: "doc-3", at: now, cooldown: 60)
        machine.acknowledged(documentID: "doc-3", at: now.addingTimeInterval(5))
        XCTAssertEqual(
            machine.state,
            .acknowledged(documentID: "doc-3", acknowledgedAt: now.addingTimeInterval(5))
        )
        XCTAssertFalse(machine.canSubmit(at: now.addingTimeInterval(59)))
        XCTAssertTrue(machine.canSubmit(at: now.addingTimeInterval(60)))
    }
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter EnforcementSubmissionMachineTests`

Expected: compilation fails because the enforcement types do not exist.

- [ ] **Step 3: Implement the state machine**

```swift
// excerpt for Sources/AggieParkPlaceCore/EnforcementReportingCore.swift
import Foundation

enum EnforcementSubmissionState: Equatable, Sendable {
    case idle
    case queued(documentID: String, queuedAt: Date)
    case acknowledged(documentID: String, acknowledgedAt: Date)
    case failed(message: String)
}

struct EnforcementSubmissionMachine: Equatable, Sendable {
    private(set) var state: EnforcementSubmissionState = .idle
    private(set) var cooldownUntil: Date?

    func canSubmit(at date: Date) -> Bool {
        guard let cooldownUntil else { return true }
        return date >= cooldownUntil
    }

    mutating func queued(documentID: String, at date: Date, cooldown: TimeInterval) {
        state = .queued(documentID: documentID, queuedAt: date)
        cooldownUntil = date.addingTimeInterval(cooldown)
    }

    mutating func acknowledged(documentID: String, at date: Date) {
        guard case .queued(let current, _) = state, current == documentID else { return }
        state = .acknowledged(documentID: documentID, acknowledgedAt: date)
    }

    mutating func failed(documentID: String, message: String) {
        guard case .queued(let current, _) = state, current == documentID else { return }
        state = .failed(message: message)
    }
}
```

- [ ] **Step 4: Run and verify GREEN**

Run: `swift test --filter EnforcementSubmissionMachineTests`

Expected: 3 tests pass, 0 failures.

- [ ] **Step 5: Commit the submission model**

Add the core source to the app Sources phase and its test only to the test Sources phase.

```bash
git add Sources/AggieParkPlaceCore/EnforcementReportingCore.swift Tests/AggieParkPlaceCoreTests/EnforcementSubmissionMachineTests.swift AggieParkPlace.xcodeproj/project.pbxproj
git commit -m "fix: model queued enforcement reports"
```

### Task 5: Prevent backlog alerts and make proximity user-relative

**Files:**
- Modify: `Sources/AggieParkPlaceCore/EnforcementReportingCore.swift`
- Create: `Tests/AggieParkPlaceCoreTests/EnforcementSnapshotReducerTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: platform-neutral report snapshots, cache/server metadata, current time, reporter ID, and optional fresh user coordinate.
- Produces: filtered feed and new nearby alert count.

- [ ] **Step 1: Write failing reducer tests**

Cover these exact cases:

```swift
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class EnforcementSnapshotReducerTests: XCTestCase {
func testCacheAndFirstServerSnapshotsNeverAlert() {
    var reducer = makeReducer()
    let report = makeReport(id: "a", metersEastOfCampus: 100)
    XCTAssertEqual(
        reducer.consume(.init(reports: [report], addedReports: [report], isFromCache: true), now: now, localReporterID: "me", userCoordinate: campus).nearbyAlertCount,
        0
    )
    XCTAssertEqual(
        reducer.consume(.init(reports: [report], addedReports: [report], isFromCache: false), now: now, localReporterID: "me", userCoordinate: campus).nearbyAlertCount,
        0
    )
}

func testLaterNearbyAdditionAlertsExactlyOnce() {
    var reducer = primedReducer()
    let report = makeReport(id: "new", metersEastOfCampus: 100)
    let input = EnforcementSnapshotInput(reports: [report], addedReports: [report], isFromCache: false)
    XCTAssertEqual(reducer.consume(input, now: now, localReporterID: "me", userCoordinate: campus).nearbyAlertCount, 1)
    XCTAssertEqual(reducer.consume(input, now: now, localReporterID: "me", userCoordinate: campus).nearbyAlertCount, 0)
}

func testCampusNearbyButUserFarDoesNotAlert() {
    var reducer = primedReducer()
    let report = makeReport(id: "new", metersEastOfCampus: 100)
    let userFarAway = GeoPoint(latitude: 38.60, longitude: -121.75)
    let result = reducer.consume(
        .init(reports: [report], addedReports: [report], isFromCache: false),
        now: now,
        localReporterID: "me",
        userCoordinate: userFarAway
    )
    XCTAssertEqual(result.nearbyAlertCount, 0)
}

func testOwnAndExpiredReportsAreExcludedFromFeedAndAlerts() {
    var reducer = primedReducer()
    let own = makeReport(id: "own", metersEastOfCampus: 100, reporterID: "me")
    let expired = makeReport(
        id: "old",
        metersEastOfCampus: 100,
        timestamp: now.addingTimeInterval(-(30 * 60 + 1))
    )
    let result = reducer.consume(
        .init(reports: [own, expired], addedReports: [own, expired], isFromCache: false),
        now: now,
        localReporterID: "me",
        userCoordinate: campus
    )
    XCTAssertTrue(result.visibleReports.isEmpty)
    XCTAssertEqual(result.nearbyAlertCount, 0)
}

func testNilLocationRecordsSeenKeyWithoutDelayedAlert() {
    var reducer = primedReducer()
    let report = makeReport(id: "new", metersEastOfCampus: 100)
    let input = EnforcementSnapshotInput(
        reports: [report],
        addedReports: [report],
        isFromCache: false
    )
    XCTAssertEqual(
        reducer.consume(input, now: now, localReporterID: "me", userCoordinate: nil).nearbyAlertCount,
        0
    )
    XCTAssertEqual(
        reducer.consume(
            input,
            now: now.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        ).nearbyAlertCount,
        0
    )
}

func testAlertCooldownIsOneHundredTwentySeconds() {
    var reducer = primedReducer()
    let first = makeReport(id: "first", metersEastOfCampus: 100)
    XCTAssertEqual(
        reducer.consume(
            .init(reports: [first], addedReports: [first], isFromCache: false),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        ).nearbyAlertCount,
        1
    )

    let secondDate = now.addingTimeInterval(60)
    let second = makeReport(id: "second", metersEastOfCampus: 100, timestamp: secondDate)
    XCTAssertEqual(
        reducer.consume(
            .init(reports: [second], addedReports: [second], isFromCache: false),
            now: secondDate,
            localReporterID: "me",
            userCoordinate: campus
        ).nearbyAlertCount,
        0
    )

    let thirdDate = now.addingTimeInterval(121)
    let third = makeReport(id: "third", metersEastOfCampus: 100, timestamp: thirdDate)
    XCTAssertEqual(
        reducer.consume(
            .init(reports: [third], addedReports: [third], isFromCache: false),
            now: thirdDate,
            localReporterID: "me",
            userCoordinate: campus
        ).nearbyAlertCount,
        1
    )
}

func testSeenKeysArePrunedWithTheReportWindow() {
    var reducer = primedReducer()
    let report = makeReport(id: "new", metersEastOfCampus: 100)
    _ = reducer.consume(
        .init(reports: [report], addedReports: [report], isFromCache: false),
        now: now,
        localReporterID: "me",
        userCoordinate: nil
    )
    XCTAssertEqual(reducer.seenKeyCount, 1)
    reducer.prune(at: now.addingTimeInterval(30 * 60 + 1))
    XCTAssertEqual(reducer.seenKeyCount, 0)
}

func testSnapshotCoordinatorPresentsOnlyPositiveNearbyCount() {
    let presenter = FakeEnforcementAlertPresenter()
    var coordinator = EnforcementSnapshotCoordinator(
        reducer: makeReducer(),
        presenter: presenter
    )
    _ = coordinator.consume(
        .init(reports: [], addedReports: [], isFromCache: false),
        now: now,
        localReporterID: "me",
        userCoordinate: campus
    )
    let report = makeReport(id: "new", metersEastOfCampus: 100)
    let input = EnforcementSnapshotInput(
        reports: [report],
        addedReports: [report],
        isFromCache: false
    )
    _ = coordinator.consume(
        input,
        now: now,
        localReporterID: "me",
        userCoordinate: campus
    )
    _ = coordinator.consume(
        input,
        now: now.addingTimeInterval(1),
        localReporterID: "me",
        userCoordinate: campus
    )
    XCTAssertEqual(presenter.counts, [1])
}
}

private final class FakeEnforcementAlertPresenter: EnforcementAlertPresenting {
    private(set) var counts: [Int] = []
    func notifyEnforcementReport(count: Int) { counts.append(count) }
}
```

The suite above covers own-report exclusion, nil fresh location without delayed alerts, the 120-second alert cooldown, the 30-minute report window, and seen-key pruning.

Keep the test geometry deterministic with these helpers in `EnforcementSnapshotReducerTests.swift`:

```swift
private extension EnforcementSnapshotReducerTests {
var now: Date {
    ISO8601DateFormatter().date(from: "2026-07-10T10:00:00-07:00")!
}

var campus: GeoPoint {
    GeoPoint(latitude: 38.5382, longitude: -121.7617)
}

private func makeReducer() -> EnforcementSnapshotReducer {
    EnforcementSnapshotReducer(
        campusCenter: campus,
        campusRadiusMeters: 2_000,
        alertRadiusMeters: 2_000,
        reportMaxAge: 30 * 60,
        alertCooldown: 120
    )
}

private func primedReducer() -> EnforcementSnapshotReducer {
    var reducer = makeReducer()
    _ = reducer.consume(
        .init(reports: [], addedReports: [], isFromCache: false),
        now: now,
        localReporterID: "me",
        userCoordinate: campus
    )
    return reducer
}

private func makeReport(
    id: String,
    metersEastOfCampus: Double,
    timestamp: Date? = nil,
    reporterID: String = "someone-else"
) -> EnforcementReportRecord {
    let metersPerLongitudeDegree = 111_320 * cos(campus.latitude * .pi / 180)
    return EnforcementReportRecord(
        id: id,
        coordinate: GeoPoint(
            latitude: campus.latitude,
            longitude: campus.longitude + metersEastOfCampus / metersPerLongitudeDegree
        ),
        timestamp: timestamp ?? now,
        reporterID: reporterID
    )
}
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter EnforcementSnapshotReducerTests`

Expected: compilation fails because snapshot reducer types do not exist.

- [ ] **Step 3: Implement the reducer**

Define:

```swift
struct EnforcementReportRecord: Identifiable, Equatable, Sendable {
    let id: String
    let coordinate: GeoPoint
    let timestamp: Date
    let reporterID: String
}

struct EnforcementSnapshotInput: Equatable, Sendable {
    let reports: [EnforcementReportRecord]
    let addedReports: [EnforcementReportRecord]
    let isFromCache: Bool
}

struct EnforcementSnapshotResult: Equatable, Sendable {
    let visibleReports: [EnforcementReportRecord]
    let nearbyAlertCount: Int
}

protocol EnforcementSnapshotReducing {
    init(
        campusCenter: GeoPoint,
        campusRadiusMeters: Double,
        alertRadiusMeters: Double,
        reportMaxAge: TimeInterval,
        alertCooldown: TimeInterval
    )

    mutating func consume(
        _ input: EnforcementSnapshotInput,
        now: Date,
        localReporterID: String,
        userCoordinate: GeoPoint?
    ) -> EnforcementSnapshotResult

    mutating func prune(at now: Date)
}

struct EnforcementSnapshotCoordinator {
    private var reducer: EnforcementSnapshotReducer
    private let presenter: EnforcementAlertPresenting

    init(
        reducer: EnforcementSnapshotReducer,
        presenter: EnforcementAlertPresenting
    ) {
        self.reducer = reducer
        self.presenter = presenter
    }

    mutating func consume(
        _ input: EnforcementSnapshotInput,
        now: Date,
        localReporterID: String,
        userCoordinate: GeoPoint?
    ) -> EnforcementSnapshotResult {
        let result = reducer.consume(
            input,
            now: now,
            localReporterID: localReporterID,
            userCoordinate: userCoordinate
        )
        if result.nearbyAlertCount > 0 {
            presenter.notifyEnforcementReport(count: result.nearbyAlertCount)
        }
        return result
    }
}
```

Implement `EnforcementSnapshotReducer` as an `Equatable`, `Sendable` value type conforming to `EnforcementSnapshotReducing`; its private state is the server-primed flag, seen-key timestamps, and last alert date. Expose an internal read-only `seenKeyCount` computed property for bounded-state testing. Defaults belong on an additional concrete convenience initializer (protocol requirements cannot declare default arguments).

Reducer rules:

1. Feed requires age no more than 30 minutes, within 2 km of campus, and not own reporter.
2. Cache snapshots update the feed and seen-key timestamps, but do not set `primedFromServer` and never alert.
3. First server snapshot records all keys, sets `primedFromServer = true`, and never alerts.
4. Later server additions are recorded before proximity filtering so nil location cannot cause a delayed alert.
5. An alert additionally requires user location and distance at most 2 km from user.
6. Enforce the existing 120-second local-alert cooldown.
7. Prune seen keys older than the 30-minute window.

Use `ParkingCoveragePlanner.distanceMeters` for distances.

- [ ] **Step 4: Run and verify GREEN**

Run: `swift test --filter EnforcementSnapshotReducerTests`

Expected: every reducer test passes.

- [ ] **Step 5: Commit the reducer**

Add the reducer test only to the existing test Sources phase.

```bash
git add Sources/AggieParkPlaceCore/EnforcementReportingCore.swift Tests/AggieParkPlaceCoreTests/EnforcementSnapshotReducerTests.swift AggieParkPlace.xcodeproj/project.pbxproj
git commit -m "fix: filter new enforcement reports by user proximity"
```

### Task 6: Integrate Firestore state without breaking the no-Firebase build

**Files:**
- Modify: `Sources/AggieParkPlaceCore/EnforcementReportingCore.swift`
- Modify: `TicketManager.swift:13-305`
- Modify: `AggieParkPlaceApp.swift:458-495, 578-595`
- Create: `Tests/AggieParkPlaceCoreTests/TicketManagerContractTests.swift`
- Create: `Tests/AggieParkPlaceCoreTests/EnforcementSubmissionCoordinatorTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`

**Interfaces:**
- Both conditional branches expose:

```swift
protocol TicketManaging: AnyObject {
    var recentReports: [EnforcementReportRecord] { get }
    var enforcementReportingAvailable: Bool { get }
    var submissionState: EnforcementSubmissionState { get }
    var canSubmitReport: Bool { get }
    var listenerErrorMessage: String? { get }

    func bootstrapIfNeeded()
    func reportTicket(at coordinate: CLLocationCoordinate2D)
}
```

Both concrete conditional branches conform and expose those five properties as `@Published private(set)`.

Move write orchestration behind a SwiftPM-testable seam:

```swift
struct PendingEnforcementReport: Equatable, Sendable {
    let coordinate: GeoPoint
    let timestamp: Date
    let reporterID: String
    let campusID: String
}

protocol EnforcementReportWriting: AnyObject {
    func reserveDocumentID() -> String
    func enqueue(
        _ report: PendingEnforcementReport,
        documentID: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) throws
}

protocol EnforcementSubmissionCoordinating: AnyObject {
    var machine: EnforcementSubmissionMachine { get }
    var onStateChange: ((EnforcementSubmissionMachine) -> Void)? { get set }
    init(
        writer: EnforcementReportWriting,
        clock: AppClock,
        cooldown: TimeInterval
    )

    func submit(coordinate: GeoPoint, reporterID: String, campusID: String)
    func refreshAvailability()
    var canSubmit: Bool { get }
}

struct EnforcementFeedState: Equatable, Sendable {
    private(set) var recentReports: [EnforcementReportRecord] = []
    private(set) var listenerErrorMessage: String?

    mutating func applyReports(_ reports: [EnforcementReportRecord]) {
        recentReports = reports
        listenerErrorMessage = nil
    }

    mutating func applyListenerError(_ message: String) {
        listenerErrorMessage = message
    }
}
```

The concrete `EnforcementSubmissionCoordinator: EnforcementSubmissionCoordinating` adds the convenience default `cooldown: TimeInterval = 60` and serializes all methods/completions on one executor. It reserves an ID, transitions to `.queued` and publishes immediately, then invokes `enqueue`. A synchronous enqueue throw applies matching `.failed` while retaining the cooldown. Completion updates only the still-current document. `refreshAvailability()` republishes at the cooldown boundary.

The production location seam is explicit and converts Core Location into the core model before invoking the reducer:

```swift
protocol EnforcementLocationProviding: AnyObject {
    func freshCoordinate(at date: Date) -> GeoPoint?
}

final class GeoManagerEnforcementLocationProvider: EnforcementLocationProviding {
    func freshCoordinate(at date: Date) -> GeoPoint? {
        GeoManager.shared.freshCoordinate(at: date)
    }
}
```

`GeoManager.freshCoordinate(at:)` is produced by Task 3 of the arrival plan and re-runs the 30-second/100 m sample policy at read time. Inject `GeoManagerEnforcementLocationProvider` and the `AppReminderServices.shared.scheduler` alert presenter into `TicketManager`; do not have reducer code reach either singleton directly.

- [ ] **Step 1: Write a failing source-contract test**

Read `TicketManager.swift` as text and assert both compilation branches contain the five published properties and two public methods. This test prevents the no-Firebase fallback from drifting when the Firebase branch changes and locks the Firestore/core coordinate conversion:

```swift
import Foundation
import XCTest

final class TicketManagerContractTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private var source: String {
        get throws {
            return try String(
                contentsOf: root.appendingPathComponent("TicketManager.swift"),
                encoding: .utf8
            )
        }
    }

    func testFirebaseAndFallbackExposeSamePublicContract() throws {
        let branches = try source.components(separatedBy: "\n#else\n")
        XCTAssertEqual(branches.count, 2)
        for branch in branches {
            for symbol in [
                "recentReports",
                "enforcementReportingAvailable",
                "submissionState",
                "canSubmitReport",
                "listenerErrorMessage",
                "func bootstrapIfNeeded()",
                "func reportTicket(at"
            ] {
                XCTAssertTrue(branch.contains(symbol), "Missing \(symbol)")
            }
        }
    }

    func testFirestoreAndCoreGeoPointsAreConvertedExplicitly() throws {
        let source = try self.source
        XCTAssertTrue(source.contains("FirebaseFirestore.GeoPoint("))
        XCTAssertTrue(source.contains("GeoManagerEnforcementLocationProvider"))
        XCTAssertTrue(source.contains("coordinate: GeoPoint("))
        XCTAssertTrue(source.contains("EnforcementSubmissionCoordinator"))
        XCTAssertTrue(source.contains("EnforcementFeedState"))
        XCTAssertTrue(source.contains("EnforcementAlertPresenting"))
    }

    func testCampusFeedDoesNotClaimEveryReportIsNearTheUser() throws {
        let app = try String(
            contentsOf: root.appendingPathComponent("AggieParkPlaceApp.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(app.contains("Enforcement reported nearby!"))
        XCTAssertTrue(app.contains("Recent enforcement report on campus"))
    }
}
```

This contract test is structural. The pure state/reducer suites prove behavior, the normal no-Firebase app build proves the fallback compiles, and a Firebase-configured build remains the compile gate for the guarded Firestore adapter.

Add the integrated coordinator behavior test:

```swift
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class EnforcementSubmissionCoordinatorTests: XCTestCase {
    func testNeverCompletingWriteQueuesImmediatelyRecoversAndIgnoresOldCompletion() {
        let clock = MutableClock(now: Date(timeIntervalSince1970: 1_000))
        let writer = FakeEnforcementWriter(ids: ["doc-1", "doc-2"])
        let coordinator = EnforcementSubmissionCoordinator(writer: writer, clock: clock)

        coordinator.submit(
            coordinate: GeoPoint(latitude: 38.539, longitude: -121.75),
            reporterID: "me",
            campusID: "ucdavis"
        )
        XCTAssertEqual(
            coordinator.machine.state,
            .queued(documentID: "doc-1", queuedAt: clock.now)
        )
        XCTAssertFalse(coordinator.canSubmit)

        clock.now = clock.now.addingTimeInterval(60)
        coordinator.refreshAvailability()
        XCTAssertTrue(coordinator.canSubmit)
        coordinator.submit(
            coordinate: GeoPoint(latitude: 38.539, longitude: -121.75),
            reporterID: "me",
            campusID: "ucdavis"
        )

        writer.complete(documentID: "doc-1", with: .success(()))
        XCTAssertEqual(
            coordinator.machine.state,
            .queued(documentID: "doc-2", queuedAt: clock.now)
        )
        writer.complete(documentID: "doc-2", with: .success(()))
        XCTAssertEqual(
            coordinator.machine.state,
            .acknowledged(documentID: "doc-2", acknowledgedAt: clock.now)
        )
    }

    func testListenerErrorRetainsLastSuccessfulFeed() {
        var feed = EnforcementFeedState()
        let report = EnforcementReportRecord(
            id: "report-1",
            coordinate: GeoPoint(latitude: 38.539, longitude: -121.75),
            timestamp: Date(timeIntervalSince1970: 1_000),
            reporterID: "someone-else"
        )
        feed.applyReports([report])
        feed.applyListenerError("offline")
        XCTAssertEqual(feed.recentReports, [report])
        XCTAssertEqual(feed.listenerErrorMessage, "offline")
    }
}

private final class FakeEnforcementWriter: EnforcementReportWriting {
    private var ids: [String]
    private var completions: [String: (Result<Void, Error>) -> Void] = [:]

    init(ids: [String]) { self.ids = ids }

    func reserveDocumentID() -> String { ids.removeFirst() }

    func enqueue(
        _ report: PendingEnforcementReport,
        documentID: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) throws {
        completions[documentID] = completion
    }

    func complete(documentID: String, with result: Result<Void, Error>) {
        completions.removeValue(forKey: documentID)?(result)
    }
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter TicketManagerContractTests`

Expected: assertions fail because the new API is absent.

- [ ] **Step 3: Integrate queued submission**

`TicketManager` injects and observes `EnforcementSubmissionCoordinator`; it does not duplicate write-state transitions. It also owns `EnforcementFeedState`, applying successful reducer feeds or an error string without clearing the last successful reports. The Firestore writer adapter:

1. Create `let reference = db.collection(reportCollection).document()`.
2. Call `reference.setData(data)`.
3. Returns the reserved ID to the coordinator, which immediately publishes `.queued` before invoking the writer.
4. Schedule a main-queue refresh for the 60-second cooldown boundary.
5. In completion, update only if the completed document still matches the queued state.

The button copy becomes:

- queued: “Report queued—will send when online”
- acknowledged: “Report sent”
- failed before cooldown expiry: “Report failed—retry available shortly”
- failed after cooldown expiry: “Report failed—tap to retry”
- idle: “Report Enforcement”

The report feed uses neutral copy—“Recent enforcement report on campus”—because feed inclusion is campus-relative. Only the local notification generated after the user-distance reducer passes may say “near you.” Do not rewrite the surrounding glass layout.

- [ ] **Step 4: Integrate server-aware priming and fresh location**

Use `FirebaseFirestore.GeoPoint` explicitly in the Firestore-only DTO and write dictionary, because the app now also defines the platform-neutral core `GeoPoint`. Map at the adapter boundary:

```swift
let record = EnforcementReportRecord(
    id: document.documentID,
    coordinate: GeoPoint(
        latitude: dto.location.latitude,
        longitude: dto.location.longitude
    ),
    timestamp: dto.timestamp,
    reporterID: dto.reporterID
)

let data: [String: Any] = [
    "location": FirebaseFirestore.GeoPoint(
        latitude: coordinate.latitude,
        longitude: coordinate.longitude
    ),
    "timestamp": FieldValue.serverTimestamp(),
    "reporterID": localReporterID,
    "campus": campusID
]
```

Pass `snapshot.metadata.isFromCache` and mapped `.added` changes to `EnforcementSnapshotCoordinator`, injecting the `EnforcementAlertPresenting` scheduler from `AppReminderServices`. The coordinator calls the presenter only for a positive reducer count, while every snapshot still updates the feed result. Obtain user location only through the injected `EnforcementLocationProviding` adapter.

Listener errors preserve the last feed and publish `listenerErrorMessage`.

- [ ] **Step 5: Update the no-Firebase branch**

Expose identical published properties with `enforcementReportingAvailable = false`, `submissionState = .idle`, `canSubmitReport = false`, and a nil listener error. The two methods remain safe no-ops with a diagnostic message.

- [ ] **Step 6: Run tests and commit**

Run: `swift test --filter 'EnforcementSubmissionCoordinatorTests|TicketManagerContractTests'` and then `swift test`

Expected: all tests pass, including source contract.

Add both new Task 6 tests only to the existing test Sources phase; `EnforcementReportingCore.swift` is already an app source.

```bash
git add Sources/AggieParkPlaceCore/EnforcementReportingCore.swift TicketManager.swift Tests/AggieParkPlaceCoreTests/TicketManagerContractTests.swift Tests/AggieParkPlaceCoreTests/EnforcementSubmissionCoordinatorTests.swift AggieParkPlace.xcodeproj/project.pbxproj
git add AggieParkPlaceApp.swift
git commit -m "fix: keep enforcement reporting recoverable"
```

### Task 7: Audit reminder wiring, add the privacy manifest, and document delivery

**Files:**
- Create: `AggieParkPlace/PrivacyInfo.xcprivacy`
- Create: `Tests/AggieParkPlaceCoreTests/PrivacyManifestTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `README.md:1-93`

**Interfaces:**
- Produces: audited Xcode membership for all reminder/enforcement sources and tests, an App Store-valid UserDefaults required-reason declaration, and accurate enforcement background behavior.

- [ ] **Step 1: Write failing privacy-manifest tests**

```swift
import Foundation
import XCTest

final class PrivacyManifestTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testManifestDeclaresAppPrivateUserDefaultsReason() throws {
        let url = root.appendingPathComponent("AggieParkPlace/PrivacyInfo.xcprivacy")
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        let types = try XCTUnwrap(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let defaults = try XCTUnwrap(types.first {
            $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults"
        })
        XCTAssertEqual(defaults["NSPrivacyAccessedAPITypeReasons"] as? [String], ["CA92.1"])
    }

    func testProjectCopiesPrivacyManifestAsResource() throws {
        let project = try String(
            contentsOf: root.appendingPathComponent("AggieParkPlace.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        XCTAssertTrue(project.contains("PrivacyInfo.xcprivacy in Resources"))
    }

    func testProjectBuildsEveryReminderAndEnforcementSourceAndTest() throws {
        let project = try String(
            contentsOf: root.appendingPathComponent("AggieParkPlace.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        for name in [
            "ReminderModels.swift",
            "ReminderEngine.swift",
            "EnforcementReportingCore.swift",
            "ReminderChainStore.swift",
            "UNReminderNotificationScheduler.swift",
            "AppReminderServices.swift",
            "NotificationHandler.swift"
        ] {
            XCTAssertTrue(project.contains("\(name) in Sources"), "Missing app source: \(name)")
        }
        for name in [
            "PacificParkingCalendarTests.swift",
            "ReminderChainStoreContractTests.swift",
            "ReminderRouterSchedulingTests.swift",
            "ReminderTestDoubles.swift",
            "ReminderRouterActionTests.swift",
            "ReminderLifecycleTests.swift",
            "EnforcementSubmissionMachineTests.swift",
            "EnforcementSubmissionCoordinatorTests.swift",
            "EnforcementSnapshotReducerTests.swift",
            "TicketManagerContractTests.swift",
            "PrivacyManifestTests.swift"
        ] {
            XCTAssertTrue(project.contains("\(name) in Sources"), "Missing test source: \(name)")
        }
    }
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter PrivacyManifestTests`

Expected: test fails because the manifest does not exist.

- [ ] **Step 3: Create the manifest**

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSPrivacyTracking</key>
    <false/>
    <key>NSPrivacyTrackingDomains</key>
    <array/>
    <key>NSPrivacyCollectedDataTypes</key>
    <array/>
    <key>NSPrivacyAccessedAPITypes</key>
    <array>
        <dict>
            <key>NSPrivacyAccessedAPIType</key>
            <string>NSPrivacyAccessedAPICategoryUserDefaults</string>
            <key>NSPrivacyAccessedAPITypeReasons</key>
            <array>
                <string>CA92.1</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
```

- [ ] **Step 4: Audit source/test wiring and add the manifest only as a resource**

Keep the existing explicit Xcode 14 project structure and object version 56. Verify `ReminderModels.swift`, `ReminderEngine.swift`, and `EnforcementReportingCore.swift` plus the four app adapters/composition files are already in the app Sources phase. Verify every reminder/enforcement test and `ReminderTestDoubles.swift` is only in `AggieParkPlaceTests`; add the new `PrivacyManifestTests.swift` there. The shared scheme already runs that target.

Add one `PBXFileReference` for `PrivacyInfo.xcprivacy` with `lastKnownFileType = text.xml`, one `PBXBuildFile`, group membership, and one entry in app resources phase `1F4C5B722C4A001100A00001`. Do not add the privacy manifest to Sources.

- [ ] **Step 5: Correct README**

State explicitly:

- arrival reminders are local and support background/suspended delivery when Always Location is granted and the app was not force-quit;
- enforcement alerts are foreground/process-active best effort because the listener is client-only;
- suspended/terminated enforcement delivery requires a backend using APNs/FCM;
- “nearby” enforcement means within 2 km of a fresh user location;
- a Firebase-enabled distributed build must update App Store privacy disclosures for report location, timestamp, and a persistent pseudonymous app-generated reporter ID.

- [ ] **Step 6: Run GREEN tests and lint**

Run:

```bash
swift test --filter PrivacyManifestTests
plutil -lint AggieParkPlace/PrivacyInfo.xcprivacy AggieParkPlace.xcodeproj/project.pbxproj
```

Expected: tests pass and both plist files lint successfully.

- [ ] **Step 7: Commit privacy and documentation**

```bash
git add AggieParkPlace/PrivacyInfo.xcprivacy AggieParkPlace.xcodeproj/project.pbxproj Tests/AggieParkPlaceCoreTests/PrivacyManifestTests.swift README.md
git diff --cached --check
git diff --cached --stat
git commit -m "build: wire reminder enforcement and privacy"
```

### Task 8: Verify the complete repair

**Files:**
- Modify only if verification reveals a defect: the file named by the failure.
- Record final evidence in: `docs/testing/reminder-enforcement-checklist.md`

**Interfaces:**
- Consumes: both implementation plans.
- Produces: complete automated, build, bundle, and device verification evidence.

- [ ] **Step 1: Run focused and full SwiftPM tests**

Run:

```bash
swift test --filter 'ReminderRouterSchedulingTests|ReminderRouterActionTests|ReminderLifecycleTests'
swift test --filter 'EnforcementSubmissionMachineTests|EnforcementSnapshotReducerTests'
swift test
```

Expected: every command reports 0 failures.

- [ ] **Step 2: Run static validation**

Run:

```bash
git diff --check
plutil -lint AggieParkPlace.xcodeproj/project.pbxproj AggieParkPlace/Info.plist AggieParkPlace/AggieParkPlace.entitlements AggieParkPlace/PrivacyInfo.xcprivacy
xmllint --noout AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme
```

Expected: every command exits 0.

- [ ] **Step 3: Run the app-hosted XCTest suite and both builds**

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun simctl list devices available
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project AggieParkPlace.xcodeproj -scheme AggieParkPlace -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project AggieParkPlace.xcodeproj -scheme AggieParkPlace -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project AggieParkPlace.xcodeproj -scheme AggieParkPlace -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build
```

Set `SIMULATOR_UDID` to a UUID from the available-device output before testing; do not hard-code a simulator model that may not exist on the machine.

Expected: tests and builds succeed. Full Xcode is absent from the current Mac, so this gate remains explicitly unverified until Xcode is available.

If Firebase packages are configured in the project, repeat the Debug build with that configuration and record that the guarded `FirebaseFirestore.GeoPoint` branch compiles. If Firebase is not configured, record that adapter compile gate as unavailable rather than treating the fallback build as proof of the Firebase branch.

- [ ] **Step 4: Inspect the built privacy manifest**

Run:

```bash
test -f .build/DerivedData/Build/Products/Debug-iphonesimulator/AggieParkPlace.app/PrivacyInfo.xcprivacy
plutil -lint .build/DerivedData/Build/Products/Debug-iphonesimulator/AggieParkPlace.app/PrivacyInfo.xcprivacy
```

Expected: file exists and lints successfully.

- [ ] **Step 5: Verify the combined UI without committing the user's work**

Create a disposable detached worktree at the completed task branch. Read the original checkout's `AggieParkPlaceApp.swift` responsive-layout diff and reproduce it in the disposable worktree with `apply_patch`, resolving the diagnostics and neutral enforcement-copy insertion in the combined layout. Do not stage or commit this overlay. Run `swift test`, static plist/XML checks, and—when Xcode is available—the Debug build there. Record the overlay result in the checklist, then remove only the disposable QA worktree.

- [ ] **Step 6: Perform behavioral acceptance checks**

Verify:

1. Current Paid, Snooze, and Open actions work.
2. Yesterday's delivered notification cannot mark today paid.
3. A 23:50 T0 never creates a 00:20 follow-up.
4. A 23:59:59 entry does not schedule T0 at the next day's midnight.
5. Paired enter/inside callbacks while T0 is in flight create one chain.
6. Scheduling or persistence failure cancels untracked requests and permits a retry.
7. An offline Firestore report immediately shows queued and the button becomes available after 60 seconds.
8. First/cache snapshots do not alert; a later nearby report alerts once.
9. Campus-near but user-far reports never say “nearby.”
10. No-Firebase build keeps arrival reminders operational.

- [ ] **Step 7: Commit the completed checklist**

```bash
git add docs/testing/reminder-enforcement-checklist.md
git commit -m "test: document reminder and enforcement verification"
```
