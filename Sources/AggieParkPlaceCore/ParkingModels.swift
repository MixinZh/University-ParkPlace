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
