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
        let sites = canonicalSites(from: input)
        guard radiusMeters.isFinite, radiusMeters > 0, budget > 0 else {
            return ParkingCoveragePlan(anchors: [], uncovered: sites)
        }

        let plannableSites = sites.filter { isPlannable($0.coordinate) }
        let invalidSites = sites.filter { !isPlannable($0.coordinate) }
        var uncovered = plannableSites
        var anchors: [ParkingSite] = []

        while !uncovered.isEmpty && anchors.count < budget {
            let remainingCandidates = plannableSites.filter { !anchors.contains($0) }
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
            uncovered = uncovered.filter {
                distanceMeters(from: winner.coordinate, to: $0.coordinate) > radiusMeters
            }
        }

        return ParkingCoveragePlan(
            anchors: anchors,
            uncovered: (uncovered + invalidSites).sorted(by: stableOrder)
        )
    }

    static func distanceMeters(from lhs: GeoPoint, to rhs: GeoPoint) -> Double {
        guard isPlannable(lhs), isPlannable(rhs) else { return .infinity }

        let earthRadius = 6_371_000.0
        let degreesToRadians = Double.pi / 180
        let lat1 = lhs.latitude * degreesToRadians
        let lat2 = rhs.latitude * degreesToRadians
        let deltaLatitude = (rhs.latitude - lhs.latitude) * degreesToRadians
        let deltaLongitude = (rhs.longitude - lhs.longitude) * degreesToRadians
        let a = sin(deltaLatitude / 2) * sin(deltaLatitude / 2)
            + cos(lat1) * cos(lat2)
            * sin(deltaLongitude / 2) * sin(deltaLongitude / 2)
        let clampedA = min(1, max(0, a))
        return earthRadius * 2 * atan2(sqrt(clampedA), sqrt(1 - clampedA))
    }

    private static func canonicalSites<S: Sequence>(from input: S) -> [ParkingSite]
    where S.Element == ParkingSite {
        var sitesByID: [String: ParkingSite] = [:]
        for site in input {
            guard let current = sitesByID[site.id] else {
                sitesByID[site.id] = site
                continue
            }
            if stableOrder(site, current) {
                sitesByID[site.id] = site
            }
        }
        return sitesByID.values.sorted(by: stableOrder)
    }

    private static func isPlannable(_ coordinate: GeoPoint) -> Bool {
        coordinate.latitude.isFinite
            && coordinate.longitude.isFinite
            && coordinate.isValid
    }

    private static func stableOrder(_ lhs: ParkingSite, _ rhs: ParkingSite) -> Bool {
        if lhs.id != rhs.id { return lhs.id < rhs.id }
        let lhsIsPlannable = isPlannable(lhs.coordinate)
        let rhsIsPlannable = isPlannable(rhs.coordinate)
        if lhsIsPlannable != rhsIsPlannable { return lhsIsPlannable }

        let latitudeOrder = compare(lhs.coordinate.latitude, rhs.coordinate.latitude)
        if latitudeOrder != 0 { return latitudeOrder < 0 }
        let longitudeOrder = compare(lhs.coordinate.longitude, rhs.coordinate.longitude)
        if longitudeOrder != 0 { return longitudeOrder < 0 }
        return lhs.name < rhs.name
    }

    private static func compare(_ lhs: Double, _ rhs: Double) -> Int {
        if lhs.bitPattern == rhs.bitPattern { return 0 }
        if lhs.isNaN || rhs.isNaN {
            if lhs.isNaN != rhs.isNaN { return lhs.isNaN ? 1 : -1 }
            return lhs.bitPattern < rhs.bitPattern ? -1 : 1
        }
        if lhs < rhs { return -1 }
        if lhs > rhs { return 1 }
        return lhs.bitPattern < rhs.bitPattern ? -1 : 1
    }
}
