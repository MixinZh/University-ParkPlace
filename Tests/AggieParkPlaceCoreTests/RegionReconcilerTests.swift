import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("RegionReconcilerTests")
struct RegionReconcilerTests {
    private let point = GeoPoint(latitude: 38.539, longitude: -121.75)

    @Test
    func replacesLegacyAndMismatchedRegions() {
        let desired = descriptor(id: "parking.v2.a", radius: 250, role: .persistentLot)
        let existing = [
            descriptor(id: "38.539,-121.75", radius: 175, role: .dynamicLot),
            descriptor(id: "parking.v2.a", radius: 175, role: .persistentLot)
        ]

        let result = RegionReconciler.reconcile(existing: existing, desired: [desired])

        #expect(Set(result.stops) == Set(["38.539,-121.75", "parking.v2.a"]))
        #expect(result.starts == [desired])
    }

    @Test
    func keepsOneExactRegion() {
        let desired = descriptor(id: "parking.v2.a", radius: 250, role: .persistentLot)
        let result = RegionReconciler.reconcile(existing: [desired], desired: [desired])

        #expect(result.stops.isEmpty)
        #expect(result.starts.isEmpty)
    }

    @Test
    func duplicateExistingIDStopsOnceAndRestartsOneCanonicalDesiredRegion() {
        let desired = descriptor(id: "parking.v2.a", radius: 250, role: .persistentLot)
        let existing = [desired, desired]

        let result = RegionReconciler.reconcile(existing: existing, desired: [desired])

        #expect(result.stops == [desired.id])
        #expect(result.starts == [desired])
    }

    @Test
    func duplicateAndConflictingIDsCanonicalizeIndependentOfInputOrder() {
        let desiredA = descriptor(id: "parking.v2.a", radius: 250, role: .persistentLot)
        let desiredB = descriptor(id: "parking.v2.a", radius: 200, role: .persistentLot)
        let existingA = descriptor(id: "parking.v2.a", radius: 175, role: .dynamicLot)
        let existingB = descriptor(id: "parking.v2.a", radius: 150, role: .persistentLot)

        let forward = RegionReconciler.reconcile(
            existing: [existingA, existingB],
            desired: [desiredA, desiredB]
        )
        let reverse = RegionReconciler.reconcile(
            existing: [existingB, existingA],
            desired: [desiredB, desiredA]
        )

        #expect(forward == reverse)
        #expect(forward.stops == ["parking.v2.a"])
        #expect(forward.starts.count == 1)
    }

    @Test
    func invalidDesiredDescriptorsNeverStartAndInvalidExistingDescriptorsStopDeterministically() {
        let invalid = [
            descriptor(id: "", radius: 250, role: .persistentLot),
            descriptor(id: "parking.v2.invalid-center", center: GeoPoint(latitude: .nan, longitude: -121.75), radius: 250, role: .persistentLot),
            descriptor(id: "parking.v2.invalid-radius", radius: .infinity, role: .persistentLot),
            descriptor(id: "parking.v2.nonpositive-radius", radius: 0, role: .persistentLot),
            descriptor(id: "parking.dynamic.wrong-role", radius: 250, role: .persistentLot)
        ]

        let forward = RegionReconciler.reconcile(existing: invalid, desired: Array(invalid.reversed()))
        let reverse = RegionReconciler.reconcile(existing: Array(invalid.reversed()), desired: invalid)

        #expect(forward == reverse)
        #expect(forward.starts.isEmpty)
        #expect(Set(forward.stops) == Set(invalid.map(\.id)))
    }

    @Test
    func classifiesCurrentIdentifiersAndRejectsLegacyOrUnknownIdentifiers() {
        #expect(RegionIdentifierClassifier.role(for: "campus.sentinel") == .sentinel)
        #expect(RegionIdentifierClassifier.role(for: "parking.v2.385351.-1217637") == .persistentLot)
        #expect(RegionIdentifierClassifier.role(for: "parking.dynamic.search-result") == .dynamicLot)
        #expect(RegionIdentifierClassifier.role(for: "38.5351,-121.7637") == nil)
        #expect(RegionIdentifierClassifier.role(for: "parkingLot_38.5351_-121.7637") == nil)
        #expect(RegionIdentifierClassifier.role(for: "unknown") == nil)
    }

    @Test
    func migratesLegacyP56AIDToAVersionedAnchorThatCoversItsPoint() throws {
        let plan = ParkingCoveragePlanner.plan(
            sites: UCDavisParkingCatalog.sites,
            radiusMeters: 250,
            budget: 16
        )
        let p56A = try #require(
            UCDavisParkingCatalog.sites.first {
                $0.id == "parking.v2.385351.-1217637"
            }
        )
        let coveringAnchor = try #require(plan.anchors.min { lhs, rhs in
            ParkingCoveragePlanner.distanceMeters(from: lhs.coordinate, to: p56A.coordinate)
                < ParkingCoveragePlanner.distanceMeters(from: rhs.coordinate, to: p56A.coordinate)
        })
        let distance = ParkingCoveragePlanner.distanceMeters(
            from: coveringAnchor.coordinate,
            to: p56A.coordinate
        )
        let legacy = descriptor(
            id: "38.5351,-121.7637",
            center: p56A.coordinate,
            radius: 175,
            role: .dynamicLot
        )
        let desired = plan.anchors.map { site in
            descriptor(
                id: site.id,
                center: site.coordinate,
                radius: 250,
                role: .persistentLot
            )
        }

        let result = RegionReconciler.reconcile(existing: [legacy], desired: desired)

        #expect(result.stops == [legacy.id])
        #expect(coveringAnchor.id == "parking.v2.385351.-1217629")
        #expect(abs(distance - 73.499_85) < 0.01)
        #expect(distance <= 250)
        #expect(result.starts.contains { $0.id == coveringAnchor.id })
    }

    @Test
    func desiredSetRoleFiltersCanonicalizesAndEnforcesExactCaps() {
        let sentinel = descriptor(id: "campus.sentinel", radius: 1_000, role: .sentinel)
        let persistent = (0..<20).map {
            descriptor(id: "parking.v2.\($0)", radius: 250, role: .persistentLot)
        }
        let dynamic = (0..<10).map {
            descriptor(id: "parking.dynamic.\($0)", radius: 250, role: .dynamicLot)
        }
        let malformedInputs = [
            descriptor(id: "wrong-sentinel", radius: 250, role: .persistentLot),
            descriptor(id: "wrong-persistent", radius: 250, role: .dynamicLot),
            descriptor(id: "wrong-dynamic", radius: 250, role: .persistentLot)
        ]

        let result = DesiredRegionSetBuilder.build(
            sentinel: sentinel,
            persistent: persistent + [persistent[0], malformedInputs[1]],
            dynamic: dynamic + [dynamic[0], malformedInputs[2]],
            limit: 20
        )

        #expect(result.count == 20)
        #expect(result.filter { $0.role == .sentinel }.count == 1)
        #expect(result.filter { $0.role == .persistentLot }.count == 16)
        #expect(result.filter { $0.role == .dynamicLot }.count == 3)
        #expect(Set(result.map(\.id)).count == result.count)

        let invalidSentinel = DesiredRegionSetBuilder.build(
            sentinel: malformedInputs[0],
            persistent: Array(persistent.prefix(4)),
            dynamic: dynamic,
            limit: 20
        )
        #expect(invalidSentinel.count == 7)
        #expect(invalidSentinel.allSatisfy { $0.role != .sentinel })
    }

    @Test
    func desiredSetNeverBackfillsPersistentVacanciesWithDynamicRegions() {
        let sentinel = descriptor(id: "campus.sentinel", radius: 1_000, role: .sentinel)
        let persistent = (0..<4).map {
            descriptor(id: "parking.v2.\($0)", radius: 250, role: .persistentLot)
        }
        let dynamic = (0..<10).map {
            descriptor(id: "parking.dynamic.\($0)", radius: 250, role: .dynamicLot)
        }

        let result = DesiredRegionSetBuilder.build(
            sentinel: sentinel,
            persistent: persistent,
            dynamic: dynamic,
            limit: 20
        )

        #expect(result.count == 8)
        #expect(result.filter { $0.role == .dynamicLot }.count == 3)
    }

    @Test
    func desiredSetHardCapsCannotBeRaisedByCallerOverrides() {
        let sentinel = descriptor(id: "campus.sentinel", radius: 2_500, role: .sentinel)
        let persistent = (0..<30).map {
            descriptor(id: "parking.v2.\($0)", radius: 250, role: .persistentLot)
        }
        let dynamic = (0..<30).map {
            descriptor(id: "parking.dynamic.\($0)", radius: 250, role: .dynamicLot)
        }

        let result = DesiredRegionSetBuilder.build(
            sentinel: sentinel,
            persistent: persistent,
            dynamic: dynamic,
            maximumPersistent: 100,
            maximumDynamic: 100,
            limit: 100
        )

        #expect(result.count == 20)
        #expect(result.filter { $0.role == .sentinel }.count == 1)
        #expect(result.filter { $0.role == .persistentLot }.count == 16)
        #expect(result.filter { $0.role == .dynamicLot }.count == 3)
    }

    @Test
    func desiredSetDoesNotSpendBudgetTwiceForCrossRoleIDCollisions() {
        let sentinel = descriptor(id: "campus.sentinel", radius: 2_500, role: .sentinel)
        let persistent = [
            descriptor(id: "parking.v2.shared", radius: 250, role: .persistentLot),
            descriptor(id: "campus.sentinel", radius: 250, role: .persistentLot)
        ]
        let dynamic = [
            descriptor(id: "parking.v2.shared", radius: 250, role: .dynamicLot),
            descriptor(id: "campus.sentinel", radius: 250, role: .dynamicLot),
            descriptor(id: "parking.dynamic.unique", radius: 250, role: .dynamicLot)
        ]

        let result = DesiredRegionSetBuilder.build(
            sentinel: sentinel,
            persistent: persistent,
            dynamic: dynamic,
            limit: 20
        )

        #expect(result.map(\.id) == ["campus.sentinel", "parking.v2.shared", "parking.dynamic.unique"])
        #expect(Set(result.map(\.id)).count == result.count)
    }

    @Test
    func effectiveRadiiUsePreferredValueUnlessDeviceMaximumIsSmallerPositiveAndFinite() {
        #expect(RegionRadiusPolicy.effectiveLotRadius(deviceMaximum: 10_000) == 250)
        #expect(RegionRadiusPolicy.effectiveLotRadius(deviceMaximum: 125) == 125)
        #expect(RegionRadiusPolicy.effectiveLotRadius(deviceMaximum: 0) == 250)
        #expect(RegionRadiusPolicy.effectiveLotRadius(deviceMaximum: -1) == 250)
        #expect(RegionRadiusPolicy.effectiveLotRadius(deviceMaximum: .infinity) == 250)
        #expect(RegionRadiusPolicy.effectiveLotRadius(deviceMaximum: .nan) == 250)

        #expect(RegionRadiusPolicy.effectiveSentinelRadius(deviceMaximum: 10_000) == 2_500)
        #expect(RegionRadiusPolicy.effectiveSentinelRadius(deviceMaximum: 600) == 600)
        #expect(RegionRadiusPolicy.effectiveSentinelRadius(deviceMaximum: .nan) == 2_500)
    }

    @Test
    func dynamicCandidatesExcludeGeometricallyCoveredAndDuplicateResultsThenSortByDistanceAndID() {
        let origin = GeoPoint(latitude: 38.539, longitude: -121.75)
        let boundary = GeoPoint(latitude: 38.541, longitude: -121.75)
        let boundaryRadius = ParkingCoveragePlanner.distanceMeters(from: origin, to: boundary)
        let persistent = [
            descriptor(
                id: "parking.v2.anchor",
                center: origin,
                radius: boundaryRadius,
                role: .persistentLot
            )
        ]
        let candidates = [
            ParkingSite(id: "dynamic.z", name: "Z", coordinate: GeoPoint(latitude: 38.549, longitude: -121.75)),
            ParkingSite(id: "dynamic.a", name: "A", coordinate: GeoPoint(latitude: 38.548, longitude: -121.75)),
            ParkingSite(id: "dynamic.a", name: "A duplicate farther", coordinate: GeoPoint(latitude: 38.558, longitude: -121.75)),
            ParkingSite(id: "seeded", name: "Seeded", coordinate: GeoPoint(latitude: 38.547, longitude: -121.75)),
            ParkingSite(id: "covered", name: "Covered", coordinate: origin),
            ParkingSite(id: "boundary", name: "Boundary", coordinate: boundary),
            ParkingSite(id: "beyond", name: "Beyond", coordinate: GeoPoint(latitude: 38.541_01, longitude: -121.75)),
            ParkingSite(id: "dynamic.b", name: "B", coordinate: GeoPoint(latitude: 38.548, longitude: -121.75)),
            ParkingSite(id: "dynamic.c", name: "C", coordinate: GeoPoint(latitude: 38.550, longitude: -121.75))
        ]

        let result = DynamicRegionCandidateSelector.select(
            candidates: candidates,
            origin: origin,
            persistent: persistent,
            limit: 3
        )

        #expect(result.map(\.id) == ["beyond", "seeded", "dynamic.a"])
        #expect(!result.map(\.id).contains("boundary"))
    }

    @Test
    func unchangedStateRequestsCanProbeLotsWithoutReprobingTheSentinel() {
        let sentinel = descriptor(id: "campus.sentinel", radius: 2_500, role: .sentinel)
        let persistent = descriptor(id: "parking.v2.a", radius: 250, role: .persistentLot)
        let desired = [sentinel, persistent]
        let reconciliation = RegionReconciler.reconcile(existing: desired, desired: desired)

        let lotsOnly = RegionStateRequestPolicy.unchangedIDs(
            desired: desired,
            reconciliation: reconciliation,
            includeSentinel: false
        )
        let initialRecovery = RegionStateRequestPolicy.unchangedIDs(
            desired: desired,
            reconciliation: reconciliation,
            includeSentinel: true
        )

        #expect(lotsOnly == Set([persistent.id]))
        #expect(initialRecovery == Set([sentinel.id, persistent.id]))
    }

    @Test
    func startedStateRequestRequiresTheExactDesiredAndActiveDescriptor() {
        let stale = descriptor(id: "parking.v2.a", radius: 175, role: .persistentLot)
        let desired = descriptor(id: "parking.v2.a", radius: 250, role: .persistentLot)

        #expect(
            !RegionStateRequestPolicy.shouldRequestStartedRegion(
                stale,
                desired: [desired],
                active: [desired]
            )
        )
        #expect(
            RegionStateRequestPolicy.shouldRequestStartedRegion(
                desired,
                desired: [desired],
                active: [desired]
            )
        )
        #expect(
            !RegionStateRequestPolicy.shouldRequestStartedRegion(
                desired,
                desired: [desired],
                active: []
            )
        )
    }

    @Test
    func coverageDisclosurePublishesAtMostFiveNamesInStableInputOrder() {
        let names = (0..<8).map { "Lot \($0)" }

        #expect(CoverageDisclosurePolicy.publishedNames(from: names) == Array(names.prefix(5)))
        #expect(CoverageDisclosurePolicy.publishedNames(from: names, limit: 2) == Array(names.prefix(2)))
        #expect(CoverageDisclosurePolicy.publishedNames(from: names, limit: 100) == Array(names.prefix(5)))
        #expect(CoverageDisclosurePolicy.publishedNames(from: names, limit: 0).isEmpty)
    }

    private func descriptor(
        id: String,
        center: GeoPoint? = nil,
        radius: Double,
        role: RegionRole
    ) -> RegionDescriptor {
        RegionDescriptor(
            id: id,
            center: center ?? point,
            radius: radius,
            notifyOnEntry: true,
            notifyOnExit: true,
            role: role
        )
    }
}
