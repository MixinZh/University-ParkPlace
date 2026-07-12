import Foundation

enum RegionRole: String, Codable, Equatable, Hashable, Sendable {
    case sentinel
    case persistentLot
    case dynamicLot
}

struct RegionDescriptor: Codable, Equatable, Hashable, Sendable {
    let id: String
    let center: GeoPoint
    let radius: Double
    let notifyOnEntry: Bool
    let notifyOnExit: Bool
    let role: RegionRole
}

struct RegionReconciliation: Equatable, Sendable {
    let stops: [String]
    let starts: [RegionDescriptor]
}

enum RegionIdentifierClassifier {
    static func role(for identifier: String) -> RegionRole? {
        if identifier == "campus.sentinel" { return .sentinel }
        if identifier.hasPrefix("parking.v2."), identifier.count > "parking.v2.".count {
            return .persistentLot
        }
        if identifier.hasPrefix("parking.dynamic."),
           identifier.count > "parking.dynamic.".count {
            return .dynamicLot
        }
        return nil
    }
}

enum RegionRadiusPolicy {
    static let preferredLotRadius = 250.0
    static let preferredSentinelRadius = 2_500.0

    static func effectiveLotRadius(deviceMaximum: Double) -> Double {
        effectiveRadius(preferred: preferredLotRadius, deviceMaximum: deviceMaximum)
    }

    static func effectiveSentinelRadius(deviceMaximum: Double) -> Double {
        effectiveRadius(preferred: preferredSentinelRadius, deviceMaximum: deviceMaximum)
    }

    static func maximumEffectiveRadius(deviceMaximum: Double) -> Double {
        max(
            effectiveLotRadius(deviceMaximum: deviceMaximum),
            effectiveSentinelRadius(deviceMaximum: deviceMaximum)
        )
    }

    private static func effectiveRadius(preferred: Double, deviceMaximum: Double) -> Double {
        guard deviceMaximum.isFinite, deviceMaximum > 0 else { return preferred }
        return min(preferred, deviceMaximum)
    }
}

enum RegionReconciler {
    static func reconcile(
        existing: [RegionDescriptor],
        desired: [RegionDescriptor]
    ) -> RegionReconciliation {
        let existingGroups = Dictionary(grouping: existing, by: \.id)
        let desiredByID = canonicalByID(desired.filter(isValid))

        let stops = existingGroups.keys.compactMap { id -> String? in
            guard let wanted = desiredByID[id],
                  let current = existingGroups[id],
                  current.count == 1,
                  current[0] == wanted else { return id }
            return nil
        }.sorted()

        let starts = desiredByID.values.filter { wanted in
            guard let current = existingGroups[wanted.id], current.count == 1 else {
                return true
            }
            return current[0] != wanted
        }.sorted(by: stableOrder)

        return RegionReconciliation(stops: stops, starts: starts)
    }

    fileprivate static func canonicalByID(_ descriptors: [RegionDescriptor]) -> [String: RegionDescriptor] {
        var result: [String: RegionDescriptor] = [:]
        for descriptor in descriptors {
            guard let current = result[descriptor.id] else {
                result[descriptor.id] = descriptor
                continue
            }
            if stableOrder(descriptor, current) {
                result[descriptor.id] = descriptor
            }
        }
        return result
    }

    fileprivate static func isValid(_ descriptor: RegionDescriptor) -> Bool {
        RegionIdentifierClassifier.role(for: descriptor.id) == descriptor.role
            && descriptor.center.latitude.isFinite
            && descriptor.center.longitude.isFinite
            && descriptor.center.isValid
            && descriptor.radius.isFinite
            && descriptor.radius > 0
    }

    fileprivate static func stableOrder(_ lhs: RegionDescriptor, _ rhs: RegionDescriptor) -> Bool {
        if lhs.id != rhs.id { return lhs.id < rhs.id }
        if lhs.role != rhs.role { return roleRank(lhs.role) < roleRank(rhs.role) }
        let latitudeOrder = compare(lhs.center.latitude, rhs.center.latitude)
        if latitudeOrder != 0 { return latitudeOrder < 0 }
        let longitudeOrder = compare(lhs.center.longitude, rhs.center.longitude)
        if longitudeOrder != 0 { return longitudeOrder < 0 }
        let radiusOrder = compare(lhs.radius, rhs.radius)
        if radiusOrder != 0 { return radiusOrder < 0 }
        if lhs.notifyOnEntry != rhs.notifyOnEntry { return !lhs.notifyOnEntry }
        if lhs.notifyOnExit != rhs.notifyOnExit { return !lhs.notifyOnExit }
        return false
    }

    private static func roleRank(_ role: RegionRole) -> Int {
        switch role {
        case .sentinel: return 0
        case .persistentLot: return 1
        case .dynamicLot: return 2
        }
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

enum RegionStateRequestPolicy {
    static func unchangedIDs(
        desired: [RegionDescriptor],
        reconciliation: RegionReconciliation,
        includeSentinel: Bool
    ) -> Set<String> {
        let desiredByID = RegionReconciler.canonicalByID(
            desired.filter(RegionReconciler.isValid)
        )
        let changedIDs = Set(reconciliation.stops)
            .union(reconciliation.starts.map(\.id))
        return Set(desiredByID.values.compactMap { descriptor in
            guard !changedIDs.contains(descriptor.id),
                  includeSentinel || descriptor.role != .sentinel else { return nil }
            return descriptor.id
        })
    }

    static func shouldRequestStartedRegion(
        _ started: RegionDescriptor,
        desired: [RegionDescriptor],
        active: [RegionDescriptor]
    ) -> Bool {
        guard RegionReconciler.isValid(started) else { return false }
        let desiredByID = RegionReconciler.canonicalByID(
            desired.filter(RegionReconciler.isValid)
        )
        guard desiredByID[started.id] == started else { return false }
        let activeWithSameID = active.filter { $0.id == started.id }
        return activeWithSameID.count == 1 && activeWithSameID[0] == started
    }
}

enum CoverageDisclosurePolicy {
    static let maximumPublishedNames = 5

    static func publishedNames(
        from names: [String],
        limit: Int = maximumPublishedNames
    ) -> [String] {
        Array(names.prefix(min(maximumPublishedNames, max(0, limit))))
    }
}

enum DesiredRegionSetBuilder {
    static func build(
        sentinel: RegionDescriptor,
        persistent: [RegionDescriptor],
        dynamic: [RegionDescriptor],
        maximumPersistent: Int = 16,
        maximumDynamic: Int = 3,
        limit: Int = 20
    ) -> [RegionDescriptor] {
        guard limit > 0 else { return [] }

        let sentinelCandidates = sentinel.role == .sentinel
            && RegionReconciler.isValid(sentinel)
            ? [sentinel]
            : []
        let persistentCandidates = canonical(
            persistent.filter {
                $0.role == .persistentLot && RegionReconciler.isValid($0)
            }
        ).prefix(min(16, max(0, maximumPersistent)))
        let dynamicCandidates = canonical(
            dynamic.filter {
                $0.role == .dynamicLot && RegionReconciler.isValid($0)
            }
        ).prefix(min(3, max(0, maximumDynamic)))

        var seen = Set<String>()
        var result: [RegionDescriptor] = []
        for descriptor in sentinelCandidates + Array(persistentCandidates) + Array(dynamicCandidates) {
            guard result.count < min(20, limit), seen.insert(descriptor.id).inserted else {
                continue
            }
            result.append(descriptor)
        }
        return result
    }

    private static func canonical(_ descriptors: [RegionDescriptor]) -> [RegionDescriptor] {
        RegionReconciler.canonicalByID(descriptors).values.sorted(by: RegionReconciler.stableOrder)
    }
}

enum DynamicRegionCandidateSelector {
    static func select(
        candidates: [ParkingSite],
        origin: GeoPoint,
        persistent: [RegionDescriptor],
        limit: Int = 3
    ) -> [ParkingSite] {
        guard origin.latitude.isFinite,
              origin.longitude.isFinite,
              origin.isValid,
              limit > 0 else { return [] }

        let sorted = candidates.filter { candidate in
            guard candidate.coordinate.latitude.isFinite,
                  candidate.coordinate.longitude.isFinite,
                  candidate.coordinate.isValid else { return false }
            return !persistent.contains { region in
                region.radius.isFinite
                    && region.radius > 0
                    && ParkingCoveragePlanner.distanceMeters(
                        from: region.center,
                        to: candidate.coordinate
                    ) <= region.radius
            }
        }.sorted { lhs, rhs in
            let lhsDistance = ParkingCoveragePlanner.distanceMeters(from: origin, to: lhs.coordinate)
            let rhsDistance = ParkingCoveragePlanner.distanceMeters(from: origin, to: rhs.coordinate)
            if lhsDistance != rhsDistance { return lhsDistance < rhsDistance }
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            if lhs.coordinate.latitude.bitPattern != rhs.coordinate.latitude.bitPattern {
                return lhs.coordinate.latitude.bitPattern < rhs.coordinate.latitude.bitPattern
            }
            return lhs.coordinate.longitude.bitPattern < rhs.coordinate.longitude.bitPattern
        }

        var seen = Set<String>()
        return Array(sorted.filter { seen.insert($0.id).inserted }.prefix(min(3, limit)))
    }
}
