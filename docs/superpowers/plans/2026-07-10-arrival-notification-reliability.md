# Arrival Notification Reliability Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make an installed iPhone reliably register all seeded UC Davis parking coverage, recover monitoring during a background location launch, reject stale fixes, and accurately diagnose whether an arrival notification can be shown.

**Architecture:** Extract deterministic, platform-neutral policies into `Sources/AggieParkPlaceCore` and run the same tests through Swift Package Manager and an app-hosted XCTest target. Keep Core Location, User Notifications, SwiftUI, and `UserDefaults` adapters in the app target. Replace opportunistic geofence selection with 16 persistent 250 m coverage regions, one sentinel, and at most three dynamic regions.

**Tech Stack:** Swift 5 language mode, Swift Package Manager, XCTest, SwiftUI, Core Location, MapKit, User Notifications, Xcode project format object version 56.

## Global Constraints

- Preserve iOS 15 as the minimum deployment target.
- Never exceed 20 monitored regions: 1 sentinel + 16 persistent coverage + at most 3 dynamic.
- Use a desired lot radius of exactly 250 m, clamped only when the device reports a smaller positive maximum.
- Preserve the user's existing uncommitted responsive `ContentView` edit in `AggieParkPlaceApp.swift:557-691`.
- After user consent, execute in a clean isolated worktree from the current HEAD; never stage from the original dirty checkout and never copy the user's responsive-layout diff into task commits.
- Before completion, create a disposable integration-QA overlay of the finished task branch plus the user's responsive-layout diff, resolve it without committing the user diff, and run the same verification there. This proves both change sets coexist while leaving the original checkout untouched.
- Before every commit, run `git diff --cached --check` and inspect `git diff --cached`; reject the staged set if it includes any pre-existing responsive-layout hunk.
- Keep Firebase optional; arrival reminders must compile and work without Firebase packages or `GoogleService-Info.plist`.
- Do not replace `CLCircularRegion` with an iOS-17-only API.
- Use test-first red/green cycles for every production behavior.
- Keep `objectVersion = 56` and `compatibilityVersion = "Xcode 14.0"` in the project file.
- After every incremental Xcode membership edit, run `plutil -lint AggieParkPlace.xcodeproj/project.pbxproj` and `xmllint --noout AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme` before committing.

---

### Task 1: Establish a runnable shared-core test harness

**Files:**
- Create: `Package.swift`
- Create: `Sources/AggieParkPlaceCore/ParkingModels.swift`
- Create: `Tests/AggieParkPlaceCoreTests/ParkingModelsTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme`

**Interfaces:**
- Produces: `GeoPoint(latitude:longitude:)`, `ParkingSite(id:name:coordinate:)`, and a test directory usable by SwiftPM and the app-hosted XCTest target.
- Consumes: Foundation only.

- [ ] **Step 1: Create the package manifest and write the first failing model test**

```swift
// Package.swift
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AggieParkPlaceCore",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [
        .library(name: "AggieParkPlaceCore", targets: ["AggieParkPlaceCore"])
    ],
    targets: [
        .target(
            name: "AggieParkPlaceCore",
            path: "Sources/AggieParkPlaceCore"
        ),
        .testTarget(
            name: "AggieParkPlaceCoreTests",
            dependencies: ["AggieParkPlaceCore"],
            path: "Tests/AggieParkPlaceCoreTests"
        )
    ]
)
```

```swift
// Tests/AggieParkPlaceCoreTests/ParkingModelsTests.swift
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class ParkingModelsTests: XCTestCase {
    func testParkingSiteRetainsStableIdentityAndCoordinate() {
        let site = ParkingSite(
            id: "p-20",
            name: "P 20",
            coordinate: GeoPoint(latitude: 38.542929, longitude: -121.753777)
        )

        XCTAssertEqual(site.id, "p-20")
        XCTAssertEqual(site.name, "P 20")
        XCTAssertEqual(site.coordinate.latitude, 38.542929, accuracy: 0.000_001)
        XCTAssertEqual(site.coordinate.longitude, -121.753777, accuracy: 0.000_001)
    }
}
```

- [ ] **Step 2: Run the focused test and verify RED**

Run: `swift test --filter ParkingModelsTests`

Expected: compilation fails because `ParkingSite` and `GeoPoint` do not exist. This proves the test target is loading.

- [ ] **Step 3: Add the minimal model implementation**

```swift
// Sources/AggieParkPlaceCore/ParkingModels.swift
import Foundation

struct GeoPoint: Codable, Equatable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    var isValid: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}

struct ParkingSite: Codable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let coordinate: GeoPoint
}
```

- [ ] **Step 4: Run the focused test and verify GREEN**

Run: `swift test --filter ParkingModelsTests`

Expected: 1 test passes, 0 failures.

- [ ] **Step 5: Wire the initial app-hosted test harness**

Keep project object version 56. Add `ParkingModels.swift` to the app Sources phase. Create the `AggieParkPlaceTests` app-hosted XCTest target, its ordinary group/build phases/configurations, a `PBXContainerItemProxy` and `PBXTargetDependency` to the app, and add `ParkingModelsTests.swift` only to the test Sources phase. Set `TEST_HOST`, `BUNDLE_LOADER`, iOS 15, Swift 5, and generated Info.plist settings. Add the test target to the shared scheme as parallelizable. `plutil -lint` the project and `xmllint --noout` the scheme; full XCTest execution remains gated on Xcode availability.

- [ ] **Step 6: Commit the harness**

```bash
git add Package.swift Sources/AggieParkPlaceCore/ParkingModels.swift Tests/AggieParkPlaceCoreTests/ParkingModelsTests.swift AggieParkPlace.xcodeproj/project.pbxproj AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme
git commit -m "test: add parking core harness"
```

### Task 2: Guarantee deterministic coverage for all seeded lots

**Files:**
- Create: `Sources/AggieParkPlaceCore/ParkingCoveragePlanner.swift`
- Create: `Sources/AggieParkPlaceCore/UCDavisParkingCatalog.swift`
- Create: `Tests/AggieParkPlaceCoreTests/ParkingCoveragePlannerTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `AggieParkPlaceApp.swift:25-106`

**Interfaces:**
- Consumes: `[ParkingSite]`, radius in meters, and region budget.
- Produces: `ParkingCoveragePlan(anchors:uncovered:)` and `UCDavisParkingCatalog.sites` containing exactly the current 42 seeded coordinates.

- [ ] **Step 1: Write failing coverage and determinism tests**

```swift
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class ParkingCoveragePlannerTests: XCTestCase {
    func testCurrentCatalogFitsSixteenPersistentRegionsAt250Meters() {
        let plan = ParkingCoveragePlanner.plan(
            sites: UCDavisParkingCatalog.sites,
            radiusMeters: 250,
            budget: 16
        )

        XCTAssertEqual(UCDavisParkingCatalog.sites.count, 42)
        XCTAssertEqual(Set(UCDavisParkingCatalog.sites.map(\.id)).count, 42)
        XCTAssertTrue(UCDavisParkingCatalog.sites.allSatisfy { $0.id.hasPrefix("parking.v2.") })
        XCTAssertLessThanOrEqual(plan.anchors.count, 16)
        XCTAssertTrue(plan.uncovered.isEmpty, "Uncovered: \(plan.uncovered.map(\.name))")
    }

    func testPlannerIsIndependentOfInputOrder() {
        let forward = ParkingCoveragePlanner.plan(
            sites: UCDavisParkingCatalog.sites,
            radiusMeters: 250,
            budget: 16
        )
        let reverse = ParkingCoveragePlanner.plan(
            sites: UCDavisParkingCatalog.sites.reversed(),
            radiusMeters: 250,
            budget: 16
        )

        XCTAssertEqual(forward.anchors.map(\.id), reverse.anchors.map(\.id))
        XCTAssertEqual(forward.uncovered.map(\.id), reverse.uncovered.map(\.id))
    }

    func testInsufficientBudgetReturnsNamedUncoveredSites() {
        let plan = ParkingCoveragePlanner.plan(
            sites: UCDavisParkingCatalog.sites,
            radiusMeters: 100,
            budget: 1
        )

        XCTAssertEqual(plan.anchors.count, 1)
        XCTAssertFalse(plan.uncovered.isEmpty)
        XCTAssertTrue(plan.uncovered.allSatisfy { !$0.name.isEmpty })
        XCTAssertEqual(
            plan.status,
            .degraded(uncoveredSiteNames: plan.uncovered.map(\.name))
        )
    }
}
```

- [ ] **Step 2: Run the focused test and verify RED**

Run: `swift test --filter ParkingCoveragePlannerTests`

Expected: compilation fails because the planner and catalog do not exist.

- [ ] **Step 3: Implement the deterministic planner**

```swift
// Sources/AggieParkPlaceCore/ParkingCoveragePlanner.swift
import Foundation

struct ParkingCoveragePlan: Equatable, Sendable {
    let anchors: [ParkingSite]
    let uncovered: [ParkingSite]

    var status: ParkingCoverageStatus {
        uncovered.isEmpty
            ? .complete
            : .degraded(uncoveredSiteNames: uncovered.map(\.name))
    }
}

enum ParkingCoverageStatus: Equatable, Sendable {
    case complete
    case degraded(uncoveredSiteNames: [String])
}

enum ParkingCoveragePlanner {
    static func plan<S: Sequence>(
        sites input: S,
        radiusMeters: Double,
        budget: Int
    ) -> ParkingCoveragePlan where S.Element == ParkingSite {
        let sites = Array(Set(input)).sorted(by: stableOrder)
        guard radiusMeters > 0, budget > 0 else {
            return ParkingCoveragePlan(anchors: [], uncovered: sites)
        }

        var uncovered = Set(sites)
        var anchors: [ParkingSite] = []

        while !uncovered.isEmpty && anchors.count < budget {
            let remainingCandidates = sites.filter { !anchors.contains($0) }
            guard let winner = remainingCandidates
                .map({ candidate in
                    (
                        candidate,
                        uncovered.filter {
                            distanceMeters(from: candidate.coordinate, to: $0.coordinate) <= radiusMeters
                        }.count
                    )
                })
                .sorted(by: {
                    if $0.1 != $1.1 { return $0.1 > $1.1 }
                    return stableOrder($0.0, $1.0)
                })
                .first?.0 else { break }

            anchors.append(winner)
            uncovered = Set(uncovered.filter {
                distanceMeters(from: winner.coordinate, to: $0.coordinate) > radiusMeters
            })
        }

        return ParkingCoveragePlan(
            anchors: anchors,
            uncovered: uncovered.sorted(by: stableOrder)
        )
    }

    static func distanceMeters(from lhs: GeoPoint, to rhs: GeoPoint) -> Double {
        let earthRadius = 6_371_000.0
        let degreesToRadians = Double.pi / 180
        let lat1 = lhs.latitude * degreesToRadians
        let lat2 = rhs.latitude * degreesToRadians
        let deltaLatitude = (rhs.latitude - lhs.latitude) * degreesToRadians
        let deltaLongitude = (rhs.longitude - lhs.longitude) * degreesToRadians
        let a = sin(deltaLatitude / 2) * sin(deltaLatitude / 2)
            + cos(lat1) * cos(lat2)
            * sin(deltaLongitude / 2) * sin(deltaLongitude / 2)
        return earthRadius * 2 * atan2(sqrt(a), sqrt(1 - a))
    }

    private static func stableOrder(_ lhs: ParkingSite, _ rhs: ParkingSite) -> Bool {
        if lhs.id != rhs.id { return lhs.id < rhs.id }
        if lhs.coordinate.latitude != rhs.coordinate.latitude {
            return lhs.coordinate.latitude < rhs.coordinate.latitude
        }
        return lhs.coordinate.longitude < rhs.coordinate.longitude
    }
}
```

- [ ] **Step 4: Move the authoritative 42-site catalog into the shared core**

Create `UCDavisParkingCatalog.sites` as a literal `[ParkingSite]` using every name and coordinate currently present in `AggieParkPlaceApp.swift:57-105`. Generate each stable ID from the existing 4-decimal coordinate key using signed integers so identifiers do not change with the device locale:

```swift
// Sources/AggieParkPlaceCore/UCDavisParkingCatalog.swift
import Foundation

enum UCDavisParkingCatalog {
    static let sites: [ParkingSite] = [
        site("Gateway Parking Structure (Visitor/C)", 38.533257, -121.748928),
        site("Pavilion Parking Structure (Visitor/C)", 38.53969, -121.758182),
        site("Quad Parking Structure (Visitor/C)", 38.544416, -121.749561),
        site("VP 1A (Visitor/C)", 38.533821, -121.747024),
        site("VP 1B (Visitor/C)", 38.532567, -121.74903),
        site("VP 2 (Visitor/C)", 38.531721, -121.749738),
        site("VP 5 (Visitor/C)", 38.538759, -121.745137),
        site("VP 25 (Visitor/C)", 38.54304, -121.757572),
        site("VP 30 (Visitor/C)", 38.539726, -121.763139),
        site("VP 35 (Visitor/C)", 38.543254, -121.761509),
        site("VP 40 (Visitor/C)", 38.538669, -121.758319),
        site("VP 47 (Visitor/C)", 38.534836, -121.756465),
        site("VP 48 (Visitor/C)", 38.53679, -121.759114),
        site("VP 49 (Visitor/C)", 38.533746, -121.759511),
        site("VP 50 (Visitor/C)", 38.532033, -121.762806),
        site("VP 51 (Visitor/C)", 38.531833, -121.765454),
        site("VP 53 (Visitor/C)", 38.534336, -121.766406),
        site("VP 54 (Visitor/C)", 38.53101, -121.76181),
        site("VP 55 (Visitor/C)", 38.531066, -121.762612),
        site("VP 56 (Visitor/C)", 38.535146, -121.762888),
        site("VP 57 (Visitor/C)", 38.533406, -121.767661),
        site("VP PCL (Visitor/C)", 38.531836, -121.759548),
        site("VP 80 (Visitor/C)", 38.539447, -121.732007),
        site("VP 81 (Visitor/C)", 38.537987, -121.732794),
        site("VP 82 (Visitor/C)", 38.538914, -121.733681),
        site("VP 83 (Visitor/C)", 38.53919, -121.735242),
        site("P 3 (A Permit)", 38.53672, -121.750159),
        site("P 4 (A Permit)", 38.536137, -121.746991),
        site("P 5A (A Permit)", 38.538851, -121.74583),
        site("P 6 (A Permit)", 38.538644, -121.748809),
        site("P 10 (A Permit)", 38.540532, -121.745383),
        site("P 14 (A Permit)", 38.543881, -121.75136),
        site("P 15 (A Permit)", 38.544290960046, -121.75283975484),
        site("P 20 (A Permit)", 38.542929, -121.753777),
        site("P 21 (A Permit)", 38.544473, -121.754748),
        site("P 26 (A Permit)", 38.541195, -121.755504),
        site("P 27 (A Permit)", 38.541563, -121.754484),
        site("P 41 (A Permit)", 38.538633, -121.757204),
        site("P 44 (A Permit)", 38.535815, -121.754925),
        site("P 46 (A Permit)", 38.53472, -121.75333),
        site("P 52 (A Permit)", 38.533319, -121.765773),
        site("P 56A (A Permit)", 38.535141, -121.763733)
    ]

    private static func site(_ name: String, _ latitude: Double, _ longitude: Double) -> ParkingSite {
        let latitudeE4 = Int((latitude * 10_000).rounded())
        let longitudeE4 = Int((longitude * 10_000).rounded())
        return ParkingSite(
            id: "parking.v2.\(latitudeE4).\(longitudeE4)",
            name: name,
            coordinate: GeoPoint(latitude: latitude, longitude: longitude)
        )
    }
}
```

Replace the private seeded array in `AggieParkPlaceApp.swift` with a Core Location mapping from this catalog; no second list remains.

Add both new core sources to the app Sources phase and `ParkingCoveragePlannerTests.swift` only to the existing test Sources phase before committing the app integration.

- [ ] **Step 5: Run coverage tests and verify GREEN**

Run: `swift test --filter ParkingCoveragePlannerTests`

Expected: 3 tests pass, 0 failures; the catalog test reports 42 sites and no uncovered sites.

- [ ] **Step 6: Commit the coverage core**

```bash
git add Sources/AggieParkPlaceCore/ParkingCoveragePlanner.swift Sources/AggieParkPlaceCore/UCDavisParkingCatalog.swift Tests/AggieParkPlaceCoreTests/ParkingCoveragePlannerTests.swift AggieParkPlace.xcodeproj/project.pbxproj
git add AggieParkPlaceApp.swift
git commit -m "fix: guarantee seeded parking coverage"
```

### Task 3: Reject stale and inaccurate Core Location fixes

**Files:**
- Create: `Sources/AggieParkPlaceCore/LocationSamplePolicy.swift`
- Create: `Tests/AggieParkPlaceCoreTests/LocationSamplePolicyTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `AggieParkPlaceApp.swift:1668-1705`

**Interfaces:**
- Consumes: `LocationSample` and an injected current date.
- Produces: `LocationSampleRejection?`; `nil` means the sample is eligible.

- [ ] **Step 1: Write failing sample-policy tests**

```swift
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class LocationSamplePolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)
    private let policy = LocationSamplePolicy(maxAge: 30, maxHorizontalAccuracy: 100)

    func testAcceptsFreshAccurateValidSample() {
        XCTAssertNil(policy.rejection(
            for: LocationSample(
                coordinate: GeoPoint(latitude: 38.539, longitude: -121.75),
                timestamp: now.addingTimeInterval(-5),
                horizontalAccuracy: 20
            ),
            now: now
        ))
    }

    func testRejectsStaleFutureInaccurateAndInvalidSamples() {
        XCTAssertEqual(rejection(age: -31, accuracy: 20), .stale)
        XCTAssertEqual(rejection(age: 2, accuracy: 20), .futureDated)
        XCTAssertEqual(rejection(age: -5, accuracy: 0), .invalidAccuracy)
        XCTAssertEqual(rejection(age: -5, accuracy: 101), .inaccurate)

        let invalid = LocationSample(
            coordinate: GeoPoint(latitude: 91, longitude: -121.75),
            timestamp: now,
            horizontalAccuracy: 20
        )
        XCTAssertEqual(policy.rejection(for: invalid, now: now), .invalidCoordinate)
    }

    func testPreviouslyAcceptedSampleExpiresBeforeReuse() {
        var cache = FreshLocationCache()
        let sample = LocationSample(
            coordinate: GeoPoint(latitude: 38.539, longitude: -121.75),
            timestamp: now,
            horizontalAccuracy: 20
        )
        XCTAssertNil(cache.accept(sample, now: now, policy: policy))
        XCTAssertEqual(cache.coordinate(at: now.addingTimeInterval(30), policy: policy), sample.coordinate)
        XCTAssertNil(cache.coordinate(at: now.addingTimeInterval(31), policy: policy))
    }

    private func rejection(age: TimeInterval, accuracy: Double) -> LocationSampleRejection? {
        policy.rejection(
            for: LocationSample(
                coordinate: GeoPoint(latitude: 38.539, longitude: -121.75),
                timestamp: now.addingTimeInterval(age),
                horizontalAccuracy: accuracy
            ),
            now: now
        )
    }
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter LocationSamplePolicyTests`

Expected: compilation fails because the sample policy types do not exist.

- [ ] **Step 3: Implement the policy**

```swift
// Sources/AggieParkPlaceCore/LocationSamplePolicy.swift
import Foundation

struct LocationSample: Equatable, Sendable {
    let coordinate: GeoPoint
    let timestamp: Date
    let horizontalAccuracy: Double
}

enum LocationSampleRejection: String, Equatable, Sendable {
    case stale
    case futureDated
    case invalidAccuracy
    case inaccurate
    case invalidCoordinate
}

struct LocationSamplePolicy: Equatable, Sendable {
    let maxAge: TimeInterval
    let maxHorizontalAccuracy: Double

    func rejection(for sample: LocationSample, now: Date) -> LocationSampleRejection? {
        guard sample.coordinate.isValid else { return .invalidCoordinate }
        guard sample.horizontalAccuracy > 0 else { return .invalidAccuracy }
        guard sample.horizontalAccuracy <= maxHorizontalAccuracy else { return .inaccurate }
        let age = now.timeIntervalSince(sample.timestamp)
        guard age >= 0 else { return .futureDated }
        guard age <= maxAge else { return .stale }
        return nil
    }
}

struct FreshLocationCache: Equatable, Sendable {
    private(set) var latest: LocationSample?

    mutating func accept(
        _ sample: LocationSample,
        now: Date,
        policy: LocationSamplePolicy
    ) -> LocationSampleRejection? {
        if let rejection = policy.rejection(for: sample, now: now) {
            return rejection
        }
        latest = sample
        return nil
    }

    func coordinate(at date: Date, policy: LocationSamplePolicy) -> GeoPoint? {
        guard let latest,
              policy.rejection(for: latest, now: date) == nil else { return nil }
        return latest.coordinate
    }
}
```

- [ ] **Step 4: Run and verify GREEN**

Run: `swift test --filter LocationSamplePolicyTests`

Expected: 3 tests pass, 0 failures.

- [ ] **Step 5: Integrate the policy at the source of location state**

In `GeoManager.locationManager(_:didUpdateLocations:)`, create a `LocationSample` from the newest `CLLocation` and pass it through `FreshLocationCache.accept`. If rejected, persist the reason and return before assigning the UI-only `lastKnownLocation`, refreshing regions, or checking lot containment. Direct `didEnterRegion` callbacks remain authoritative.

Use exactly:

```swift
let sample = LocationSample(
    coordinate: GeoPoint(
        latitude: newest.coordinate.latitude,
        longitude: newest.coordinate.longitude
    ),
    timestamp: newest.timestamp,
    horizontalAccuracy: newest.horizontalAccuracy
)
if let rejection = freshLocationCache.accept(sample, now: Date(), policy: locationSamplePolicy) {
    diagnostics.recordRejectedLocation(rejection, sample: sample)
    return
}
```

Expose a read-only freshness gate for enforcement proximity without leaking `CLLocation` into the shared core:

```swift
func freshCoordinate(at date: Date) -> GeoPoint? {
    freshLocationCache.coordinate(at: date, policy: locationSamplePolicy)
}
```

Every manual containment check, anchor selection, refresh, and asynchronous search-result apply obtains its coordinate through `freshCoordinate(at:)`; no decision path reads `lastKnownLocation` directly. This re-evaluates age at the moment of use, so a location that was valid when received cannot remain “fresh” indefinitely.

Add `LocationSamplePolicy.swift` to the app Sources phase and its test only to the test Sources phase before committing.

- [ ] **Step 6: Run the full core suite and commit**

Run: `swift test`

Expected: all tests pass.

```bash
git add Sources/AggieParkPlaceCore/LocationSamplePolicy.swift Tests/AggieParkPlaceCoreTests/LocationSamplePolicyTests.swift AggieParkPlace.xcodeproj/project.pbxproj
git add AggieParkPlaceApp.swift
git commit -m "fix: reject stale parking location fixes"
```

### Task 4: Reconcile persisted regions and plan lifecycle actions

**Files:**
- Create: `Sources/AggieParkPlaceCore/RegionReconciler.swift`
- Create: `Sources/AggieParkPlaceCore/LocationLifecyclePlanner.swift`
- Create: `Tests/AggieParkPlaceCoreTests/RegionReconcilerTests.swift`
- Create: `Tests/AggieParkPlaceCoreTests/LocationLifecyclePlannerTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `AggieParkPlaceApp.swift:1155-1307, 1577-1661, 1827-2018`

**Interfaces:**
- Produces: deterministic `RegionReconciliation(stops:starts:)` and `LocationLifecyclePlan`.
- Consumes: platform-neutral snapshots; the app adapter performs Core Location calls on the main thread.

- [ ] **Step 1: Write failing reconciliation tests**

```swift
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class RegionReconcilerTests: XCTestCase {
    private let point = GeoPoint(latitude: 38.539, longitude: -121.75)

    func testReplacesLegacyAndMismatchedRegions() {
        let desired = RegionDescriptor(
            id: "parking.v2.a",
            center: point,
            radius: 250,
            notifyOnEntry: true,
            notifyOnExit: true,
            role: .persistentLot
        )
        let existing = [
            RegionDescriptor(id: "38.539,-121.75", center: point, radius: 175, notifyOnEntry: true, notifyOnExit: true, role: .dynamicLot),
            RegionDescriptor(id: "parking.v2.a", center: point, radius: 175, notifyOnEntry: true, notifyOnExit: true, role: .persistentLot)
        ]

        let result = RegionReconciler.reconcile(existing: existing, desired: [desired])

        XCTAssertEqual(Set(result.stops), Set(["38.539,-121.75", "parking.v2.a"]))
        XCTAssertEqual(result.starts, [desired])
    }

    func testKeepsExactRegion() {
        let desired = RegionDescriptor(
            id: "parking.v2.a",
            center: point,
            radius: 250,
            notifyOnEntry: true,
            notifyOnExit: true,
            role: .persistentLot
        )
        let result = RegionReconciler.reconcile(existing: [desired], desired: [desired])
        XCTAssertTrue(result.stops.isEmpty)
        XCTAssertTrue(result.starts.isEmpty)
    }

    func testDesiredSetCapsOneSentinelSixteenPersistentAndThreeDynamic() {
        let sentinel = descriptor(id: "campus.sentinel", role: .sentinel)
        let persistent = (0..<16).map {
            descriptor(id: "parking.v2.\($0)", role: .persistentLot)
        }
        let dynamic = (0..<10).map {
            descriptor(id: "parking.dynamic.\($0)", role: .dynamicLot)
        }

        let result = DesiredRegionSetBuilder.build(
            sentinel: sentinel,
            persistent: persistent,
            dynamic: dynamic,
            limit: 20
        )

        XCTAssertEqual(result.count, 20)
        XCTAssertEqual(result.filter { $0.role == .sentinel }.count, 1)
        XCTAssertEqual(result.filter { $0.role == .persistentLot }.count, 16)
        XCTAssertEqual(result.filter { $0.role == .dynamicLot }.count, 3)

        let sparse = DesiredRegionSetBuilder.build(
            sentinel: sentinel,
            persistent: Array(persistent.prefix(4)),
            dynamic: dynamic,
            limit: 20
        )
        XCTAssertEqual(sparse.count, 8)
        XCTAssertEqual(sparse.filter { $0.role == .dynamicLot }.count, 3)
    }

    private func descriptor(id: String, role: RegionRole) -> RegionDescriptor {
        RegionDescriptor(
            id: id,
            center: point,
            radius: role == .sentinel ? 1_000 : 250,
            notifyOnEntry: true,
            notifyOnExit: true,
            role: role
        )
    }
}
```

- [ ] **Step 2: Write failing background lifecycle tests**

```swift
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class LocationLifecyclePlannerTests: XCTestCase {
    func testBackgroundLocationLaunchRestartsAndReconcilesWithoutPrompting() {
        let plan = LocationLifecyclePlanner.plan(
            context: .backgroundLocation,
            authorization: .always,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )

        XCTAssertFalse(plan.requestWhenInUse)
        XCTAssertFalse(plan.requestAlwaysUpgrade)
        XCTAssertTrue(plan.startSignificantChanges)
        XCTAssertTrue(plan.reconcilePersistentRegions)
        XCTAssertTrue(plan.requestRegionStates)
        XCTAssertFalse(plan.startForegroundFixBurst)
    }

    func testRestrictedStopsServicesWithoutSettingsPromise() {
        let plan = LocationLifecyclePlanner.plan(
            context: .foreground,
            authorization: .restricted,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )
        XCTAssertTrue(plan.stopAllServices)
        XCTAssertFalse(plan.offerSettingsRepair)
    }

    func testFarAwayInvalidationRejectsOutstandingDynamicSearch() {
        var gate = DynamicSearchGate()
        let staleGeneration = gate.beginSearch()
        gate.invalidate()
        XCTAssertFalse(gate.accepts(staleGeneration))

        let currentGeneration = gate.beginSearch()
        XCTAssertTrue(gate.accepts(currentGeneration))
    }

    func testBackgroundExecutorPerformsRecoveryWithoutPermissionActions() {
        let plan = LocationLifecyclePlanner.plan(
            context: .backgroundLocation,
            authorization: .always,
            regionMonitoringAvailable: true,
            significantChangesAvailable: true
        )
        let spy = LocationLifecycleActionSpy()
        LocationLifecycleExecutor.execute(plan, using: spy)
        XCTAssertEqual(
            spy.actions,
            [.startSignificantChanges, .reconcilePersistentRegions, .requestRegionStates]
        )
        XCTAssertFalse(spy.actions.contains(.requestWhenInUse))
        XCTAssertFalse(spy.actions.contains(.requestAlwaysUpgrade))
    }
}

private final class LocationLifecycleActionSpy: LocationLifecycleActionApplying {
    private(set) var actions: [LocationLifecycleAction] = []
    func apply(_ action: LocationLifecycleAction) { actions.append(action) }
}
```

- [ ] **Step 3: Run both focused suites and verify RED**

Run: `swift test --filter 'RegionReconcilerTests|LocationLifecyclePlannerTests'`

Expected: compilation fails because the reconciliation and lifecycle types do not exist.

- [ ] **Step 4: Implement region descriptors and reconciliation**

```swift
// Sources/AggieParkPlaceCore/RegionReconciler.swift
import Foundation

enum RegionRole: String, Codable, Equatable, Sendable {
    case sentinel
    case persistentLot
    case dynamicLot
}

struct RegionDescriptor: Codable, Equatable, Hashable, Sendable {
    let id: String
    let center: GeoPoint
    let radius: Double
    let notifyOnEntry: Bool
    let notifyOnExit: Bool
    let role: RegionRole
}

struct RegionReconciliation: Equatable, Sendable {
    let stops: [String]
    let starts: [RegionDescriptor]
}

enum RegionReconciler {
    static func reconcile(
        existing: [RegionDescriptor],
        desired: [RegionDescriptor]
    ) -> RegionReconciliation {
        let desiredByID = Dictionary(uniqueKeysWithValues: desired.map { ($0.id, $0) })
        let existingByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        let stops = existing.compactMap { current -> String? in
            guard let wanted = desiredByID[current.id], wanted == current else { return current.id }
            return nil
        }.sorted()
        let starts = desired.filter { wanted in
            existingByID[wanted.id] != wanted
        }.sorted { $0.id < $1.id }
        return RegionReconciliation(stops: stops, starts: starts)
    }
}

enum DesiredRegionSetBuilder {
    static func build(
        sentinel: RegionDescriptor,
        persistent: [RegionDescriptor],
        dynamic: [RegionDescriptor],
        maximumPersistent: Int = 16,
        maximumDynamic: Int = 3,
        limit: Int = 20
    ) -> [RegionDescriptor] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var result: [RegionDescriptor] = []
        let ordered = [sentinel]
            + Array(persistent.sorted(by: { $0.id < $1.id }).prefix(max(0, maximumPersistent)))
            + Array(dynamic.sorted(by: { $0.id < $1.id }).prefix(max(0, maximumDynamic)))
        for descriptor in ordered {
            guard result.count < limit,
                  seen.insert(descriptor.id).inserted else { continue }
            result.append(descriptor)
        }
        return result
    }
}
```

- [ ] **Step 5: Implement lifecycle planning**

```swift
// Sources/AggieParkPlaceCore/LocationLifecyclePlanner.swift
import Foundation

enum LocationLaunchContext: Equatable, Sendable { case foreground, backgroundLocation }
enum LocationAuthorization: Equatable, Sendable { case notDetermined, whenInUse, always, denied, restricted }

struct LocationLifecyclePlan: Equatable, Sendable {
    var requestWhenInUse = false
    var requestAlwaysUpgrade = false
    var startSignificantChanges = false
    var reconcilePersistentRegions = false
    var requestRegionStates = false
    var startForegroundFixBurst = false
    var stopAllServices = false
    var offerSettingsRepair = false
}

struct DynamicSearchGate: Equatable, Sendable {
    private(set) var generation = 0

    mutating func beginSearch() -> Int {
        generation += 1
        return generation
    }

    mutating func invalidate() {
        generation += 1
    }

    func accepts(_ candidateGeneration: Int) -> Bool {
        candidateGeneration == generation
    }
}

enum LocationLifecycleAction: Equatable, Sendable {
    case requestWhenInUse
    case requestAlwaysUpgrade
    case startSignificantChanges
    case reconcilePersistentRegions
    case requestRegionStates
    case startForegroundFixBurst
    case stopAllServices
    case offerSettingsRepair
}

protocol LocationLifecycleActionApplying: AnyObject {
    func apply(_ action: LocationLifecycleAction)
}

enum LocationLifecycleExecutor {
    static func execute(
        _ plan: LocationLifecyclePlan,
        using target: LocationLifecycleActionApplying
    ) {
        if plan.stopAllServices {
            target.apply(.stopAllServices)
            if plan.offerSettingsRepair { target.apply(.offerSettingsRepair) }
            return
        }
        if plan.requestWhenInUse { target.apply(.requestWhenInUse) }
        if plan.requestAlwaysUpgrade { target.apply(.requestAlwaysUpgrade) }
        if plan.startSignificantChanges { target.apply(.startSignificantChanges) }
        if plan.reconcilePersistentRegions { target.apply(.reconcilePersistentRegions) }
        if plan.requestRegionStates { target.apply(.requestRegionStates) }
        if plan.startForegroundFixBurst { target.apply(.startForegroundFixBurst) }
        if plan.offerSettingsRepair { target.apply(.offerSettingsRepair) }
    }
}

enum LocationLifecyclePlanner {
    static func plan(
        context: LocationLaunchContext,
        authorization: LocationAuthorization,
        regionMonitoringAvailable: Bool,
        significantChangesAvailable: Bool
    ) -> LocationLifecyclePlan {
        switch authorization {
        case .notDetermined:
            return LocationLifecyclePlan(
                requestWhenInUse: context == .foreground,
                stopAllServices: context == .backgroundLocation
            )
        case .whenInUse:
            return LocationLifecyclePlan(
                requestAlwaysUpgrade: context == .foreground,
                reconcilePersistentRegions: regionMonitoringAvailable,
                requestRegionStates: regionMonitoringAvailable,
                startForegroundFixBurst: context == .foreground
            )
        case .always:
            return LocationLifecyclePlan(
                startSignificantChanges: significantChangesAvailable,
                reconcilePersistentRegions: regionMonitoringAvailable,
                requestRegionStates: regionMonitoringAvailable,
                startForegroundFixBurst: context == .foreground
            )
        case .denied:
            return LocationLifecyclePlan(stopAllServices: true, offerSettingsRepair: true)
        case .restricted:
            return LocationLifecyclePlan(stopAllServices: true, offerSettingsRepair: false)
        }
    }
}
```

- [ ] **Step 6: Run focused tests and verify GREEN**

Run: `swift test --filter 'RegionReconcilerTests|LocationLifecyclePlannerTests'`

Expected: 7 tests pass, 0 failures.

- [ ] **Step 7: Integrate the 20-region desired set**

In `GeoManager`:

1. Compute the effective lot radius.
2. Run `ParkingCoveragePlanner.plan(... budget: 16)`.
3. Map anchors to `RegionDescriptor(role: .persistentLot)`.
4. Add the sentinel descriptor.
5. Add only the nearest dynamic candidates that are not already covered, capped at three even when the persistent planner uses fewer than 16 slots; never backfill unused persistent capacity with extra dynamic regions.
6. Reconcile that complete set against `lm.monitoredRegions` on the main thread.
7. When far away, remove only `.dynamicLot` regions; persistent regions and sentinel remain.
8. Use `DynamicSearchGate.beginSearch()` before creating each `MKLocalSearch` request and carry that generation through every queue hop. Check it once on completion and again immediately before the main-thread reconciliation/start-monitoring apply. When moving far away, call `invalidate()` before removing dynamic regions so an outstanding completion cannot re-arm them between check and apply.
9. On every authorization state other than `.authorizedAlways`, call `stopPrecisionMode()` before applying the lifecycle plan so continuous updates, the work item, and `allowsBackgroundLocationUpdates` are reset together.

Apply reconciliation in stop-then-start order. Stop every obsolete or mismatched region first, then register the capped desired set, so migration never transiently adds beyond the 20-region budget.

When `ParkingCoveragePlan.status` is `.degraded`, replace the normal monitoring status with visible text such as “Coverage degraded: N seeded lots are outside the current region budget,” include the uncovered names in the expandable diagnostics, and never show the normal “Monitoring all lots” copy. `.complete` restores the normal status. The insufficient-budget unit test locks the status decision.

Request state after registration so a fresh install opened while already parked does not wait for another boundary crossing:

```swift
func locationManager(
    _ manager: CLLocationManager,
    didStartMonitoringFor region: CLRegion
) {
    diagnostics.recordRegionStarted(id: region.identifier)
    manager.requestState(for: region)
}
```

Replace the AppDelegate background block with:

```swift
if launchOptions?[.location] != nil {
    GeoManager.shared.resumeForBackgroundLocationLaunch()
}
```

Implement `resumeForBackgroundLocationLaunch()` by executing the `LocationLifecyclePlan` through `LocationLifecycleExecutor`, with a thin `GeoManager` action adapter that maps each enum action to the corresponding `CLLocationManager` call. It must never request authorization in the background path; the spy test locks the exact recovery sequence.

Add both lifecycle/reconciliation sources to the app Sources phase and both tests only to the test Sources phase before committing.

- [ ] **Step 8: Run the core suite and commit**

Run: `swift test`

Expected: all core tests pass.

```bash
git add Sources/AggieParkPlaceCore/RegionReconciler.swift Sources/AggieParkPlaceCore/LocationLifecyclePlanner.swift Tests/AggieParkPlaceCoreTests/RegionReconcilerTests.swift Tests/AggieParkPlaceCoreTests/LocationLifecyclePlannerTests.swift AggieParkPlace.xcodeproj/project.pbxproj
git add AggieParkPlaceApp.swift
git commit -m "fix: restore persistent regions on background launch"
```

### Task 5: Classify real notification visibility and request Time Sensitive delivery

**Files:**
- Create: `Sources/AggieParkPlaceCore/NotificationDeliveryPolicy.swift`
- Create: `Tests/AggieParkPlaceCoreTests/NotificationDeliveryPolicyTests.swift`
- Create: `AggieParkPlace/NotificationDeliveryAdapter.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `AggieParkPlaceApp.swift:1056-1081, 1548-1575, 2022-2137`

**Interfaces:**
- Consumes: platform-neutral `NotificationSettingsSnapshot`.
- Produces: `NotificationDeliveryAssessment(canSchedule:canPresentVisibly:canInterruptImmediately:limitations:)`.

- [ ] **Step 1: Write failing delivery-policy tests**

```swift
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class NotificationDeliveryPolicyTests: XCTestCase {
    func testFullyEnabledSettingsAreReady() {
        let result = NotificationDeliveryPolicy.assess(.fullyEnabled)
        XCTAssertTrue(result.canSchedule)
        XCTAssertTrue(result.canPresentVisibly)
        XCTAssertTrue(result.canInterruptImmediately)
        XCTAssertTrue(result.limitations.isEmpty)
    }

    func testAuthorizedButHiddenDestinationsAreNotVisible() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.alert = .disabled
        settings.lockScreen = .disabled
        settings.notificationCenter = .disabled
        let result = NotificationDeliveryPolicy.assess(settings)
        XCTAssertTrue(result.canSchedule)
        XCTAssertFalse(result.canPresentVisibly)
        XCTAssertTrue(result.limitations.contains(.noVisibleDestination))
    }

    func testDeniedAuthorizationCannotScheduleOrPresent() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.authorization = .denied
        let result = NotificationDeliveryPolicy.assess(settings)
        XCTAssertFalse(result.canSchedule)
        XCTAssertFalse(result.canPresentVisibly)
        XCTAssertFalse(result.canInterruptImmediately)
        XCTAssertTrue(result.limitations.contains(.notAuthorized))
    }

    func testAlertDisabledButNotificationCenterEnabledIsVisibleNotInterruptive() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.alert = .disabled
        let result = NotificationDeliveryPolicy.assess(settings)
        XCTAssertTrue(result.canPresentVisibly)
        XCTAssertFalse(result.canInterruptImmediately)
        XCTAssertTrue(result.limitations.contains(.alertsDisabled))
    }

    func testScheduledSummaryAndDisabledTimeSensitiveAreReported() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.scheduledDelivery = .enabled
        settings.timeSensitive = .disabled
        let result = NotificationDeliveryPolicy.assess(settings)
        XCTAssertFalse(result.canInterruptImmediately)
        XCTAssertEqual(Set(result.limitations), Set([.scheduledSummary, .timeSensitiveDisabled]))
    }

    func testEnabledTimeSensitiveDeliveryBypassesScheduledSummary() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.scheduledDelivery = .enabled
        let result = NotificationDeliveryPolicy.assess(settings)
        XCTAssertTrue(result.canInterruptImmediately)
        XCTAssertFalse(result.limitations.contains(.scheduledSummary))
    }

    func testProvisionalAuthorizationIsNotClassifiedAsImmediate() {
        var settings = NotificationSettingsSnapshot.fullyEnabled
        settings.authorization = .provisional
        let result = NotificationDeliveryPolicy.assess(settings)
        XCTAssertTrue(result.canSchedule)
        XCTAssertFalse(result.canInterruptImmediately)
        XCTAssertTrue(result.limitations.contains(.provisionalDelivery))
    }
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter NotificationDeliveryPolicyTests`

Expected: compilation fails because the delivery-policy types do not exist.

- [ ] **Step 3: Implement the classifier**

```swift
// Sources/AggieParkPlaceCore/NotificationDeliveryPolicy.swift
import Foundation

enum NotificationAuthorization: String, Codable, Equatable, Sendable { case notDetermined, denied, authorized, provisional, ephemeral }
enum NotificationToggle: String, Codable, Equatable, Sendable { case unsupported, disabled, enabled }
enum NotificationDeliveryLimitation: String, Codable, Equatable, Hashable, Sendable {
    case notAuthorized
    case provisionalDelivery
    case noVisibleDestination
    case alertsDisabled
    case soundDisabled
    case scheduledSummary
    case timeSensitiveDisabled
}

struct NotificationSettingsSnapshot: Codable, Equatable, Sendable {
    var authorization: NotificationAuthorization
    var alert: NotificationToggle
    var lockScreen: NotificationToggle
    var notificationCenter: NotificationToggle
    var sound: NotificationToggle
    var scheduledDelivery: NotificationToggle
    var timeSensitive: NotificationToggle

    static let fullyEnabled = NotificationSettingsSnapshot(
        authorization: .authorized,
        alert: .enabled,
        lockScreen: .enabled,
        notificationCenter: .enabled,
        sound: .enabled,
        scheduledDelivery: .disabled,
        timeSensitive: .enabled
    )
}

struct NotificationDeliveryAssessment: Equatable, Sendable {
    let canSchedule: Bool
    let canPresentVisibly: Bool
    let canInterruptImmediately: Bool
    let limitations: [NotificationDeliveryLimitation]
}

enum NotificationDeliveryPolicy {
    static func assess(_ settings: NotificationSettingsSnapshot) -> NotificationDeliveryAssessment {
        let authorized = [.authorized, .provisional, .ephemeral].contains(settings.authorization)
        let visible = settings.alert == .enabled
            || settings.lockScreen == .enabled
            || settings.notificationCenter == .enabled
        var limitations: [NotificationDeliveryLimitation] = []
        if !authorized { limitations.append(.notAuthorized) }
        if settings.authorization == .provisional { limitations.append(.provisionalDelivery) }
        if authorized && !visible { limitations.append(.noVisibleDestination) }
        if authorized && settings.alert == .disabled { limitations.append(.alertsDisabled) }
        if settings.sound == .disabled { limitations.append(.soundDisabled) }
        if settings.scheduledDelivery == .enabled && settings.timeSensitive != .enabled {
            limitations.append(.scheduledSummary)
        }
        if settings.timeSensitive == .disabled { limitations.append(.timeSensitiveDisabled) }
        let immediate = authorized
            && visible
            && settings.alert == .enabled
            && settings.authorization != .provisional
            && (settings.scheduledDelivery != .enabled || settings.timeSensitive == .enabled)
        return NotificationDeliveryAssessment(
            canSchedule: authorized,
            canPresentVisibly: authorized && visible,
            canInterruptImmediately: immediate,
            limitations: limitations
        )
    }
}
```

- [ ] **Step 4: Run and verify GREEN**

Run: `swift test --filter NotificationDeliveryPolicyTests`

Expected: 7 tests pass, 0 failures.

- [ ] **Step 5: Add the platform adapter and use complete settings**

`NotificationDeliveryAdapter` maps every `UNNotificationSettings` property to the snapshot. On an ordinary foreground-capable launch, `AppDelegate` requests `[.alert, .sound, .badge, .timeSensitive]` on iOS 15+. On a `launchOptions[.location]` background relaunch it registers categories/delegates but never requests notification or location authorization. Configure each parking notification from the current snapshot, using Time Sensitive only when that setting is enabled and otherwise falling back to an ordinary active alert:

```swift
protocol NotificationSettingsReading {
    func snapshot(
        completion: @escaping (NotificationSettingsSnapshot) -> Void
    )
}
```

The concrete `NotificationDeliveryAdapter: NotificationSettingsReading` exposes `init(center: UNUserNotificationCenter = .current())`. Its `snapshot(completion:)` always invokes completion on the main queue after mapping the complete settings object. This is the exact API reused by the reminder scheduler/composition plan.

```swift
if #available(iOS 15.0, *) {
    content.interruptionLevel = settings.timeSensitive == .enabled ? .timeSensitive : .active
}
```

Replace `notificationDenied` with a published delivery assessment and show exact copy for authorization denied, alerts disabled, no visible destination, Scheduled Summary, and Time Sensitive disabled. Preflight this assessment before the reminder router consumes a region event. Do not persist a suppression flag in the arrival adapter: the reminder engine in the follow-on plan owns transaction rollback so a failed T0 remains eligible for a later same-day region event.

Add the policy and adapter to the app Sources phase and the policy test only to the test Sources phase before committing.

- [ ] **Step 6: Run all core tests and commit**

Run: `swift test`

Expected: all tests pass.

```bash
git add Sources/AggieParkPlaceCore/NotificationDeliveryPolicy.swift Tests/AggieParkPlaceCoreTests/NotificationDeliveryPolicyTests.swift AggieParkPlace/NotificationDeliveryAdapter.swift AggieParkPlace.xcodeproj/project.pbxproj
git add AggieParkPlaceApp.swift
git commit -m "fix: diagnose visible notification delivery"
```

### Task 6: Persist bounded diagnostics and add a state-neutral test notification

**Files:**
- Create: `Sources/AggieParkPlaceCore/DiagnosticsPolicy.swift`
- Create: `AggieParkPlace/OperationalDiagnostics.swift`
- Create: `Tests/AggieParkPlaceCoreTests/DiagnosticsPolicyTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `AggieParkPlaceApp.swift:554-692, 1216-1229, 1624-1626, 1745-1791, 2071-2137`

**Interfaces:**
- Produces: one latest event per diagnostic type, published diagnostic summary, and `sendTestNotification()`.
- Consumes: region callbacks, rejected sample reasons, notification scheduling completions, and current settings.

- [ ] **Step 1: Write a failing bounded-diagnostics policy test**

Define `DiagnosticEventKind` and `DiagnosticSnapshot.record(_:)` in the core so platform adapters can persist it. Test that a second event of the same kind replaces, rather than appends to, the first and that coordinates are not retained.

```swift
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

final class DiagnosticsPolicyTests: XCTestCase {
func testRecordingSameKindReplacesPreviousEvent() {
    var snapshot = DiagnosticSnapshot()
    snapshot.record(DiagnosticEvent(kind: .regionEnter, date: Date(timeIntervalSince1970: 1), details: [.result: "first"]))
    snapshot.record(DiagnosticEvent(kind: .regionEnter, date: Date(timeIntervalSince1970: 2), details: [.result: "second"]))
    XCTAssertEqual(snapshot.events.count, 1)
    XCTAssertEqual(snapshot.events[.regionEnter]?.details[.result], "second")
    XCTAssertFalse(DiagnosticDetailKey.allCases.map(\.rawValue).contains("latitude"))
    XCTAssertFalse(DiagnosticDetailKey.allCases.map(\.rawValue).contains("longitude"))
}

func testDiagnosticNotificationIsFiveSecondsAndHasNoReminderIdentity() {
    let request = DiagnosticTestNotificationFactory.make(
        id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    )
    XCTAssertEqual(request.delay, 5)
    XCTAssertTrue(request.identifier.hasPrefix("diagnostic.test."))
    XCTAssertTrue(request.userInfo.isEmpty)
    XCTAssertTrue(request.categoryIdentifier.isEmpty)
}
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter DiagnosticsPolicyTests`

Expected: compilation fails because the diagnostic types do not exist.

- [ ] **Step 3: Implement the bounded model and UserDefaults adapter**

Implement the following bounded model in `Sources/AggieParkPlaceCore/DiagnosticsPolicy.swift`:

```swift
import Foundation

enum DiagnosticEventKind: String, Codable, CaseIterable, Sendable {
    case regionStart
    case regionEnter
    case regionInside
    case regionExit
    case regionFailure
    case locationAccepted
    case locationRejected
    case notificationAssessment
    case notificationSchedule
    case backgroundLaunch
    case reminderSuppression
}

enum DiagnosticDetailKey: String, Codable, CaseIterable, Sendable {
    case regionID
    case reason
    case ageSeconds
    case accuracyMeters
    case result
    case limitation
}

struct DiagnosticEvent: Codable, Equatable, Sendable {
    let kind: DiagnosticEventKind
    let date: Date
    let details: [DiagnosticDetailKey: String]
}

struct DiagnosticSnapshot: Codable, Equatable, Sendable {
    private(set) var events: [DiagnosticEventKind: DiagnosticEvent] = [:]
    var locationAuthorization = "unknown"
    var preciseLocationEnabled: Bool?
    var notificationSettings: NotificationSettingsSnapshot?
    var currentReminderStage = "none"
    var lastAcceptedLocationAgeSeconds: Double?
    var lastAcceptedLocationAccuracyMeters: Double?
    var desiredRegionCount = 0
    var activeRegionCount = 0
    var failedRegionCount = 0
    var uncoveredSiteNames: [String] = []
    var maximumRegionRadius = 0.0

    mutating func record(_ event: DiagnosticEvent) {
        events[event.kind] = event
    }
}

struct DiagnosticTestNotification: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
    let categoryIdentifier: String
    let userInfo: [String: String]
    let delay: TimeInterval
}

enum DiagnosticTestNotificationFactory {
    static func make(id: UUID = UUID()) -> DiagnosticTestNotification {
        DiagnosticTestNotification(
            identifier: "diagnostic.test.\(id.uuidString)",
            title: "Parking notification test",
            body: "If you can see this, local notifications are reaching this iPhone.",
            categoryIdentifier: "",
            userInfo: [:],
            delay: 5
        )
    }
}
```

The production adapter exposes this exact cross-plan API:

```swift
protocol OperationalDiagnosticsRecording: AnyObject {
    var snapshot: DiagnosticSnapshot { get }
    func record(_ event: DiagnosticEvent)
    func update(_ mutation: @escaping (inout DiagnosticSnapshot) -> Void)
    func sendTestNotification()
}
```

The concrete `OperationalDiagnostics: ObservableObject, OperationalDiagnosticsRecording` exposes `static let shared`, `@Published private(set) var snapshot`, and `init(defaults: UserDefaults = .standard, center: UNUserNotificationCenter = .current())`. `record` and `update` serialize persistence off the caller's executor and publish the resulting snapshot on main, so the reminder engine can safely inject `OperationalDiagnostics.shared.record`. The adapter encodes under `diagnostics.latest.v1`. Its public recorder methods accept only region IDs, enum reasons/limitations, bounded age/accuracy metrics, and results—never latitude, longitude, or `CLLocation`—so raw coordinate history cannot enter the payload.

- [ ] **Step 4: Wire every component boundary**

Record:

- region start/enter/inside/exit/failure;
- persistent/dynamic desired and active counts;
- uncovered site names;
- location authorization and Precise Location state;
- last valid sample age/accuracy and latest rejection;
- background-launch flag;
- the complete `NotificationSettingsSnapshot` and add-request result;
- current reminder stage and suppression reason.

Add a collapsed `DisclosureGroup("Diagnostics")` below the existing permission buttons. Preserve the user's scroll/geometry layout. Add a “Send test notification” button that translates `DiagnosticTestNotificationFactory.make()` directly into a `UNNotificationRequest` and applies the same current ordinary/Time-Sensitive and sound policy as parking notifications. The diagnostics adapter has no router reference, so this path cannot mutate or suppress the parking reminder chain.

Add `DiagnosticsPolicy.swift` and `OperationalDiagnostics.swift` to the app Sources phase and `DiagnosticsPolicyTests.swift` only to the test Sources phase before committing.

- [ ] **Step 5: Run tests and commit**

Run: `swift test`

Expected: all tests pass.

```bash
git add Sources/AggieParkPlaceCore/DiagnosticsPolicy.swift AggieParkPlace/OperationalDiagnostics.swift Tests/AggieParkPlaceCoreTests/DiagnosticsPolicyTests.swift AggieParkPlace.xcodeproj/project.pbxproj
git add AggieParkPlaceApp.swift
git commit -m "feat: add parking notification diagnostics"
```

### Task 7: Audit project wiring and add Time Sensitive capability

**Files:**
- Create: `AggieParkPlace/AggieParkPlace.entitlements`
- Create: `Tests/AggieParkPlaceCoreTests/RepositoryConfigurationTests.swift`
- Modify: `AggieParkPlace.xcodeproj/project.pbxproj`
- Modify: `AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme`
- Modify: `TicketManager.swift:20-30, 130-140`
- Modify: `README.md:35-80`

**Interfaces:**
- Produces: audited app/test membership from Tasks 1–6 and a signed Time Sensitive entitlement.

- [ ] **Step 1: Write failing repository-configuration tests**

```swift
import Foundation
import XCTest

final class RepositoryConfigurationTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testProjectReferencesCoreAndAdapterSources() throws {
        let project = try String(
            contentsOf: root.appendingPathComponent("AggieParkPlace.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        for name in [
            "ParkingModels.swift",
            "ParkingCoveragePlanner.swift",
            "UCDavisParkingCatalog.swift",
            "LocationSamplePolicy.swift",
            "RegionReconciler.swift",
            "LocationLifecyclePlanner.swift",
            "NotificationDeliveryPolicy.swift",
            "DiagnosticsPolicy.swift",
            "NotificationDeliveryAdapter.swift",
            "OperationalDiagnostics.swift"
        ] {
            XCTAssertTrue(project.contains("\(name) in Sources"), "Missing \(name)")
        }
        XCTAssertTrue(project.contains("CODE_SIGN_ENTITLEMENTS = AggieParkPlace/AggieParkPlace.entitlements;"))
        XCTAssertTrue(project.contains("com.apple.UserNotifications.time-sensitive"))
        XCTAssertTrue(project.contains("PBXTargetDependency"))
        XCTAssertTrue(project.contains("remoteInfo = AggieParkPlace;"))
    }

    func testSharedSchemeRunsAppHostedTests() throws {
        let scheme = try String(
            contentsOf: root.appendingPathComponent(
                "AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme"
            ),
            encoding: .utf8
        )
        XCTAssertTrue(scheme.contains("AggieParkPlaceTests.xctest"))
        XCTAssertTrue(scheme.contains("parallelizable = \"YES\""))
    }

    func testOptionalFirebaseGeoPointRemainsExplicitlyQualified() throws {
        let source = try String(
            contentsOf: root.appendingPathComponent("TicketManager.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("let location: FirebaseFirestore.GeoPoint"))
        XCTAssertTrue(source.contains("\"location\": FirebaseFirestore.GeoPoint("))
    }
}
```

- [ ] **Step 2: Run and verify RED**

Run: `swift test --filter RepositoryConfigurationTests`

Expected: assertions fail for missing source membership, entitlement, capability, and test target.

- [ ] **Step 3: Add the entitlement**

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.developer.usernotifications.time-sensitive</key>
    <true/>
</dict>
</plist>
```

- [ ] **Step 4: Audit the explicit Xcode project and add capability settings**

Keep object version 56. Verify the eight shared-core files named by `testProjectReferencesCoreAndAdapterSources`, plus `NotificationDeliveryAdapter.swift` and `OperationalDiagnostics.swift`, are already in the app Sources phase. Add `RepositoryConfigurationTests.swift` only to the existing test Sources phase. Add `AggieParkPlace.entitlements` to a group only and set `CODE_SIGN_ENTITLEMENTS` in both app target configurations. Add `SystemCapabilities/com.apple.UserNotifications.time-sensitive/enabled = 1`.

Verify the existing `AggieParkPlaceTests` app-hosted unit-test target retains:

```pbxproj
BUNDLE_LOADER = "$(TEST_HOST)";
GENERATE_INFOPLIST_FILE = YES;
IPHONEOS_DEPLOYMENT_TARGET = 15.0;
PRODUCT_BUNDLE_IDENTIFIER = com.mixinzhao.AggieParkPlaceTests;
SDKROOT = iphoneos;
SWIFT_VERSION = 5.0;
TEST_HOST = "$(BUILT_PRODUCTS_DIR)/AggieParkPlace.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/AggieParkPlace";
```

Verify every arrival-plan test file is only in the test Sources phase, the `PBXContainerItemProxy`/`PBXTargetDependency` points from tests to the app, and the shared scheme keeps the test target parallelizable.

Because app-target `GeoPoint` now exists, qualify both Firestore-only uses in `TicketManager.swift` as `FirebaseFirestore.GeoPoint` before any app build. This is a compatibility edit only; the reminder/enforcement plan later adds the explicit conversion into the core `GeoPoint` record.

- [ ] **Step 5: Update README behavior and test instructions**

Document the persistent 16-region coverage, 250 m radius, background relaunch recovery, diagnostics panel, Time Sensitive setting, and the rule that swiping away the app can suppress background relaunch.

- [ ] **Step 6: Run static project verification and GREEN configuration tests**

Run:

```bash
swift test --filter RepositoryConfigurationTests
plutil -lint AggieParkPlace.xcodeproj/project.pbxproj AggieParkPlace/Info.plist AggieParkPlace/AggieParkPlace.entitlements
xmllint --noout AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme
```

Expected: tests pass; every lint command exits 0.

- [ ] **Step 7: Commit project wiring**

```bash
git add AggieParkPlace/AggieParkPlace.entitlements AggieParkPlace.xcodeproj/project.pbxproj AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme Tests/AggieParkPlaceCoreTests/RepositoryConfigurationTests.swift TicketManager.swift README.md
git diff --cached --check
git diff --cached --stat
git commit -m "build: wire reliable arrival monitoring"
```

### Task 8: Verify arrival reliability as far as the current environment permits

**Files:**
- Modify only if a test reveals a defect: files named by the failing test.
- Record device checklist in: `docs/testing/arrival-notification-device-checklist.md`

**Interfaces:**
- Consumes: complete arrival implementation.
- Produces: fresh automated, static, build, bundle, and physical-device evidence.

- [ ] **Step 1: Run the full core suite**

Run: `swift test`

Expected: all tests pass with 0 failures and no warnings.

- [ ] **Step 2: Run static repository checks**

Run:

```bash
git diff --check
plutil -lint AggieParkPlace.xcodeproj/project.pbxproj AggieParkPlace/Info.plist AggieParkPlace/AggieParkPlace.entitlements
xmllint --noout AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme
```

Expected: all commands exit 0.

- [ ] **Step 3: Run Debug, Release, and XCTest with full Xcode**

Use a per-command developer directory without changing global selection:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun simctl list devices available
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project AggieParkPlace.xcodeproj -scheme AggieParkPlace -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project AggieParkPlace.xcodeproj -scheme AggieParkPlace -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project AggieParkPlace.xcodeproj -scheme AggieParkPlace -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" test
```

Set `SIMULATOR_UDID` to a UUID from the available-device output before the test command; do not assume a particular simulator model is installed.

Expected: Debug and Release build succeed; all `AggieParkPlaceTests` pass. On the current Mac these commands are blocked until full Xcode is installed; do not misreport the Command Line Tools error as an app failure.

- [ ] **Step 4: Perform signed-device verification**

On an iPhone, verify:

1. Fresh install and grant Notifications, Precise Location, and Always Location.
2. “Send test notification” appears after five seconds.
3. Background the app without swiping it away.
4. Enter representative central, eastern, and western seeded lots.
5. Open the app while already parked.
6. Disable banners or Time Sensitive delivery and verify diagnostics names the exact setting.
7. Install over the old build and verify old 175 m/unversioned regions are replaced.
8. Inspect the signed app entitlements and confirm `com.apple.developer.usernotifications.time-sensitive = true`.

- [ ] **Step 5: Commit the device checklist after results are recorded**

```bash
git add docs/testing/arrival-notification-device-checklist.md
git commit -m "test: document arrival notification verification"
```
