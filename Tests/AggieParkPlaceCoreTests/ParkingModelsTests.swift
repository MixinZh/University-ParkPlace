import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ParkingModelsTests")
struct ParkingModelsTests {
    @Test
    func parkingSiteRetainsStableIdentityAndCoordinate() {
        let site = ParkingSite(
            id: "p-20",
            name: "P 20",
            coordinate: GeoPoint(latitude: 38.542929, longitude: -121.753777)
        )

        #expect(site.id == "p-20")
        #expect(site.name == "P 20")
        #expect(abs(site.coordinate.latitude - 38.542929) <= 0.000_001)
        #expect(abs(site.coordinate.longitude - (-121.753777)) <= 0.000_001)
    }
}
