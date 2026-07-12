import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ParkingCoveragePlannerTests")
struct ParkingCoveragePlannerTests {
    @Test
    func currentCatalogFitsSixteenPersistentRegionsAt250Meters() {
        let plan = ParkingCoveragePlanner.plan(
            sites: UCDavisParkingCatalog.sites,
            radiusMeters: 250,
            budget: 16
        )

        #expect(UCDavisParkingCatalog.sites.count == 42)
        #expect(Set(UCDavisParkingCatalog.sites.map(\.id)).count == 42)
        #expect(UCDavisParkingCatalog.sites.allSatisfy { $0.id.hasPrefix("parking.v2.") })
        #expect(
            UCDavisParkingCatalog.legacyAlwaysMonitoredSiteIDs
                == Set(["parking.v2.385351.-1217637"])
        )
        #expect(
            UCDavisParkingCatalog.sites
                .filter { UCDavisParkingCatalog.legacyAlwaysMonitoredSiteIDs.contains($0.id) }
                .map(\.name) == ["P 56A (A Permit)"]
        )
        #expect(plan.anchors.count <= 16)
        #expect(plan.uncovered.isEmpty, "Uncovered: \(plan.uncovered.map(\.name))")
    }

    @Test
    func catalogMatchesExactSeededNameAndCoordinateSignature() {
        let signature = UCDavisParkingCatalog.sites.map { site in
            "\(site.name)|\(site.coordinate.latitude.bitPattern)|\(site.coordinate.longitude.bitPattern)"
        }.joined(separator: "\n")

        #expect(fnv1a64(signature) == 0x1e72_a7a5_6de1_aa63)
    }

    @Test
    func plannerIsIndependentOfInputOrder() {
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

        #expect(forward.anchors.map(\.id) == reverse.anchors.map(\.id))
        #expect(forward.uncovered.map(\.id) == reverse.uncovered.map(\.id))
    }

    @Test
    func insufficientBudgetReturnsNamedUncoveredSites() {
        let plan = ParkingCoveragePlanner.plan(
            sites: UCDavisParkingCatalog.sites,
            radiusMeters: 100,
            budget: 1
        )

        #expect(plan.anchors.count == 1)
        #expect(!plan.uncovered.isEmpty)
        #expect(plan.uncovered.allSatisfy { !$0.name.isEmpty })
        #expect(
            plan.status == .degraded(uncoveredSiteNames: plan.uncovered.map(\.name))
        )
    }

    @Test
    func duplicateIDsCanonicalizeByCoordinateThenName() throws {
        let laterName = ParkingSite(
            id: "parking.v2.duplicate",
            name: "Zulu",
            coordinate: GeoPoint(latitude: 38.5, longitude: -121.7)
        )
        let canonical = ParkingSite(
            id: "parking.v2.duplicate",
            name: "Alpha",
            coordinate: laterName.coordinate
        )
        let other = ParkingSite(
            id: "parking.v2.other",
            name: "Other",
            coordinate: GeoPoint(latitude: 38.6, longitude: -121.8)
        )

        let forward = ParkingCoveragePlanner.plan(
            sites: [laterName, other, canonical],
            radiusMeters: 1,
            budget: 3
        )
        let reverse = ParkingCoveragePlanner.plan(
            sites: [laterName, other, canonical].reversed(),
            radiusMeters: 1,
            budget: 3
        )

        #expect(forward.anchors.map(\.id) == reverse.anchors.map(\.id))
        #expect(forward.uncovered.map(\.id) == reverse.uncovered.map(\.id))
        #expect(forward.anchors.filter { $0.id == canonical.id }.count == 1)
        let duplicateAnchor = try #require(forward.anchors.first { $0.id == canonical.id })
        #expect(duplicateAnchor == canonical)
    }

    @Test
    func nonFiniteAndNonPositiveRadiiReturnEverySiteUncovered() {
        let sites = Array(UCDavisParkingCatalog.sites.prefix(2))
        let expectedIDs = sites.map(\.id).sorted()
        let invalidRadii: [Double] = [0, -1, .infinity, -.infinity, .nan]

        for radius in invalidRadii {
            let plan = ParkingCoveragePlanner.plan(
                sites: sites.reversed(),
                radiusMeters: radius,
                budget: 16
            )

            #expect(plan.anchors.isEmpty)
            #expect(plan.uncovered.map(\.id) == expectedIDs)
        }
    }

    @Test
    func invalidCoordinatesRemainDeterministicallyUncovered() {
        let valid = ParkingSite(
            id: "parking.v2.valid",
            name: "Valid",
            coordinate: GeoPoint(latitude: 38.5, longitude: -121.7)
        )
        let invalidSites = [
            ParkingSite(
                id: "parking.v2.invalid-latitude",
                name: "Invalid latitude",
                coordinate: GeoPoint(latitude: 91, longitude: -121.7)
            ),
            ParkingSite(
                id: "parking.v2.invalid-infinite",
                name: "Infinite longitude",
                coordinate: GeoPoint(latitude: 38.5, longitude: .infinity)
            ),
            ParkingSite(
                id: "parking.v2.invalid-nan",
                name: "NaN latitude",
                coordinate: GeoPoint(latitude: .nan, longitude: -121.7)
            )
        ]

        let forward = ParkingCoveragePlanner.plan(
            sites: [valid] + invalidSites,
            radiusMeters: 250,
            budget: 16
        )
        let reverse = ParkingCoveragePlanner.plan(
            sites: ([valid] + invalidSites).reversed(),
            radiusMeters: 250,
            budget: 16
        )

        #expect(forward.anchors.map(\.id) == reverse.anchors.map(\.id))
        #expect(forward.uncovered.map(\.id) == reverse.uncovered.map(\.id))
        #expect(forward.anchors == [valid])
        #expect(forward.uncovered.map(\.id) == invalidSites.map(\.id).sorted())
    }

    private func fnv1a64(_ value: String) -> UInt64 {
        value.utf8.reduce(14_695_981_039_346_656_037) { hash, byte in
            (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }
}
