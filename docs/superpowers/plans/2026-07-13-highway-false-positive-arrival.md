# Highway False-Positive Arrival Prevention Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace direct geofence-triggered parking reminders with a deterministic 20-second stationary-arrival confirmation gate.

**Architecture:** Keep Core Location regions as background wake hints, evaluate complete location/motion observations in shared pure Swift code, and route the existing durable reminder engine only after one confirmation session observes at least three eligible samples spanning 20 seconds. Integrate the gate into the existing `GeoManager`, persist only aggregate diagnostic state, and leave the reminder scheduler and chain engine unchanged.

**Tech Stack:** Swift 5.9+, Swift Testing, Core Location, SwiftUI, UserNotifications, SwiftPM, Xcode project static contracts.

## Global Constraints

- Support iOS 15 and macOS 13 package tests.
- Confirmation requires 20 continuous seconds, at least 3 eligible observations, no observation gap over 10 seconds, and no displacement over 25 m.
- Eligible observations require age 0...10 seconds, horizontal accuracy 0...35 m, speed 0...1.5 m/s, speed accuracy 0...2.0 m/s, and distance no more than 125 m from a seeded site.
- One confirmation session lasts no more than 90 monotonic seconds.
- Use `ProcessInfo.processInfo.systemUptime` for dwell and timeout decisions; use wall-clock time only for sample freshness and reminder timestamps.
- Do not persist raw coordinates, exact speed, site name, site ID, region ID, or location history in diagnostics.
- Do not add Core Motion, `CLVisit`, third-party map data, network geometry, dependencies, entitlements, or collected-data disclosures. Declare Apple's narrow `35F9.1` system-boot-time required reason for the monotonic `systemUptime` timer; do not persist or transmit that value.
- Preserve all pre-existing worktree edits. Do not commit, stage, push, merge, or create a pull request.
- Use external scratch paths for builds/tests and remove implementation-created scratch artifacts when verification finishes.

---

### Task 1: Pure arrival observation policy and confirmation gate

**Files:**
- Modify: `Sources/AggieParkPlaceCore/LocationSamplePolicy.swift`
- Modify: `Tests/AggieParkPlaceCoreTests/LocationSamplePolicyTests.swift`

**Interfaces:**
- Consumes: `GeoPoint`, `ParkingSite`, `ParkingCoveragePlanner.distanceMeters(from:to:)`.
- Produces: `ArrivalLocationObservation`, `ArrivalObservationRejection`, `ArrivalObservationEvaluation`, `ArrivalConfirmationPolicy`, `ArrivalConfirmationResetReason`, `ArrivalConfirmationTransition`, and `ArrivalConfirmationGate`.

- [ ] **Step 1: Write policy boundary tests before production code**

Add tests that construct observations with explicit wall and monotonic times and assert:

```swift
#expect(policy.evaluate(highway, now: now, sites: sites) == .rejected(.moving))
#expect(policy.evaluate(outside, now: now, sites: sites) == .rejected(.outsideParkingZone))
#expect(policy.evaluate(exactBoundaries, now: now, sites: sites) == .eligible(siteID: "parking.v2.a"))
```

Cover stale, future, invalid coordinate, invalid/inaccurate horizontal accuracy, invalid/moving speed, invalid/inaccurate speed accuracy, deterministic nearest-site selection, and exact/just-outside boundaries.

- [ ] **Step 2: Run the focused policy test and verify RED**

Run:

```bash
swift test --scratch-path /tmp/AggieParkPlace-arrival-red-policy --filter LocationSamplePolicyTests
```

Expected: compilation fails because the new arrival types do not exist. Preserve the failing output as TDD evidence, then remove the scratch path before the next phase.

- [ ] **Step 3: Implement the minimal pure policy**

Add these shapes to `LocationSamplePolicy.swift`:

```swift
struct ArrivalLocationObservation: Equatable, Sendable {
    let coordinate: GeoPoint
    let timestamp: Date
    let horizontalAccuracy: Double
    let speed: Double
    let speedAccuracy: Double
    let monotonicTime: TimeInterval
}

enum ArrivalObservationRejection: String, Equatable, Sendable {
    case stale, futureDated, invalidCoordinate, invalidTimestamp
    case invalidAccuracy, inaccurate, invalidSpeed, moving
    case invalidSpeedAccuracy, inaccurateSpeed, outsideParkingZone
}

enum ArrivalObservationEvaluation: Equatable, Sendable {
    case eligible(siteID: String)
    case rejected(ArrivalObservationRejection)
}

struct ArrivalConfirmationPolicy: Equatable, Sendable {
    let maxAge: TimeInterval
    let maxHorizontalAccuracy: Double
    let maxSpeed: Double
    let maxSpeedAccuracy: Double
    let siteRadius: Double

    static let parking = ArrivalConfirmationPolicy(
        maxAge: 10,
        maxHorizontalAccuracy: 35,
        maxSpeed: 1.5,
        maxSpeedAccuracy: 2,
        siteRadius: 125
    )

    func evaluate(
        _ observation: ArrivalLocationObservation,
        now: Date,
        sites: [ParkingSite]
    ) -> ArrivalObservationEvaluation
}
```

Validate every finite/range constraint before distance calculation. Sort equal-distance site candidates by stable site ID so catalog ordering cannot affect the result.

- [ ] **Step 4: Run the focused policy test and verify GREEN**

Run the same focused command in a new scratch path. Expected: all `LocationSamplePolicyTests` pass with zero failures.

- [ ] **Step 5: Write confirmation-gate tests before gate code**

Add tests for:

```swift
#expect(gate.begin(at: 100) == .sessionStarted)
#expect(gate.observe(sample(at: 100), now: now, sites: sites) == .stationaryWindowStarted)
#expect(gate.observe(sample(at: 110), now: now, sites: sites) == .none)
#expect(gate.observe(sample(at: 120), now: now, sites: sites) == .confirmed)
```

Also cover 19.999 seconds, fewer than 3 samples, movement, invalid motion waiting without advancement, sample gap, displacement, site switch, duplicate begin, exact 90-second timeout, monotonic rollback, cancellation, and late observations after confirmation.

- [ ] **Step 6: Run gate tests and verify RED**

Run the suite in `/tmp/AggieParkPlace-arrival-red-gate`. Expected: compilation fails because `ArrivalConfirmationGate` and its transitions do not exist.

- [ ] **Step 7: Implement the minimal gate**

Add:

```swift
enum ArrivalConfirmationResetReason: String, Equatable, Sendable {
    case movement, locationQuality, sampleGap, displacement, siteChanged
}

enum ArrivalConfirmationTransition: Equatable, Sendable {
    case none
    case sessionStarted
    case waitingForQuality
    case stationaryWindowStarted
    case stationaryWindowReset(ArrivalConfirmationResetReason)
    case cancelled
    case timedOut
    case confirmed
}

struct ArrivalConfirmationGate: Equatable, Sendable {
    private(set) var isActive = false
    private let policy: ArrivalConfirmationPolicy
    private let confirmationDuration: TimeInterval
    private let sessionDuration: TimeInterval
    private let maximumSampleGap: TimeInterval
    private let maximumDisplacement: Double
    private let minimumSamples: Int

    init(
        policy: ArrivalConfirmationPolicy = .parking,
        confirmationDuration: TimeInterval = 20,
        sessionDuration: TimeInterval = 90,
        maximumSampleGap: TimeInterval = 10,
        maximumDisplacement: Double = 25,
        minimumSamples: Int = 3
    )

    mutating func begin(at monotonicTime: TimeInterval) -> ArrivalConfirmationTransition
    mutating func observe(
        _ observation: ArrivalLocationObservation,
        now: Date,
        sites: [ParkingSite]
    ) -> ArrivalConfirmationTransition
    mutating func expire(at monotonicTime: TimeInterval) -> ArrivalConfirmationTransition
    mutating func cancel() -> ArrivalConfirmationTransition
}
```

Keep session and low-motion window details private. An invalid speed/speed accuracy returns `.waitingForQuality` without advancing the window; movement and other invalid spatial/quality evidence reset it. Confirmation clears all session state before returning `.confirmed`.

- [ ] **Step 8: Run the complete location policy suite and verify GREEN**

Run in a fresh scratch path and expect all tests in `LocationSamplePolicyTests` to pass.

- [ ] **Step 9: Review the Task 1 diff without staging**

Run:

```bash
git diff --check -- Sources/AggieParkPlaceCore/LocationSamplePolicy.swift Tests/AggieParkPlaceCoreTests/LocationSamplePolicyTests.swift
git diff -- Sources/AggieParkPlaceCore/LocationSamplePolicy.swift Tests/AggieParkPlaceCoreTests/LocationSamplePolicyTests.swift
```

Confirm the diff contains only shared-core policy/gate code and tests. Do not commit.

### Task 2: Aggregate arrival-confirmation diagnostics

**Files:**
- Modify: `Sources/AggieParkPlaceCore/DiagnosticsPolicy.swift`
- Modify: `Tests/AggieParkPlaceCoreTests/DiagnosticsPolicyTests.swift`
- Modify: `AggieParkPlace/OperationalDiagnostics.swift`
- Modify: `AggieParkPlaceApp.swift`

**Interfaces:**
- Consumes: `DiagnosticStore.record(_:)` and the existing bounded snapshot codec.
- Produces: `DiagnosticArrivalConfirmationState` and `DiagnosticEvent.arrivalConfirmation(date:state:)`.

- [ ] **Step 1: Write failing diagnostic round-trip and privacy tests**

Add assertions equivalent to:

```swift
let event = DiagnosticEvent.arrivalConfirmation(
    date: now,
    state: .stationaryWindowStarted
)
#expect(snapshot.record(event, now: now))
#expect(snapshot.events[.arrivalConfirmation] == event)
#expect(try DiagnosticSnapshotCodec.decode(
    DiagnosticSnapshotCodec.encode(snapshot, now: now),
    now: now
)?.events[.arrivalConfirmation] == event)
```

Assert the state enum contains only aggregate values and the encoded payload cannot contain seeded site IDs, names, coordinates, region identifiers, or exact speed.

- [ ] **Step 2: Run `DiagnosticsPolicyTests` and verify RED**

Use `/tmp/AggieParkPlace-arrival-red-diagnostics`. Expected: compilation fails on missing diagnostic cases.

- [ ] **Step 3: Implement the typed aggregate event**

Add:

```swift
enum DiagnosticArrivalConfirmationState: String, Codable, Equatable, Sendable {
    case candidateStarted
    case waitingForQuality
    case stationaryWindowStarted
    case resetForMovement
    case resetForLocationQuality
    case cancelled
    case timedOut
    case confirmed
}
```

Add `.arrivalConfirmation` to `DiagnosticEventKind`, add the corresponding `DiagnosticEvent` case, and include it in `kind` and `date` switches. The existing default sanitizer and per-kind latest-event persistence must remain sufficient; do not add raw metrics or identifiers.

Use the existing `OperationalDiagnostics.record(_:)` seam from `GeoManager`; do not add Core Location types to the adapter.

- [ ] **Step 4: Run diagnostic tests and verify GREEN**

Run `DiagnosticsPolicyTests` in a fresh scratch path. Expected: all pass with the encoded snapshot under the existing hard cap.

- [ ] **Step 5: Add UI rendering contract after the core is green**

Extend `eventDescription(_:)` with:

```swift
case .arrivalConfirmation(_, let state):
    return state.rawValue
```

Add a contract assertion that the diagnostics UI handles `.arrivalConfirmation` and displays visible pending copy as `Confirming that you parked…` only while a session is active.

- [ ] **Step 6: Review the diagnostics diff without staging**

Run `git diff --check` on the four files and confirm no raw location/site identity was introduced. Do not commit.

### Task 3: Wire geofence hints into the 20-second gate

**Files:**
- Modify: `AggieParkPlaceApp.swift`
- Modify: `Tests/AggieParkPlaceCoreTests/ReminderAppIntegrationContractTests.swift`
- Modify: `Tests/AggieParkPlaceCoreTests/RepositoryConfigurationTests.swift`

**Interfaces:**
- Consumes: `ArrivalConfirmationGate`, `ArrivalLocationObservation`, `.parking`, and `DiagnosticEvent.arrivalConfirmation`.
- Produces: a `GeoManager` path where only `.confirmed` can call the notification preflight/router.

- [ ] **Step 1: Write failing source-integration contracts**

Add tests that extract the `didEnterRegion`, `didDetermineState`, and `didUpdateLocations` source segments and assert:

```swift
#expect(!didEnter.contains("preflightParkingRegionEvent"))
#expect(!didDetermine.contains("preflightParkingRegionEvent"))
#expect(didEnter.contains("beginArrivalConfirmation"))
#expect(didDetermine.contains("beginArrivalConfirmation"))
#expect(app.contains("case .confirmed:"))
#expect(app.contains("preflightConfirmedParkingArrival()"))
#expect(app.contains("ProcessInfo.processInfo.systemUptime"))
```

Assert the old `activatePayFlowIfAlreadyInsideLot` immediate path is absent, confirmation precision uses `kCLDistanceFilterNone`, and router ingress occurs only inside the confirmed preflight helper.

- [ ] **Step 2: Run integration contracts and verify RED**

Use `/tmp/AggieParkPlace-arrival-red-integration`. Expected: new source contracts fail against the direct-routing implementation.

- [ ] **Step 3: Add gate state and transition handling to `GeoManager`**

Add lock-protected properties:

```swift
private var arrivalConfirmationGate = ArrivalConfirmationGate()
private var latestArrivalObservation: ArrivalLocationObservation?
private var arrivalConfirmationTimeoutWorkItem: DispatchWorkItem?
```

Add helpers:

```swift
private func beginArrivalConfirmation()
private func consumeArrivalObservation(_ observation: ArrivalLocationObservation)
private func handleArrivalTransition(_ transition: ArrivalConfirmationTransition)
private func cancelArrivalConfirmation()
private func expireArrivalConfirmation()
private func preflightConfirmedParkingArrival()
```

`beginArrivalConfirmation` must coalesce duplicate callbacks, schedule one generation-safe 90-second timeout, show pending UI only in the foreground, and start unfiltered precision updates. `handleArrivalTransition(.confirmed)` must clear the timeout, stop precision updates, record `.confirmed`, and then call notification preflight exactly once.

- [ ] **Step 4: Replace direct region routing**

In `didEnterRegion` and `.inside`, retain the sentinel branch and region diagnostics, but replace notification preflight with `beginArrivalConfirmation()`.

Replace `activatePayFlowIfAlreadyInsideLot` with a foreground/manual recovery helper that only begins a session when a fresh coordinate is within 125 m of a catalog site. It must never route the reminder directly.

On exit, request a fresh location. Cancel only if the latest observation is fresh/accurate and outside all confirmation zones; unrelated/stale exit evidence cannot override a valid inside observation.

- [ ] **Step 5: Feed complete Core Location observations**

In `didUpdateLocations`, after the existing general sample acceptance, construct:

```swift
let arrivalObservation = ArrivalLocationObservation(
    coordinate: sample.coordinate,
    timestamp: newest.timestamp,
    horizontalAccuracy: newest.horizontalAccuracy,
    speed: newest.speed,
    speedAccuracy: newest.speedAccuracy,
    monotonicTime: ProcessInfo.processInfo.systemUptime
)
```

Store it as the latest observation, begin manual recovery only when foreground/near a seeded site and no session exists, then feed it to the active gate. Remove the old immediate `nowInside` logic.

- [ ] **Step 6: Make precision updates bounded and stationary-capable**

Adapt `startPrecisionMode` so an active confirmation configures `desiredAccuracy = kCLLocationAccuracyBest` and `distanceFilter = kCLDistanceFilterNone`, refreshes the bounded stop work item without creating a second location manager, and enables background updates only with Always authorization. Foreground When In Use confirmation may use standard updates without setting `allowsBackgroundLocationUpdates`.

Every lifecycle stop, authorization downgrade, explicit service stop, timeout, and confirmed arrival must restore:

```swift
lm.stopUpdatingLocation()
lm.allowsBackgroundLocationUpdates = false
lm.pausesLocationUpdatesAutomatically = true
lm.desiredAccuracy = kCLLocationAccuracyHundredMeters
lm.distanceFilter = kCLDistanceFilterNone
```

- [ ] **Step 7: Run integration contracts and focused core suites GREEN**

Run `ReminderAppIntegrationContractTests`, `RepositoryConfigurationTests`, `LocationSamplePolicyTests`, and `DiagnosticsPolicyTests` from a fresh shared scratch path. Expected: zero failures.

- [ ] **Step 8: Review the app diff for a single routing boundary**

Run `rg` for every `handleRegionEnter`, `handleRegionInside`, `preflightParkingRegionEvent`, `preflightConfirmedParkingArrival`, and `activatePayFlowIfAlreadyInsideLot` occurrence. Confirm no location callback can bypass the gate and that existing UI-only user edits remain unchanged.

### Task 4: Documentation and physical-device acceptance updates

**Files:**
- Modify: `README.md`
- Modify: `docs/testing/arrival-notification-device-checklist.md`
- Modify: `docs/superpowers/specs/2026-07-10-arrival-notification-reliability-design.md`
- Keep: `docs/superpowers/specs/2026-07-13-highway-false-positive-arrival-design.md`

**Interfaces:**
- Consumes: implemented constants and verified behavior from Tasks 1–3.
- Produces: truthful product/setup documentation and explicit remaining device gates.

- [ ] **Step 1: Update README behavior and limitations**

State that 250 m regions are wake hints, a reminder requires at least three qualifying stationary observations spanning 20 seconds within 125 m of a seeded center, and this is point-centered approximation rather than polygon detection.

- [ ] **Step 2: Extend the device checklist**

Add rows for normal-speed highway pass, stop-and-go/traffic-light stop under 20 seconds, moving inside a lot, stationary confirmation at exactly/over 20 seconds, foreground already-parked recovery, background locked-device behavior, and aggregate diagnostic transitions.

- [ ] **Step 3: Add the historical supersession note**

Add a dated note to the 2026-07-10 design stating that physical-device evidence invalidated the direct-event-authority decision and linking to the 2026-07-13 specification. Do not rewrite the older evidence.

- [ ] **Step 4: Run documentation contract tests and diff checks**

Run `RepositoryConfigurationTests`, then `git diff --check` for all documentation files. Do not commit.

### Task 5: Full verification and workspace cleanup

**Files:**
- Verify all tracked Swift, project, plist, entitlement, privacy, scheme, source, test, and documentation files.
- Remove only scratch directories and temporary files created by this implementation.

**Interfaces:**
- Consumes: all prior tasks.
- Produces: a verified uncommitted canonical checkout with pre-existing user edits preserved and no implementation-created build/worktree debris.

- [ ] **Step 1: Run the complete SwiftPM suite from a fresh scratch path**

```bash
swift test --scratch-path /tmp/AggieParkPlace-arrival-full
```

Read the final suite/test count and zero-failure result directly from the output.

- [ ] **Step 2: Run static repository validation**

Parse all tracked Swift files, lint `project.pbxproj`, Info plist, entitlements, privacy manifest, and shared scheme, run `git diff --check`, and verify ignored build artifacts are absent from status.

- [ ] **Step 3: Run full Xcode validation when available**

Run app-hosted tests, Debug simulator build, Release generic-device compilation with signing disabled, analyze, bundle/privacy inspection, and signing configuration checks. If Xcode, Keychain, or the iPhone displays a user-only prompt, stop immediately and report exactly what must be approved.

- [ ] **Step 4: Audit the complete diff against the specification**

Confirm every threshold, reset/cancel path, diagnostic privacy rule, document update, and direct-routing removal. Confirm no pre-existing dirty file was overwritten outside the intended overlapping lines.

- [ ] **Step 5: Clean implementation-created artifacts**

Remove `/tmp/AggieParkPlace-arrival-*` scratch paths and any temporary worktree or DerivedData path created by this run. Do not run `git clean`, discard user changes, or remove the approved spec/plan/source/test/documentation deliverables.

- [ ] **Step 6: Report the exact verification boundary**

Separate automated/static/Xcode results from the physical-iPhone highway and real-lot acceptance matrix. Do not call physical notification behavior passed unless it was visibly observed on the signed device.
