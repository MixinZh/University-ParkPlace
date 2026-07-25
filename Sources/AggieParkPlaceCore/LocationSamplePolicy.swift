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

struct ArrivalLocationObservation: Equatable, Sendable {
    let coordinate: GeoPoint
    let timestamp: Date
    let horizontalAccuracy: Double
    let speed: Double
    let speedAccuracy: Double
    let monotonicTime: TimeInterval
}

enum ArrivalObservationRejection: String, Equatable, Sendable {
    case stale
    case futureDated
    case invalidCoordinate
    case invalidTimestamp
    case invalidAccuracy
    case inaccurate
    case invalidSpeed
    case moving
    case invalidSpeedAccuracy
    case inaccurateSpeed
    case outsideParkingZone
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

    func evaluate<S: Sequence>(
        _ observation: ArrivalLocationObservation,
        now: Date,
        sites: S
    ) -> ArrivalObservationEvaluation where S.Element == ParkingSite {
        guard observation.coordinate.latitude.isFinite,
              observation.coordinate.longitude.isFinite,
              observation.coordinate.isValid else {
            return .rejected(.invalidCoordinate)
        }
        guard observation.timestamp.timeIntervalSinceReferenceDate.isFinite,
              now.timeIntervalSinceReferenceDate.isFinite,
              observation.monotonicTime.isFinite,
              observation.monotonicTime >= 0 else {
            return .rejected(.invalidTimestamp)
        }
        guard observation.horizontalAccuracy.isFinite,
              observation.horizontalAccuracy > 0 else {
            return .rejected(.invalidAccuracy)
        }
        guard observation.horizontalAccuracy <= maxHorizontalAccuracy else {
            return .rejected(.inaccurate)
        }

        let age = now.timeIntervalSince(observation.timestamp)
        guard age.isFinite else { return .rejected(.invalidTimestamp) }
        guard age >= 0 else { return .rejected(.futureDated) }
        guard age <= maxAge else { return .rejected(.stale) }

        guard observation.speed.isFinite, observation.speed >= 0 else {
            return .rejected(.invalidSpeed)
        }
        guard observation.speedAccuracy.isFinite, observation.speedAccuracy >= 0 else {
            return .rejected(.invalidSpeedAccuracy)
        }
        guard observation.speedAccuracy <= maxSpeedAccuracy else {
            return .rejected(.inaccurateSpeed)
        }
        guard observation.speed <= maxSpeed else { return .rejected(.moving) }

        let nearest = sites.compactMap { site -> (site: ParkingSite, distance: Double)? in
            guard site.coordinate.latitude.isFinite,
                  site.coordinate.longitude.isFinite,
                  site.coordinate.isValid else { return nil }
            let distance = ParkingCoveragePlanner.distanceMeters(
                from: observation.coordinate,
                to: site.coordinate
            )
            let boundaryTolerance = 0.000_001
            guard distance.isFinite, distance <= siteRadius + boundaryTolerance else { return nil }
            return (site, distance)
        }.min { lhs, rhs in
            if lhs.distance != rhs.distance {
                return lhs.distance < rhs.distance
            }
            return lhs.site.id < rhs.site.id
        }

        guard let nearest else { return .rejected(.outsideParkingZone) }
        return .eligible(siteID: nearest.site.id)
    }
}

enum ArrivalConfirmationResetReason: String, Equatable, Sendable {
    case movement
    case locationQuality
    case sampleGap
    case displacement
    case siteChanged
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
    private struct StationaryWindow: Equatable, Sendable {
        var siteID: String
        var origin: GeoPoint
        var startedAt: TimeInterval
        var lastObservationAt: TimeInterval
        var sampleCount: Int
    }

    private var sessionStartedAt: TimeInterval?
    private var stationaryWindow: StationaryWindow?
    private let policy: ArrivalConfirmationPolicy
    private let confirmationDuration: TimeInterval
    private let sessionDuration: TimeInterval
    private let maximumSampleGap: TimeInterval
    private let maximumDisplacement: Double
    private let minimumSamples: Int

    var isActive: Bool { sessionStartedAt != nil }

    init(
        policy: ArrivalConfirmationPolicy = .parking,
        confirmationDuration: TimeInterval = 20,
        sessionDuration: TimeInterval = 90,
        maximumSampleGap: TimeInterval = 10,
        maximumDisplacement: Double = 25,
        minimumSamples: Int = 3
    ) {
        self.policy = policy
        self.confirmationDuration = confirmationDuration
        self.sessionDuration = sessionDuration
        self.maximumSampleGap = maximumSampleGap
        self.maximumDisplacement = maximumDisplacement
        self.minimumSamples = minimumSamples
    }

    mutating func begin(at monotonicTime: TimeInterval) -> ArrivalConfirmationTransition {
        guard sessionStartedAt == nil else { return .none }
        guard monotonicTime.isFinite, monotonicTime >= 0 else { return .cancelled }
        sessionStartedAt = monotonicTime
        stationaryWindow = nil
        return .sessionStarted
    }

    mutating func observe<S: Sequence>(
        _ observation: ArrivalLocationObservation,
        now: Date,
        sites: S
    ) -> ArrivalConfirmationTransition where S.Element == ParkingSite {
        guard let sessionStartedAt else { return .none }
        guard observation.monotonicTime.isFinite,
              observation.monotonicTime >= sessionStartedAt else {
            clear()
            return .cancelled
        }
        guard observation.monotonicTime - sessionStartedAt < sessionDuration else {
            clear()
            return .timedOut
        }

        switch policy.evaluate(observation, now: now, sites: sites) {
        case .rejected(.invalidSpeed), .rejected(.invalidSpeedAccuracy):
            return .waitingForQuality

        case .rejected(.moving):
            stationaryWindow = nil
            return .stationaryWindowReset(.movement)

        case .rejected:
            let hadWindow = stationaryWindow != nil
            stationaryWindow = nil
            return hadWindow ? .stationaryWindowReset(.locationQuality) : .waitingForQuality

        case .eligible(let siteID):
            return acceptEligible(observation, siteID: siteID)
        }
    }

    mutating func expire(at monotonicTime: TimeInterval) -> ArrivalConfirmationTransition {
        guard let sessionStartedAt else { return .none }
        guard monotonicTime.isFinite, monotonicTime >= sessionStartedAt else {
            clear()
            return .cancelled
        }
        guard monotonicTime - sessionStartedAt < sessionDuration else {
            clear()
            return .timedOut
        }
        return .none
    }

    mutating func cancel() -> ArrivalConfirmationTransition {
        guard isActive else { return .none }
        clear()
        return .cancelled
    }

    private mutating func acceptEligible(
        _ observation: ArrivalLocationObservation,
        siteID: String
    ) -> ArrivalConfirmationTransition {
        guard var window = stationaryWindow else {
            stationaryWindow = makeWindow(from: observation, siteID: siteID)
            return .stationaryWindowStarted
        }

        guard observation.monotonicTime >= window.lastObservationAt else {
            clear()
            return .cancelled
        }
        guard observation.monotonicTime > window.lastObservationAt else { return .none }

        guard siteID == window.siteID else {
            stationaryWindow = makeWindow(from: observation, siteID: siteID)
            return .stationaryWindowReset(.siteChanged)
        }
        guard observation.monotonicTime - window.lastObservationAt <= maximumSampleGap else {
            stationaryWindow = makeWindow(from: observation, siteID: siteID)
            return .stationaryWindowReset(.sampleGap)
        }

        let displacement = ParkingCoveragePlanner.distanceMeters(
            from: window.origin,
            to: observation.coordinate
        )
        guard displacement.isFinite, displacement <= maximumDisplacement else {
            stationaryWindow = makeWindow(from: observation, siteID: siteID)
            return .stationaryWindowReset(.displacement)
        }

        window.lastObservationAt = observation.monotonicTime
        window.sampleCount += 1
        if observation.monotonicTime - window.startedAt >= confirmationDuration,
           window.sampleCount >= minimumSamples {
            clear()
            return .confirmed
        }
        stationaryWindow = window
        return .none
    }

    private func makeWindow(
        from observation: ArrivalLocationObservation,
        siteID: String
    ) -> StationaryWindow {
        StationaryWindow(
            siteID: siteID,
            origin: observation.coordinate,
            startedAt: observation.monotonicTime,
            lastObservationAt: observation.monotonicTime,
            sampleCount: 1
        )
    }

    private mutating func clear() {
        sessionStartedAt = nil
        stationaryWindow = nil
    }
}
