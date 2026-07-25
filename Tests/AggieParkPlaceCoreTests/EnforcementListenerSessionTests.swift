import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("EnforcementListenerSessionTests", .serialized)
@MainActor
struct EnforcementListenerSessionTests {
    private let now = Date(timeIntervalSince1970: 2_000)
    private let campus = GeoPoint(latitude: 38.5382, longitude: -121.7617)

    @Test
    func staleSnapshotAndIssueCallbacksAreTotalNoOpsBeforeDependencyReads() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: campus)
        let presenter = ListenerAlertPresenter()
        let coordinator = makeCoordinator(
            clock: clock,
            location: location,
            presenter: presenter
        )
        let stale = coordinator.beginSession()
        _ = coordinator.beginSession()
        var publications = 0
        coordinator.onStateChange = { _ in publications += 1 }

        let snapshotAccepted = coordinator.consume(
            input(reports: [], added: []),
            generation: stale
        )
        let issueAccepted = coordinator.recordIssue(generation: stale)

        #expect(!snapshotAccepted)
        #expect(!issueAccepted)
        #expect(clock.readCount == 0)
        #expect(location.requestedDates.isEmpty)
        #expect(publications == 0)
        #expect(presenter.counts.isEmpty)
        #expect(coordinator.state == EnforcementFeedState())
    }

    @Test
    func acceptedSnapshotCapturesOneNowForFreshLocationAndPublishesOnMain() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: campus)
        let coordinator = makeCoordinator(clock: clock, location: location)
        let generation = coordinator.beginSession()
        var publicationWasMain = true
        coordinator.onStateChange = { _ in
            publicationWasMain = publicationWasMain && Thread.isMainThread
        }

        let accepted = coordinator.consume(
            input(reports: [], added: []),
            generation: generation
        )

        #expect(accepted)
        #expect(clock.readCount == 1)
        #expect(location.requestedDates == [now])
        #expect(publicationWasMain)
    }

    @Test
    func generationRechecksAfterClockBeforeReadingFreshLocation() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: campus)
        let coordinator = makeCoordinator(clock: clock, location: location)
        let stale = coordinator.beginSession()
        clock.onRead = { [weak coordinator] in
            _ = coordinator?.beginSession()
        }

        let accepted = coordinator.consume(
            input(reports: [], added: []),
            generation: stale
        )

        #expect(!accepted)
        #expect(clock.readCount == 1)
        #expect(location.requestedDates.isEmpty)
    }

    @Test
    func listenerIssueRetainsLastFeedAndCurrentSuccessClearsOnlyIssue() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: campus)
        let coordinator = makeCoordinator(clock: clock, location: location)
        let generation = coordinator.beginSession()
        let report = makeReport(id: "existing")
        _ = coordinator.consume(
            input(reports: [report], added: [report]),
            generation: generation
        )
        #expect(coordinator.state.recentReportCount == 1)
        #expect(coordinator.state.listenerIssue == nil)

        let issueAccepted = coordinator.recordIssue(generation: generation)
        #expect(issueAccepted)
        #expect(coordinator.state.recentReportCount == 1)
        #expect(coordinator.state.listenerIssue == .temporarilyUnavailable)

        clock.now = now.addingTimeInterval(0.5)
        _ = coordinator.refresh(generation: generation)
        #expect(coordinator.state.recentReportCount == 1)
        #expect(coordinator.state.listenerIssue == .temporarilyUnavailable)

        clock.now = now.addingTimeInterval(1)
        let successAccepted = coordinator.consume(
            input(reports: [report], added: []),
            generation: generation
        )
        #expect(successAccepted)
        #expect(coordinator.state.recentReportCount == 1)
        #expect(coordinator.state.listenerIssue == nil)
    }

    @Test
    func nilFreshLocationConsumesAddedIDWithoutDelayedAlert() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: nil)
        let presenter = ListenerAlertPresenter()
        let coordinator = makeCoordinator(
            clock: clock,
            location: location,
            presenter: presenter
        )
        let generation = coordinator.beginSession()
        _ = coordinator.consume(
            input(reports: [], added: []),
            generation: generation
        )
        let report = makeReport(id: "new")
        _ = coordinator.consume(
            input(reports: [report], added: [report]),
            generation: generation
        )
        #expect(presenter.counts.isEmpty)

        location.coordinate = campus
        clock.now = now.addingTimeInterval(1)
        _ = coordinator.consume(
            input(reports: [report], added: [report]),
            generation: generation
        )
        #expect(presenter.counts.isEmpty)
        #expect(coordinator.state.recentReportCount == 1)
    }

    @Test
    func cacheAndFirstServerReplayNeverAlertButOneLaterAggregateDoes() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: campus)
        let presenter = ListenerAlertPresenter()
        let coordinator = makeCoordinator(
            clock: clock,
            location: location,
            presenter: presenter
        )
        let generation = coordinator.beginSession()
        let cached = makeReport(id: "cached")
        _ = coordinator.consume(
            input(reports: [cached], added: [cached], cache: true),
            generation: generation
        )
        let backlog = makeReport(id: "backlog")
        _ = coordinator.consume(
            input(reports: [cached, backlog], added: [backlog]),
            generation: generation
        )
        #expect(presenter.counts.isEmpty)

        let later = [makeReport(id: "a"), makeReport(id: "b")]
        clock.now = now.addingTimeInterval(1)
        _ = coordinator.consume(
            input(
                reports: [cached, backlog] + later,
                added: later + [later[0]]
            ),
            generation: generation
        )
        #expect(presenter.counts == [2])
    }

    @Test
    func replacingListenerResetsPrimingButPreservesSeenAndCooldown() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: campus)
        let presenter = ListenerAlertPresenter()
        let coordinator = makeCoordinator(
            clock: clock,
            location: location,
            presenter: presenter
        )
        let firstGeneration = coordinator.beginSession()
        _ = coordinator.consume(
            input(reports: [], added: []),
            generation: firstGeneration
        )
        let alerted = makeReport(id: "alerted")
        _ = coordinator.consume(
            input(reports: [alerted], added: [alerted]),
            generation: firstGeneration
        )
        #expect(presenter.counts == [1])

        let replacement = coordinator.beginSession()
        let replacementBacklog = makeReport(id: "replacement-backlog")
        clock.now = now.addingTimeInterval(10)
        _ = coordinator.consume(
            input(
                reports: [alerted, replacementBacklog],
                added: [replacementBacklog]
            ),
            generation: replacement
        )
        #expect(presenter.counts == [1])

        let duringCooldown = makeReport(
            id: "during-cooldown",
            timestamp: now.addingTimeInterval(20)
        )
        clock.now = now.addingTimeInterval(20)
        _ = coordinator.consume(
            input(reports: [duringCooldown], added: [duringCooldown]),
            generation: replacement
        )
        #expect(presenter.counts == [1])

        let boundary = makeReport(
            id: "boundary",
            timestamp: now.addingTimeInterval(120)
        )
        clock.now = now.addingTimeInterval(120)
        _ = coordinator.consume(
            input(reports: [boundary], added: [boundary]),
            generation: replacement
        )
        #expect(presenter.counts == [1, 1])
    }

    @Test
    func processActiveRefreshExpiresFeedWithoutPresentingAnAlert() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: campus)
        let presenter = ListenerAlertPresenter()
        let coordinator = makeCoordinator(
            clock: clock,
            location: location,
            presenter: presenter
        )
        let generation = coordinator.beginSession()
        let report = makeReport(id: "aging")
        _ = coordinator.consume(
            input(reports: [report], added: [report]),
            generation: generation
        )
        #expect(coordinator.state.recentReportCount == 1)

        clock.now = now.addingTimeInterval(1_800)
        let exactAccepted = coordinator.refresh(generation: generation)
        #expect(exactAccepted)
        #expect(coordinator.state.recentReportCount == 1)
        #expect(presenter.counts.isEmpty)

        clock.now = now.addingTimeInterval(1_800.001)
        let expiredAccepted = coordinator.refresh(generation: generation)
        #expect(expiredAccepted)
        #expect(coordinator.state.recentReportCount == 0)
        #expect(presenter.counts.isEmpty)
    }

    @Test
    func clockRollbackTemporarilyHidesButDoesNotDestroyCachedFeed() {
        let clock = ListenerClock(now: now)
        let location = FakeEnforcementLocationProvider(coordinate: campus)
        let presenter = ListenerAlertPresenter()
        let coordinator = makeCoordinator(
            clock: clock,
            location: location,
            presenter: presenter
        )
        let generation = coordinator.beginSession()
        let report = makeReport(id: "rollback-feed")
        _ = coordinator.consume(
            input(reports: [report], added: [report]),
            generation: generation
        )
        #expect(coordinator.state.recentReportCount == 1)

        clock.now = now.addingTimeInterval(-600)
        _ = coordinator.refresh(generation: generation)
        #expect(coordinator.state.recentReportCount == 0)

        clock.now = now
        _ = coordinator.refresh(generation: generation)
        #expect(coordinator.state.recentReportCount == 1)
        #expect(presenter.counts.isEmpty)
    }

    @Test
    func publicFeedStateContainsOnlyCountAndTypedIssue() throws {
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "Sources/AggieParkPlaceCore/EnforcementReportingCore.swift"
            ),
            encoding: .utf8
        )
        let state = try segment(
            source,
            from: "struct EnforcementFeedState",
            to: "protocol EnforcementLocationProviding"
        )
        #expect(state.contains("recentReportCount: Int"))
        #expect(state.contains("EnforcementListenerIssue?"))
        #expect(!state.contains("EnforcementReportRecord"))
        #expect(!state.contains("GeoPoint"))
        #expect(!state.contains("String"))
        #expect(!state.contains("identifier"))
    }

    @Test
    func enforcementAlertPresentationHasExactSingularPluralAndZeroPolicy() throws {
        #expect(EnforcementAlertPresentation.content(count: 0) == nil)
        #expect(EnforcementAlertPresentation.content(count: -1) == nil)
        let singular = try #require(
            EnforcementAlertPresentation.content(count: 1)
        )
        #expect(singular.title == "Enforcement reported near you")
        #expect(
            singular.body
                == "A driver reported parking enforcement near you."
        )
        let plural = try #require(
            EnforcementAlertPresentation.content(count: 2)
        )
        #expect(plural.title == "Enforcement reported near you")
        #expect(
            plural.body
                == "2 drivers reported parking enforcement near you."
        )
    }

    private func makeCoordinator(
        clock: ListenerClock,
        location: FakeEnforcementLocationProvider
    ) -> EnforcementListenerSessionCoordinator {
        makeCoordinator(
            clock: clock,
            location: location,
            presenter: ListenerAlertPresenter()
        )
    }

    private func makeCoordinator(
        clock: ListenerClock,
        location: FakeEnforcementLocationProvider,
        presenter: ListenerAlertPresenter
    ) -> EnforcementListenerSessionCoordinator {
        EnforcementListenerSessionCoordinator(
            reducer: EnforcementSnapshotReducer(campusCenter: campus),
            presenter: presenter,
            clock: clock,
            locationProvider: location,
            localReporterID: "me"
        )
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

    private func makeReport(
        id: String,
        timestamp: Date? = nil
    ) -> EnforcementReportRecord {
        EnforcementReportRecord(
            id: id,
            coordinate: GeoPoint(
                latitude: campus.latitude,
                longitude: campus.longitude + 0.001
            ),
            timestamp: timestamp ?? now,
            reporterID: "someone-else"
        )
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func segment(
        _ source: String,
        from start: String,
        to end: String
    ) throws -> Substring {
        let startRange = try #require(source.range(of: start))
        let endRange = try #require(
            source.range(
                of: end,
                range: startRange.upperBound..<source.endIndex
            )
        )
        return source[startRange.lowerBound..<endRange.lowerBound]
    }
}

private final class ListenerClock: AppClock {
    private var value: Date
    private(set) var readCount = 0
    var onRead: (() -> Void)?

    init(now: Date) { value = now }

    var now: Date {
        get {
            readCount += 1
            onRead?()
            return value
        }
        set { value = newValue }
    }
}

@MainActor
private final class FakeEnforcementLocationProvider: EnforcementLocationProviding {
    var coordinate: GeoPoint?
    private(set) var requestedDates: [Date] = []

    init(coordinate: GeoPoint?) {
        self.coordinate = coordinate
    }

    func freshCoordinate(at date: Date) -> GeoPoint? {
        requestedDates.append(date)
        return coordinate
    }
}

private final class ListenerAlertPresenter: EnforcementAlertPresenting {
    private(set) var counts: [Int] = []

    func notifyEnforcementReport(count: Int) {
        counts.append(count)
    }
}
