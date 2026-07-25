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

    @Test
    func arrivalPolicyRejectsHighwayAndWakeRegionOnlyLocations() {
        let policy = ArrivalConfirmationPolicy.parking
        let site = ParkingSite(
            id: "parking.v2.a",
            name: "A",
            coordinate: validCoordinate
        )

        #expect(
            policy.evaluate(
                arrivalObservation(speed: 25),
                now: now,
                sites: [site]
            ) == .rejected(.moving)
        )
        #expect(
            policy.evaluate(
                arrivalObservation(coordinate: point(northMeters: 126)),
                now: now,
                sites: [site]
            ) == .rejected(.outsideParkingZone)
        )
    }

    @Test
    func arrivalPolicyAcceptsExactBoundariesAndRejectsValuesJustOutside() {
        let policy = ArrivalConfirmationPolicy.parking
        let site = ParkingSite(
            id: "parking.v2.a",
            name: "A",
            coordinate: validCoordinate
        )
        let exact = ArrivalLocationObservation(
            coordinate: point(northMeters: 125),
            timestamp: now.addingTimeInterval(-10),
            horizontalAccuracy: 35,
            speed: 1.5,
            speedAccuracy: 2,
            monotonicTime: 100
        )

        #expect(policy.evaluate(exact, now: now, sites: [site]) == .eligible(siteID: site.id))
        #expect(
            policy.evaluate(
                arrivalObservation(timestamp: now.addingTimeInterval(-10.001)),
                now: now,
                sites: [site]
            ) == .rejected(.stale)
        )
        #expect(
            policy.evaluate(
                arrivalObservation(accuracy: 35.001),
                now: now,
                sites: [site]
            ) == .rejected(.inaccurate)
        )
        #expect(
            policy.evaluate(
                arrivalObservation(speed: 1.501),
                now: now,
                sites: [site]
            ) == .rejected(.moving)
        )
        #expect(
            policy.evaluate(
                arrivalObservation(speedAccuracy: 2.001),
                now: now,
                sites: [site]
            ) == .rejected(.inaccurateSpeed)
        )
    }

    @Test
    func arrivalPolicyRejectsInvalidQualityMotionTimeAndCoordinateInputs() {
        let site = ParkingSite(id: "parking.v2.a", name: "A", coordinate: validCoordinate)
        let policy = ArrivalConfirmationPolicy.parking

        #expect(
            policy.evaluate(
                arrivalObservation(timestamp: now.addingTimeInterval(0.001)),
                now: now,
                sites: [site]
            ) == .rejected(.futureDated)
        )
        #expect(
            policy.evaluate(
                arrivalObservation(coordinate: GeoPoint(latitude: 91, longitude: 0)),
                now: now,
                sites: [site]
            ) == .rejected(.invalidCoordinate)
        )
        #expect(
            policy.evaluate(arrivalObservation(accuracy: 0), now: now, sites: [site])
                == .rejected(.invalidAccuracy)
        )
        #expect(
            policy.evaluate(arrivalObservation(speed: -1), now: now, sites: [site])
                == .rejected(.invalidSpeed)
        )
        #expect(
            policy.evaluate(arrivalObservation(speedAccuracy: -1), now: now, sites: [site])
                == .rejected(.invalidSpeedAccuracy)
        )
        #expect(
            policy.evaluate(
                arrivalObservation(timestamp: Date(timeIntervalSinceReferenceDate: .nan)),
                now: now,
                sites: [site]
            ) == .rejected(.invalidTimestamp)
        )
    }

    @Test
    func arrivalPolicyChoosesNearestSiteThenStableIdentifier() {
        let shared = validCoordinate
        let sites = [
            ParkingSite(id: "parking.v2.z", name: "Z", coordinate: shared),
            ParkingSite(id: "parking.v2.a", name: "A", coordinate: shared)
        ]
        let observation = arrivalObservation()

        #expect(
            ArrivalConfirmationPolicy.parking.evaluate(
                observation,
                now: now,
                sites: sites
            ) == .eligible(siteID: "parking.v2.a")
        )
        #expect(
            ArrivalConfirmationPolicy.parking.evaluate(
                observation,
                now: now,
                sites: sites.reversed()
            ) == .eligible(siteID: "parking.v2.a")
        )
    }

    @Test
    func confirmationRequiresThreeSamplesSpanningTwentyContinuousSeconds() {
        var gate = ArrivalConfirmationGate()
        let sites = [ParkingSite(id: "parking.v2.a", name: "A", coordinate: validCoordinate)]

        #expect(gate.begin(at: 100) == .sessionStarted)
        #expect(gate.observe(arrivalObservation(monotonicTime: 100), now: now, sites: sites) == .stationaryWindowStarted)
        #expect(gate.observe(arrivalObservation(monotonicTime: 110), now: now, sites: sites) == .none)
        #expect(gate.observe(arrivalObservation(monotonicTime: 119.999), now: now, sites: sites) == .none)
        #expect(gate.observe(arrivalObservation(monotonicTime: 120), now: now, sites: sites) == .confirmed)
        #expect(!gate.isActive)
        #expect(gate.observe(arrivalObservation(monotonicTime: 121), now: now, sites: sites) == .none)
    }

    @Test
    func twoSamplesCannotConfirmEvenAfterTwentySeconds() {
        var gate = ArrivalConfirmationGate(maximumSampleGap: 20)
        let sites = [ParkingSite(id: "parking.v2.a", name: "A", coordinate: validCoordinate)]

        #expect(gate.begin(at: 100) == .sessionStarted)
        #expect(
            gate.observe(
                arrivalObservation(monotonicTime: 100),
                now: now,
                sites: sites
            ) == .stationaryWindowStarted
        )
        #expect(
            gate.observe(
                arrivalObservation(monotonicTime: 120),
                now: now,
                sites: sites
            ) == .none
        )
        #expect(gate.isActive)
        #expect(
            gate.observe(
                arrivalObservation(monotonicTime: 120.001),
                now: now,
                sites: sites
            ) == .confirmed
        )
    }

    @Test
    func movingAndInvalidMotionCannotManufactureStationaryTime() {
        var movingGate = ArrivalConfirmationGate()
        let sites = [ParkingSite(id: "parking.v2.a", name: "A", coordinate: validCoordinate)]
        #expect(movingGate.begin(at: 100) == .sessionStarted)
        #expect(movingGate.observe(arrivalObservation(monotonicTime: 100), now: now, sites: sites) == .stationaryWindowStarted)
        #expect(
            movingGate.observe(
                arrivalObservation(speed: 20, monotonicTime: 110),
                now: now,
                sites: sites
            ) == .stationaryWindowReset(.movement)
        )
        #expect(movingGate.observe(arrivalObservation(monotonicTime: 120), now: now, sites: sites) == .stationaryWindowStarted)
        #expect(movingGate.observe(arrivalObservation(monotonicTime: 130), now: now, sites: sites) == .none)

        var invalidGate = ArrivalConfirmationGate()
        #expect(invalidGate.begin(at: 200) == .sessionStarted)
        #expect(invalidGate.observe(arrivalObservation(monotonicTime: 200), now: now, sites: sites) == .stationaryWindowStarted)
        #expect(
            invalidGate.observe(
                arrivalObservation(speed: -1, monotonicTime: 205),
                now: now,
                sites: sites
            ) == .waitingForQuality
        )
        #expect(invalidGate.observe(arrivalObservation(monotonicTime: 210), now: now, sites: sites) == .none)
        #expect(invalidGate.observe(arrivalObservation(monotonicTime: 220), now: now, sites: sites) == .confirmed)
    }

    @Test
    func sampleGapDisplacementAndSiteSwitchResetTheWindow() {
        let siteA = ParkingSite(id: "parking.v2.a", name: "A", coordinate: validCoordinate)
        let siteB = ParkingSite(id: "parking.v2.b", name: "B", coordinate: point(northMeters: 20))

        var gapGate = ArrivalConfirmationGate()
        #expect(gapGate.begin(at: 100) == .sessionStarted)
        #expect(gapGate.observe(arrivalObservation(monotonicTime: 100), now: now, sites: [siteA]) == .stationaryWindowStarted)
        #expect(
            gapGate.observe(arrivalObservation(monotonicTime: 110.001), now: now, sites: [siteA])
                == .stationaryWindowReset(.sampleGap)
        )

        var displacementGate = ArrivalConfirmationGate()
        #expect(displacementGate.begin(at: 100) == .sessionStarted)
        #expect(displacementGate.observe(arrivalObservation(monotonicTime: 100), now: now, sites: [siteA]) == .stationaryWindowStarted)
        #expect(
            displacementGate.observe(
                arrivalObservation(coordinate: point(northMeters: 26), monotonicTime: 105),
                now: now,
                sites: [siteA]
            ) == .stationaryWindowReset(.displacement)
        )

        var siteGate = ArrivalConfirmationGate()
        #expect(siteGate.begin(at: 100) == .sessionStarted)
        #expect(
            siteGate.observe(
                arrivalObservation(coordinate: point(northMeters: -1), monotonicTime: 100),
                now: now,
                sites: [siteB, siteA]
            ) == .stationaryWindowStarted
        )
        #expect(
            siteGate.observe(
                arrivalObservation(coordinate: point(northMeters: 19), monotonicTime: 105),
                now: now,
                sites: [siteA, siteB]
            ) == .stationaryWindowReset(.siteChanged)
        )
    }

    @Test
    func duplicateBeginTimeoutRollbackAndCancellationAreBounded() {
        var gate = ArrivalConfirmationGate()
        #expect(gate.begin(at: 100) == .sessionStarted)
        #expect(gate.begin(at: 120) == .none)
        #expect(gate.expire(at: 189.999) == .none)
        #expect(gate.expire(at: 190) == .timedOut)
        #expect(!gate.isActive)

        #expect(gate.begin(at: 300) == .sessionStarted)
        #expect(gate.expire(at: 299) == .cancelled)
        #expect(!gate.isActive)

        #expect(gate.begin(at: 400) == .sessionStarted)
        #expect(gate.cancel() == .cancelled)
        #expect(gate.cancel() == .none)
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

    private func arrivalObservation(
        coordinate: GeoPoint? = nil,
        timestamp: Date? = nil,
        accuracy: Double = 10,
        speed: Double = 0,
        speedAccuracy: Double = 1,
        monotonicTime: TimeInterval = 100
    ) -> ArrivalLocationObservation {
        ArrivalLocationObservation(
            coordinate: coordinate ?? validCoordinate,
            timestamp: timestamp ?? now,
            horizontalAccuracy: accuracy,
            speed: speed,
            speedAccuracy: speedAccuracy,
            monotonicTime: monotonicTime
        )
    }

    private func point(northMeters: Double) -> GeoPoint {
        let metersPerDegree = 6_371_000.0 * Double.pi / 180
        return GeoPoint(
            latitude: validCoordinate.latitude + northMeters / metersPerDegree,
            longitude: validCoordinate.longitude
        )
    }
}
