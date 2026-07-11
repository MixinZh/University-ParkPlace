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
    case invalidTimestamp
    case invalidPolicy
}

struct LocationSamplePolicy: Equatable, Sendable {
    let maxAge: TimeInterval
    let maxHorizontalAccuracy: Double

    func rejection(for sample: LocationSample, now: Date) -> LocationSampleRejection? {
        guard maxAge.isFinite,
              maxAge >= 0,
              maxHorizontalAccuracy.isFinite,
              maxHorizontalAccuracy > 0 else { return .invalidPolicy }
        guard sample.coordinate.latitude.isFinite,
              sample.coordinate.longitude.isFinite,
              sample.coordinate.isValid else { return .invalidCoordinate }
        guard sample.horizontalAccuracy.isFinite,
              sample.horizontalAccuracy > 0 else { return .invalidAccuracy }
        guard sample.timestamp.timeIntervalSinceReferenceDate.isFinite,
              now.timeIntervalSinceReferenceDate.isFinite else { return .invalidTimestamp }
        guard sample.horizontalAccuracy <= maxHorizontalAccuracy else { return .inaccurate }

        let age = now.timeIntervalSince(sample.timestamp)
        guard age.isFinite else { return .invalidTimestamp }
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
