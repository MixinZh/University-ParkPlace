import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("EnforcementSnapshotReducerTests", .serialized)
struct EnforcementSnapshotReducerTests {
    private let now = Date(timeIntervalSince1970: 1_784_905_200)
    private let campus = GeoPoint(latitude: 38.5382, longitude: -121.7617)

    @Test
    func cacheAndFirstServerSnapshotsSuppressAlertsWithoutCachePriming() {
        var reducer = makeReducer()
        let cached = makeReport(id: "cached", metersEast: 100)
        let cacheResult = reducer.consume(
            input(reports: [cached], added: [cached], cache: true),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(cacheResult.nearbyAlertCount == 0)

        let firstServer = makeReport(id: "first-server", metersEast: 100)
        let firstResult = reducer.consume(
            input(reports: [cached, firstServer], added: [firstServer]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(firstResult.nearbyAlertCount == 0)

        let later = makeReport(id: "later", metersEast: 100)
        let laterResult = reducer.consume(
            input(reports: [cached, firstServer, later], added: [later]),
            now: now.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(laterResult.nearbyAlertCount == 1)
    }

    @Test
    func firstServerSnapshotRecordsEveryFullSnapshotIDNotOnlyAddedChanges() {
        var reducer = makeReducer()
        let report = makeReport(id: "full-only", metersEast: 100)
        let first = reducer.consume(
            input(reports: [report], added: []),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(first.nearbyAlertCount == 0)
        #expect(reducer.seenKeyCount == 1)

        let replay = reducer.consume(
            input(reports: [report], added: [report]),
            now: now.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(replay.nearbyAlertCount == 0)
    }

    @Test
    func newListenerGenerationResetsOnlyPrimingAndPreservesSeenAndCooldown() {
        var reducer = primedReducer()
        let prior = makeReport(id: "prior", metersEast: 100)
        let priorResult = reducer.consume(
            input(reports: [prior], added: [prior]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(priorResult.nearbyAlertCount == 1)

        reducer.beginListenerGeneration()
        let replacement = makeReport(id: "replacement", metersEast: 100)
        let replacementFirst = reducer.consume(
            input(reports: [prior, replacement], added: [replacement]),
            now: now.addingTimeInterval(10),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(replacementFirst.nearbyAlertCount == 0)

        let duringCooldown = makeReport(
            id: "during-cooldown",
            metersEast: 100,
            timestamp: now.addingTimeInterval(20)
        )
        let suppressed = reducer.consume(
            input(reports: [duringCooldown], added: [duringCooldown]),
            now: now.addingTimeInterval(20),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(suppressed.nearbyAlertCount == 0)

        let boundary = makeReport(
            id: "boundary",
            metersEast: 100,
            timestamp: now.addingTimeInterval(120)
        )
        let allowed = reducer.consume(
            input(reports: [boundary], added: [boundary]),
            now: now.addingTimeInterval(120),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(allowed.nearbyAlertCount == 1)

        let priorReplay = reducer.consume(
            input(reports: [prior], added: [prior]),
            now: now.addingTimeInterval(121),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(priorReplay.nearbyAlertCount == 0)
    }

    @Test
    func nonemptyIDsAreConsumedBeforeEveryEligibilityFilter() {
        var reducer = primedReducer()
        let initiallyIneligible = [
            makeReport(id: "own", metersEast: 100, reporterID: "me"),
            makeReport(
                id: "expired",
                metersEast: 100,
                timestamp: now.addingTimeInterval(-1_801)
            ),
            makeReport(id: "outside", metersEast: 3_000),
            makeReport(
                id: "invalid-coordinate",
                coordinate: GeoPoint(latitude: .nan, longitude: -121.75)
            )
        ]
        let first = reducer.consume(
            input(reports: initiallyIneligible, added: initiallyIneligible),
            now: now,
            localReporterID: "me",
            userCoordinate: nil
        )
        #expect(first.nearbyAlertCount == 0)
        #expect(reducer.seenKeyCount == 4)

        let repaired = initiallyIneligible.map {
            makeReport(id: $0.id, metersEast: 100, timestamp: now.addingTimeInterval(1))
        }
        let replay = reducer.consume(
            input(reports: repaired, added: repaired),
            now: now.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(replay.nearbyAlertCount == 0)
        #expect(replay.visibleReports.count == 4)
    }

    @Test
    func missingLocalReporterIdentityFailsClosedButStillConsumesAddedIDs() {
        var reducer = primedReducer()
        let report = makeReport(id: "identity-unavailable", metersEast: 100)
        let unavailable = reducer.consume(
            input(reports: [report], added: [report]),
            now: now,
            localReporterID: "",
            userCoordinate: campus
        )
        #expect(unavailable.visibleReports.isEmpty)
        #expect(unavailable.nearbyAlertCount == 0)
        #expect(reducer.seenKeyCount == 1)

        let replay = reducer.consume(
            input(reports: [report], added: [report]),
            now: now.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(replay.nearbyAlertCount == 0)
    }

    @Test
    func exactDuplicatesCountOnceAndConflictingOrEmptyIDsFailClosedInAnyOrder() {
        let duplicate = makeReport(id: "duplicate", metersEast: 100)
        let conflictA = makeReport(id: "conflict", metersEast: 100)
        let conflictB = makeReport(id: "conflict", metersEast: 200)
        let empty = makeReport(id: "", metersEast: 100)
        let reports = [duplicate, conflictA, duplicate, empty, conflictB]

        var forward = primedReducer()
        let forwardResult = forward.consume(
            input(reports: reports, added: reports),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(forwardResult.visibleReports.map(\.id) == ["duplicate"])
        #expect(forwardResult.nearbyAlertCount == 1)
        #expect(forward.seenKeyCount == 2)

        var reversed = primedReducer()
        let reverseResult = reversed.consume(
            input(reports: reports.reversed(), added: reports.reversed()),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(reverseResult == forwardResult)
    }

    @Test
    func addedChangeAbsentFromFullSnapshotFailsClosedButIsStillConsumed() {
        var reducer = primedReducer()
        let report = makeReport(id: "orphan-change", metersEast: 100)
        let orphan = reducer.consume(
            input(reports: [], added: [report]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(orphan.visibleReports.isEmpty)
        #expect(orphan.nearbyAlertCount == 0)
        #expect(reducer.seenKeyCount == 1)

        let replay = reducer.consume(
            input(reports: [report], added: [report]),
            now: now.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(replay.nearbyAlertCount == 0)
    }

    @Test
    func campusFeedAndUserRelativeAlertGeometryRemainSeparate() {
        var farUserReducer = primedReducer()
        let campusNear = makeReport(id: "campus-near", metersEast: 100)
        let farUser = makeCoordinate(metersEast: 10_000)
        let farUserResult = farUserReducer.consume(
            input(reports: [campusNear], added: [campusNear]),
            now: now,
            localReporterID: "me",
            userCoordinate: farUser
        )
        #expect(farUserResult.visibleReports == [campusNear])
        #expect(farUserResult.nearbyAlertCount == 0)

        var outsideReducer = primedReducer()
        let outside = makeReport(id: "outside", metersEast: 3_000)
        let outsideResult = outsideReducer.consume(
            input(reports: [outside], added: [outside]),
            now: now,
            localReporterID: "me",
            userCoordinate: outside.coordinate
        )
        #expect(outsideResult.visibleReports.isEmpty)
        #expect(outsideResult.nearbyAlertCount == 0)
    }

    @Test
    func campusAndUserDistanceBoundariesAreInclusiveAndFinite() {
        let report = makeReport(id: "edge", metersEast: 100)
        let exactDistance = ParkingCoveragePlanner.distanceMeters(
            from: campus,
            to: report.coordinate
        )
        var inclusive = primedReducer(
            campusRadiusMeters: exactDistance,
            alertRadiusMeters: exactDistance
        )
        let included = inclusive.consume(
            input(reports: [report], added: [report]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(included.visibleReports == [report])
        #expect(included.nearbyAlertCount == 1)

        var exclusive = primedReducer(
            campusRadiusMeters: exactDistance.nextDown,
            alertRadiusMeters: exactDistance.nextDown
        )
        let excluded = exclusive.consume(
            input(reports: [report], added: [report]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(excluded.visibleReports.isEmpty)
        #expect(excluded.nearbyAlertCount == 0)
    }

    @Test
    func reportAgeUsesExactElapsedBoundaryAndRejectsFutureDates() {
        var reducer = primedReducer()
        let exact = makeReport(
            id: "exact-age",
            metersEast: 100,
            timestamp: now.addingTimeInterval(-1_800)
        )
        let old = makeReport(
            id: "too-old",
            metersEast: 100,
            timestamp: now.addingTimeInterval(-1_800.001)
        )
        let future = makeReport(
            id: "future",
            metersEast: 100,
            timestamp: now.addingTimeInterval(0.001)
        )
        let result = reducer.consume(
            input(reports: [future, old, exact], added: [future, old, exact]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(result.visibleReports == [exact])
        #expect(result.nearbyAlertCount == 1)
    }

    @Test
    func reportAgeUsesAbsoluteSecondsAcrossDaylightSavingFallback() throws {
        let formatter = ISO8601DateFormatter()
        let fallbackNow = try #require(
            formatter.date(from: "2026-11-01T01:15:00-08:00")
        )
        let exactTimestamp = fallbackNow.addingTimeInterval(-1_800)
        var reducer = primedReducer(at: fallbackNow)
        let report = makeReport(
            id: "dst",
            metersEast: 100,
            timestamp: exactTimestamp
        )
        let result = reducer.consume(
            input(reports: [report], added: [report]),
            now: fallbackNow,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(result.visibleReports == [report])
        #expect(result.nearbyAlertCount == 1)
    }

    @Test
    func alertCooldownIsExclusiveBeforeAndInclusiveAtOneHundredTwentySeconds() {
        var reducer = primedReducer()
        let first = makeReport(id: "first", metersEast: 100)
        let firstResult = reducer.consume(
            input(reports: [first], added: [first]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(firstResult.nearbyAlertCount == 1)

        let earlyDate = now.addingTimeInterval(119.999)
        let early = makeReport(id: "early", metersEast: 100, timestamp: earlyDate)
        let earlyResult = reducer.consume(
            input(reports: [early], added: [early]),
            now: earlyDate,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(earlyResult.nearbyAlertCount == 0)

        let boundaryDate = now.addingTimeInterval(120)
        let boundary = makeReport(
            id: "boundary",
            metersEast: 100,
            timestamp: boundaryDate
        )
        let boundaryResult = reducer.consume(
            input(reports: [boundary], added: [boundary]),
            now: boundaryDate,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(boundaryResult.nearbyAlertCount == 1)

        let replay = reducer.consume(
            input(reports: [early], added: [early]),
            now: boundaryDate.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(replay.nearbyAlertCount == 0)
    }

    @Test
    func backwardClockCorrectionRebasesCooldownWithoutAllowingImmediateAlert() {
        var reducer = primedReducer()
        let first = makeReport(id: "first", metersEast: 100)
        let firstResult = reducer.consume(
            input(reports: [first], added: [first]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(firstResult.nearbyAlertCount == 1)

        let rollback = now.addingTimeInterval(-600)
        let duringRollback = makeReport(
            id: "rollback",
            metersEast: 100,
            timestamp: rollback
        )
        let rollbackResult = reducer.consume(
            input(reports: [duringRollback], added: [duringRollback]),
            now: rollback,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(rollbackResult.nearbyAlertCount == 0)

        let earlyDate = rollback.addingTimeInterval(119.999)
        let early = makeReport(
            id: "rollback-early",
            metersEast: 100,
            timestamp: earlyDate
        )
        let earlyResult = reducer.consume(
            input(reports: [early], added: [early]),
            now: earlyDate,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(earlyResult.nearbyAlertCount == 0)

        let boundaryDate = rollback.addingTimeInterval(120)
        let boundary = makeReport(
            id: "rollback-boundary",
            metersEast: 100,
            timestamp: boundaryDate
        )
        let boundaryResult = reducer.consume(
            input(reports: [boundary], added: [boundary]),
            now: boundaryDate,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(boundaryResult.nearbyAlertCount == 1)
    }

    @Test
    func seenRetentionUsesLocalObservationTimeAndExactPruneBoundary() {
        var reducer = makeReducer()
        let expired = makeReport(
            id: "observed-now",
            metersEast: 100,
            timestamp: now.addingTimeInterval(-10_000)
        )
        _ = reducer.consume(
            input(reports: [expired], added: [expired], cache: true),
            now: now,
            localReporterID: "me",
            userCoordinate: nil
        )
        #expect(reducer.seenKeyCount == 1)
        reducer.prune(at: now.addingTimeInterval(1_800))
        #expect(reducer.seenKeyCount == 1)
        reducer.prune(at: now.addingTimeInterval(1_800.001))
        #expect(reducer.seenKeyCount == 0)

        _ = reducer.consume(
            input(reports: [expired], added: [], cache: true),
            now: now,
            localReporterID: "me",
            userCoordinate: nil
        )
        _ = reducer.consume(
            input(reports: [expired], added: [], cache: true),
            now: now.addingTimeInterval(1_000),
            localReporterID: "me",
            userCoordinate: nil
        )
        reducer.prune(at: now.addingTimeInterval(1_800.001))
        #expect(reducer.seenKeyCount == 1)
        reducer.prune(at: now.addingTimeInterval(2_800.001))
        #expect(reducer.seenKeyCount == 0)
    }

    @Test
    func backwardClockCorrectionRebasesFutureSeenObservations() {
        var reducer = makeReducer()
        let report = makeReport(id: "future-observation", metersEast: 100)
        _ = reducer.consume(
            input(reports: [report], added: [report], cache: true),
            now: now,
            localReporterID: "me",
            userCoordinate: nil
        )
        let rollback = now.addingTimeInterval(-600)
        reducer.prune(at: rollback)
        #expect(reducer.seenKeyCount == 1)
        reducer.prune(at: rollback.addingTimeInterval(1_800))
        #expect(reducer.seenKeyCount == 1)
        reducer.prune(at: rollback.addingTimeInterval(1_800.001))
        #expect(reducer.seenKeyCount == 0)
    }

    @Test
    func invalidRecordFieldsNeverReachFeedOrAlertAndOnlyValidIDsAreRetained() {
        var reducer = primedReducer()
        let invalid = [
            makeReport(
                id: "bad-coordinate",
                coordinate: GeoPoint(latitude: .infinity, longitude: -121.75)
            ),
            makeReport(
                id: "bad-date",
                metersEast: 100,
                timestamp: Date(timeIntervalSince1970: .nan)
            ),
            makeReport(id: "bad-reporter", metersEast: 100, reporterID: ""),
            makeReport(id: "   ", metersEast: 100),
            makeReport(id: "path/segment", metersEast: 100),
            makeReport(id: String(repeating: "x", count: 257), metersEast: 100)
        ]
        let result = reducer.consume(
            input(reports: invalid, added: invalid),
            now: now,
            localReporterID: "me",
            userCoordinate: GeoPoint(latitude: .nan, longitude: -121.75)
        )
        #expect(result.visibleReports.isEmpty)
        #expect(result.nearbyAlertCount == 0)
        #expect(reducer.seenKeyCount == 3)
    }

    @Test
    func seenKeyCapacityBoundsRetentionAndOverflowFailsClosedUntilExpiry() {
        var reducer = primedReducer()
        let reports = (0...EnforcementSnapshotReducer.maximumSeenKeyCount).map { index in
            makeReport(id: String(format: "id-%04d", index), metersEast: 100)
        }
        let overflow = reports.last!

        let cached = reducer.consume(
            input(reports: reports, added: reports, cache: true),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(cached.nearbyAlertCount == 0)
        #expect(
            reducer.seenKeyCount == EnforcementSnapshotReducer.maximumSeenKeyCount
        )

        let replay = reducer.consume(
            input(reports: [overflow], added: [overflow]),
            now: now.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(replay.visibleReports == [overflow])
        #expect(replay.nearbyAlertCount == 0)
        #expect(
            reducer.seenKeyCount == EnforcementSnapshotReducer.maximumSeenKeyCount
        )

        let afterExpiry = now.addingTimeInterval(1_800.001)
        let freshOverflow = makeReport(
            id: overflow.id,
            metersEast: 100,
            timestamp: afterExpiry
        )
        let admitted = reducer.consume(
            input(reports: [freshOverflow], added: [freshOverflow]),
            now: afterExpiry,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(admitted.visibleReports == [freshOverflow])
        #expect(admitted.nearbyAlertCount == 1)
        #expect(reducer.seenKeyCount == 1)
    }

    @Test
    func coordinatorPresentsOnePositiveAggregateAndNeverPresentsZero() {
        let presenter = FakeEnforcementAlertPresenter()
        var coordinator = EnforcementSnapshotCoordinator(
            reducer: makeReducer(),
            presenter: presenter
        )
        _ = coordinator.consume(
            input(reports: [], added: []),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )

        let reports = [
            makeReport(id: "a", metersEast: 100),
            makeReport(id: "b", metersEast: 200),
            makeReport(id: "c", metersEast: 300)
        ]
        let positive = coordinator.consume(
            input(reports: reports, added: reports + [reports[0]]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(positive.nearbyAlertCount == 3)
        #expect(presenter.counts == [3])

        _ = coordinator.consume(
            input(reports: reports, added: reports),
            now: now.addingTimeInterval(1),
            localReporterID: "me",
            userCoordinate: campus
        )
        let own = makeReport(id: "own", metersEast: 100, reporterID: "me")
        _ = coordinator.consume(
            input(reports: [own], added: [own], cache: true),
            now: now.addingTimeInterval(2),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(presenter.counts == [3])
    }

    @Test
    func invalidConfigurationAndInvalidNowFailClosedWithoutStateMutation() {
        let invalidReducers = [
            makeReducer(campusCenter: GeoPoint(latitude: .nan, longitude: 0)),
            makeReducer(campusRadiusMeters: 0),
            makeReducer(alertRadiusMeters: .infinity),
            makeReducer(reportMaxAge: -1),
            makeReducer(alertCooldown: .nan)
        ]
        let report = makeReport(id: "report", metersEast: 100)
        for initial in invalidReducers {
            var reducer = initial
            let result = reducer.consume(
                input(reports: [report], added: [report]),
                now: now,
                localReporterID: "me",
                userCoordinate: campus
            )
            #expect(result.visibleReports.isEmpty)
            #expect(result.nearbyAlertCount == 0)
            #expect(reducer.seenKeyCount == 0)
        }

        var reducer = makeReducer()
        let invalidNow = reducer.consume(
            input(reports: [report], added: [report]),
            now: Date(timeIntervalSince1970: .infinity),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(invalidNow.visibleReports.isEmpty)
        #expect(invalidNow.nearbyAlertCount == 0)
        #expect(reducer.seenKeyCount == 0)
        reducer.prune(at: Date(timeIntervalSince1970: .nan))
        #expect(reducer.seenKeyCount == 0)
    }

    @Test
    func productionInitializerLocksCampusAgeAndCooldownPolicy() {
        var reducer = EnforcementSnapshotReducer(campusCenter: campus)
        _ = reducer.consume(
            input(reports: [], added: []),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )

        let first = makeReport(id: "first", metersEast: 100)
        let firstResult = reducer.consume(
            input(reports: [first], added: [first]),
            now: now,
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(firstResult.nearbyAlertCount == 1)

        let outside = makeReport(
            id: "outside",
            metersEast: 2_100,
            timestamp: now.addingTimeInterval(120)
        )
        let outsideResult = reducer.consume(
            input(reports: [outside], added: [outside]),
            now: now.addingTimeInterval(120),
            localReporterID: "me",
            userCoordinate: outside.coordinate
        )
        #expect(outsideResult.visibleReports.isEmpty)
        #expect(outsideResult.nearbyAlertCount == 0)

        let exactAge = makeReport(
            id: "exact-age",
            metersEast: 100,
            timestamp: now.addingTimeInterval(-1_680)
        )
        let exactAgeResult = reducer.consume(
            input(reports: [exactAge], added: [exactAge]),
            now: now.addingTimeInterval(120),
            localReporterID: "me",
            userCoordinate: campus
        )
        #expect(exactAgeResult.visibleReports == [exactAge])
        #expect(exactAgeResult.nearbyAlertCount == 1)
    }

    private func input<S1: Sequence, S2: Sequence>(
        reports: S1,
        added: S2,
        cache: Bool = false
    ) -> EnforcementSnapshotInput
    where S1.Element == EnforcementReportRecord,
          S2.Element == EnforcementReportRecord {
        EnforcementSnapshotInput(
            reports: Array(reports),
            addedReports: Array(added),
            isFromCache: cache
        )
    }

    private func makeReducer(
        campusCenter: GeoPoint? = nil,
        campusRadiusMeters: Double = 2_000,
        alertRadiusMeters: Double = 2_000,
        reportMaxAge: TimeInterval = 1_800,
        alertCooldown: TimeInterval = 120
    ) -> EnforcementSnapshotReducer {
        EnforcementSnapshotReducer(
            campusCenter: campusCenter ?? campus,
            campusRadiusMeters: campusRadiusMeters,
            alertRadiusMeters: alertRadiusMeters,
            reportMaxAge: reportMaxAge,
            alertCooldown: alertCooldown
        )
    }

    private func primedReducer(
        at date: Date? = nil,
        campusRadiusMeters: Double = 2_000,
        alertRadiusMeters: Double = 2_000
    ) -> EnforcementSnapshotReducer {
        var reducer = makeReducer(
            campusRadiusMeters: campusRadiusMeters,
            alertRadiusMeters: alertRadiusMeters
        )
        _ = reducer.consume(
            input(reports: [], added: []),
            now: date ?? now,
            localReporterID: "me",
            userCoordinate: campus
        )
        return reducer
    }

    private func makeReport(
        id: String,
        metersEast: Double? = nil,
        coordinate: GeoPoint? = nil,
        timestamp: Date? = nil,
        reporterID: String = "someone-else"
    ) -> EnforcementReportRecord {
        EnforcementReportRecord(
            id: id,
            coordinate: coordinate ?? makeCoordinate(metersEast: metersEast ?? 100),
            timestamp: timestamp ?? now,
            reporterID: reporterID
        )
    }

    private func makeCoordinate(metersEast: Double) -> GeoPoint {
        let metersPerLongitudeDegree = 111_320
            * cos(campus.latitude * .pi / 180)
        return GeoPoint(
            latitude: campus.latitude,
            longitude: campus.longitude + metersEast / metersPerLongitudeDegree
        )
    }
}

private final class FakeEnforcementAlertPresenter: EnforcementAlertPresenting {
    private(set) var counts: [Int] = []

    func notifyEnforcementReport(count: Int) {
        counts.append(count)
    }
}
