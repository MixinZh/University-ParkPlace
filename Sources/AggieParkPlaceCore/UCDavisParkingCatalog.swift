import Foundation

enum UCDavisParkingCatalog {
    static let legacyAlwaysMonitoredSiteIDs: Set<String> = [
        "parking.v2.385351.-1217637"
    ]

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
