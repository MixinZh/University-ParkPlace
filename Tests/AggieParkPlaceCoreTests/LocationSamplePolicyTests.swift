import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("LocationSamplePolicyTests")
struct LocationSamplePolicyTests {
    private let now = Date(timeIntervalSince1970: 1_000)
    private let policy = LocationSamplePolicy(maxAge: 30, maxHorizontalAccuracy: 100)

    @Test
    func acceptsFreshAccurateValidSample() {
        #expect(policy.rejection(for: sample(age: -5, accuracy: 20), now: now) == nil)
    }

    @Test
    func rejectsStaleFutureInaccurateAndInvalidSamples() {
        #expect(rejection(age: -31, accuracy: 20) == .stale)
        #expect(rejection(age: 2, accuracy: 20) == .futureDated)
        #expect(rejection(age: -5, accuracy: 0) == .invalidAccuracy)
        #expect(rejection(age: -5, accuracy: 101) == .inaccurate)

        let invalid = LocationSample(
            coordinate: GeoPoint(latitude: 91, longitude: -121.75),
            timestamp: now,
            horizontalAccuracy: 20
        )
        #expect(policy.rejection(for: invalid, now: now) == .invalidCoordinate)
    }

    @Test
    func rejectsEveryNonFiniteOrOutOfRangeCoordinate() {
        let invalidCoordinates = [
            GeoPoint(latitude: .nan, longitude: -121.75),
            GeoPoint(latitude: .infinity, longitude: -121.75),
            GeoPoint(latitude: -.infinity, longitude: -121.75),
            GeoPoint(latitude: 38.539, longitude: .nan),
            GeoPoint(latitude: 38.539, longitude: .infinity),
            GeoPoint(latitude: 38.539, longitude: -.infinity),
            GeoPoint(latitude: -91, longitude: -121.75),
            GeoPoint(latitude: 91, longitude: -121.75),
            GeoPoint(latitude: 38.539, longitude: -181),
            GeoPoint(latitude: 38.539, longitude: 181)
        ]

        for coordinate in invalidCoordinates {
            let invalid = LocationSample(
                coordinate: coordinate,
                timestamp: now,
                horizontalAccuracy: 20
            )
            #expect(policy.rejection(for: invalid, now: now) == .invalidCoordinate)
        }
    }

    @Test
    func rejectsEveryNonFiniteOrNonPositiveAccuracyAsInvalid() {
        let invalidAccuracies: [Double] = [.nan, .infinity, -.infinity, 0, -1]

        for accuracy in invalidAccuracies {
            #expect(rejection(age: -5, accuracy: accuracy) == .invalidAccuracy)
        }
    }

    @Test
    func rejectsNonFiniteSampleOrEvaluationTimestamps() {
        let invalidDates = [
            Date(timeIntervalSinceReferenceDate: .nan),
            Date(timeIntervalSinceReferenceDate: .infinity),
            Date(timeIntervalSinceReferenceDate: -.infinity)
        ]

        for timestamp in invalidDates {
            let invalid = LocationSample(
                coordinate: validCoordinate,
                timestamp: timestamp,
                horizontalAccuracy: 20
            )
            #expect(policy.rejection(for: invalid, now: now) == .invalidTimestamp)
        }

        let valid = sample(age: -5, accuracy: 20)
        for evaluationDate in invalidDates {
            #expect(policy.rejection(for: valid, now: evaluationDate) == .invalidTimestamp)
        }
    }

    @Test
    func rejectsNonFiniteOrOutOfRangePolicyThresholds() {
        let invalidMaxAges: [Double] = [.nan, .infinity, -.infinity, -1]
        for maxAge in invalidMaxAges {
            let invalid = LocationSamplePolicy(maxAge: maxAge, maxHorizontalAccuracy: 100)
            #expect(invalid.rejection(for: sample(age: -5, accuracy: 20), now: now) == .invalidPolicy)
        }

        let invalidMaxAccuracies: [Double] = [.nan, .infinity, -.infinity, 0, -1]
        for maxAccuracy in invalidMaxAccuracies {
            let invalid = LocationSamplePolicy(maxAge: 30, maxHorizontalAccuracy: maxAccuracy)
            #expect(invalid.rejection(for: sample(age: -5, accuracy: 20), now: now) == .invalidPolicy)
        }
    }

    @Test
    func previouslyAcceptedSampleIsFreshAtThirtySecondsAndExpiredAtThirtyOne() {
        var cache = FreshLocationCache()
        let accepted = sample(age: 0, accuracy: 20)

        #expect(cache.accept(accepted, now: now, policy: policy) == nil)
        #expect(cache.coordinate(at: now.addingTimeInterval(30), policy: policy) == accepted.coordinate)
        #expect(cache.coordinate(at: now.addingTimeInterval(31), policy: policy) == nil)
    }

    @Test
    func rejectedSamplePreservesPreviouslyAcceptedCacheEntry() {
        var cache = FreshLocationCache()
        let accepted = sample(age: -5, accuracy: 20)
        let rejected = sample(age: -5, accuracy: 101)

        #expect(cache.accept(accepted, now: now, policy: policy) == nil)
        #expect(cache.accept(rejected, now: now, policy: policy) == .inaccurate)
        #expect(cache.latest == accepted)
        #expect(cache.coordinate(at: now, policy: policy) == accepted.coordinate)
    }

    private var validCoordinate: GeoPoint {
        GeoPoint(latitude: 38.539, longitude: -121.75)
    }

    private func sample(age: TimeInterval, accuracy: Double) -> LocationSample {
        LocationSample(
            coordinate: validCoordinate,
            timestamp: now.addingTimeInterval(age),
            horizontalAccuracy: accuracy
        )
    }

    private func rejection(age: TimeInterval, accuracy: Double) -> LocationSampleRejection? {
        policy.rejection(for: sample(age: age, accuracy: accuracy), now: now)
    }
}
