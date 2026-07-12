import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("EnforcementSubmissionCoordinatorTests", .serialized)
@MainActor
struct EnforcementSubmissionCoordinatorTests {
    private let coordinate = GeoPoint(latitude: 38.539, longitude: -121.75)
    private let start = Date(timeIntervalSince1970: 1_000)

    @Test
    func publishesQueuedBeforeWriterAndStartsCooldownAtQueueTime() {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1"])
        let scheduler = FakeCooldownScheduler()
        let coordinator = makeCoordinator(
            writer: writer,
            clock: clock,
            scheduler: scheduler
        )
        var publications: [EnforcementSubmissionMachine] = []
        coordinator.onStateChange = { publications.append($0) }
        writer.onEnqueue = {
            #expect(publications.last?.state == .queued(queuedAt: self.start))
        }

        let submitted = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )

        #expect(submitted)
        #expect(coordinator.machine.state == .queued(queuedAt: start))
        #expect(!coordinator.canSubmit)
        #expect(writer.enqueuedReports.count == 1)
        #expect(writer.enqueuedReports[0].report.coordinate == coordinate)
        #expect(writer.enqueuedReports[0].report.reporterID == "reporter")
        #expect(writer.enqueuedReports[0].report.campusID == "ucdavis")
        #expect(scheduler.pendingCount == 1)
    }

    @Test
    func synchronousSuccessCompletesWithoutDeadlockOrIdentityExposure() async {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1"])
        writer.synchronousResult = .acknowledged
        let coordinator = makeCoordinator(writer: writer, clock: clock)
        var states: [EnforcementSubmissionState] = []
        coordinator.onStateChange = { states.append($0.state) }

        let submitted = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        #expect(submitted)
        await Task.yield()

        #expect(states.first == .queued(queuedAt: start))
        #expect(coordinator.machine.state == .acknowledged(acknowledgedAt: start))
        #expect(!coordinator.canSubmit)
    }

    @Test
    func synchronousThrowPublishesTypedFailureAndRetainsCooldown() {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1"])
        writer.shouldThrow = true
        let coordinator = makeCoordinator(writer: writer, clock: clock)

        let submitted = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )

        #expect(submitted)
        #expect(
            coordinator.machine.state == .failed(
                reason: .enqueueFailed,
                failedAt: start
            )
        )
        #expect(!coordinator.canSubmit)
        clock.now = start.addingTimeInterval(60)
        coordinator.refreshAvailability()
        #expect(coordinator.canSubmit)
    }

    @Test
    func asynchronousFailurePublishesOnMainWithoutBackendText() async throws {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1"])
        let coordinator = makeCoordinator(writer: writer, clock: clock)
        var publicationWasMain = true
        coordinator.onStateChange = { _ in
            publicationWasMain = publicationWasMain && Thread.isMainThread
        }
        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        let completion = try #require(writer.completion(at: 0))
        let sendableCompletion = UncheckedSendableCompletion(completion)

        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                sendableCompletion.call(.rejected)
                continuation.resume()
            }
        }
        await Task.yield()

        #expect(publicationWasMain)
        #expect(
            coordinator.machine.state == .failed(
                reason: .enqueueFailed,
                failedAt: start
            )
        )
    }

    @Test
    func neverCompletingAttemptCanBeReplacedAndReusedIDNeedsNewToken() async {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["reused", "reused"])
        let coordinator = makeCoordinator(writer: writer, clock: clock)

        let first = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        #expect(first)
        clock.now = start.addingTimeInterval(60)
        coordinator.refreshAvailability()
        #expect(coordinator.canSubmit)

        let second = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        #expect(second)
        #expect(coordinator.machine.state == .queued(queuedAt: clock.now))

        writer.complete(index: 0, with: .acknowledged)
        await Task.yield()
        #expect(coordinator.machine.state == .queued(queuedAt: clock.now))

        writer.complete(index: 1, with: .acknowledged)
        await Task.yield()
        #expect(
            coordinator.machine.state == .acknowledged(
                acknowledgedAt: clock.now
            )
        )
    }

    @Test
    func serializedSimultaneousSubmitsQueueExactlyOneWrite() {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1", "doc-2"])
        let coordinator = makeCoordinator(writer: writer, clock: clock)

        let first = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        let second = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )

        #expect(first)
        #expect(!second)
        #expect(writer.enqueuedReports.count == 1)
        #expect(writer.reservedIDs == ["doc-1"])
    }

    @Test
    func exactBoundaryRefreshesEligibilityWithoutErasingQueuedState() {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1"])
        let coordinator = makeCoordinator(writer: writer, clock: clock)
        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )

        clock.now = start.addingTimeInterval(59.999)
        coordinator.refreshAvailability()
        #expect(!coordinator.canSubmit)
        #expect(coordinator.machine.state == .queued(queuedAt: start))

        clock.now = start.addingTimeInterval(60)
        coordinator.refreshAvailability()
        #expect(coordinator.canSubmit)
        #expect(coordinator.machine.state == .queued(queuedAt: start))
    }

    @Test
    func staleCooldownTimerCannotRepublishReplacementAttempt() {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1", "doc-2"])
        let scheduler = FakeCooldownScheduler()
        let coordinator = makeCoordinator(
            writer: writer,
            clock: clock,
            scheduler: scheduler
        )
        var publicationCount = 0
        coordinator.onStateChange = { _ in publicationCount += 1 }
        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        clock.now = start.addingTimeInterval(60)
        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        let beforeStaleTimer = publicationCount

        scheduler.fire(index: 0)
        #expect(publicationCount == beforeStaleTimer)
        #expect(coordinator.machine.state == .queued(queuedAt: clock.now))

        clock.now = start.addingTimeInterval(120)
        scheduler.fire(index: 1)
        #expect(publicationCount == beforeStaleTimer + 1)
        #expect(coordinator.canSubmit)
    }

    @Test
    func reentrantQueuedPublicationKeepsNewestTimerGeneration() {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1", "doc-2"])
        let scheduler = FakeCooldownScheduler()
        let coordinator = makeCoordinator(
            writer: writer,
            clock: clock,
            scheduler: scheduler
        )
        var didReplace = false
        var publicationCount = 0
        coordinator.onStateChange = { _ in
            publicationCount += 1
            guard !didReplace else { return }
            didReplace = true
            clock.now = self.start.addingTimeInterval(60)
            _ = coordinator.submit(
                coordinate: self.coordinate,
                reporterID: "reporter",
                campusID: "ucdavis"
            )
        }

        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        #expect(writer.enqueuedReports.count == 2)
        #expect(scheduler.pendingCount == 2)
        let beforeStale = publicationCount

        scheduler.fire(index: 0)
        #expect(publicationCount == beforeStale)
        clock.now = start.addingTimeInterval(120)
        scheduler.fire(index: 1)
        #expect(publicationCount == beforeStale + 1)
        #expect(coordinator.canSubmit)
    }

    @Test
    func invalidInputsAndInvalidReservedIDAreCompleteNoOps() {
        let invalidInputs: [(GeoPoint, String, String)] = [
            (GeoPoint(latitude: .nan, longitude: -121.75), "reporter", "ucdavis"),
            (coordinate, "", "ucdavis"),
            (coordinate, " reporter", "ucdavis"),
            (coordinate, "reporter", ""),
            (coordinate, "reporter", "campus/path")
        ]
        for (coordinate, reporterID, campusID) in invalidInputs {
            let writer = FakeEnforcementWriter(ids: ["doc"])
            let coordinator = makeCoordinator(
                writer: writer,
                clock: CoordinatorClock(now: start)
            )
            let submitted = coordinator.submit(
                coordinate: coordinate,
                reporterID: reporterID,
                campusID: campusID
            )
            #expect(!submitted)
            #expect(coordinator.machine.state == .idle)
            #expect(writer.reservedIDs.isEmpty)
            #expect(writer.enqueuedReports.isEmpty)
        }

        let invalidWriter = FakeEnforcementWriter(ids: [""])
        let coordinator = makeCoordinator(
            writer: invalidWriter,
            clock: CoordinatorClock(now: start)
        )
        let submitted = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        #expect(!submitted)
        #expect(coordinator.machine.state == .idle)
        #expect(invalidWriter.enqueuedReports.isEmpty)
    }

    @Test
    func invalidCooldownNeverReservesAnIdentity() {
        for invalidCooldown in [59.0, 61.0, Double.nan, Double.infinity] {
            let writer = FakeEnforcementWriter(ids: ["doc"])
            let coordinator = EnforcementSubmissionCoordinator(
                writer: writer,
                clock: CoordinatorClock(now: start),
                cooldown: invalidCooldown,
                scheduler: FakeCooldownScheduler()
            )
            let submitted = coordinator.submit(
                coordinate: coordinate,
                reporterID: "reporter",
                campusID: "ucdavis"
            )
            #expect(!submitted)
            #expect(writer.reservedIDs.isEmpty)
            #expect(coordinator.machine.state == .idle)
        }
    }

    @Test
    func clockRollbackDuringSynchronousThrowFailsAndRebasesCooldown() {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc"])
        writer.shouldThrow = true
        writer.onEnqueue = {
            clock.now = self.start.addingTimeInterval(-600)
        }
        let coordinator = makeCoordinator(writer: writer, clock: clock)

        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        #expect(
            coordinator.machine.state == .failed(
                reason: .enqueueFailed,
                failedAt: start.addingTimeInterval(-600)
            )
        )
        #expect(!coordinator.canSubmit)

        clock.now = start.addingTimeInterval(-540)
        coordinator.refreshAvailability()
        #expect(coordinator.canSubmit)
    }

    @Test
    func clockRollbackBeforeCompletionAcknowledgesAndRebasesCooldown() async {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc"])
        let coordinator = makeCoordinator(writer: writer, clock: clock)
        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        clock.now = start.addingTimeInterval(-600)
        writer.complete(index: 0, with: .acknowledged)
        await Task.yield()

        #expect(
            coordinator.machine.state == .acknowledged(
                acknowledgedAt: start.addingTimeInterval(-600)
            )
        )
        #expect(!coordinator.canSubmit)
        clock.now = start.addingTimeInterval(-540)
        coordinator.refreshAvailability()
        #expect(coordinator.canSubmit)
    }

    @Test
    func staleCompletionCannotRebaseReplacementDuringClockRollback() async {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["reused", "reused"])
        let coordinator = makeCoordinator(writer: writer, clock: clock)
        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        clock.now = start.addingTimeInterval(60)
        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )
        let replacementQueuedAt = clock.now

        clock.now = start.addingTimeInterval(-600)
        writer.complete(index: 0, with: .acknowledged)
        await Task.yield()

        #expect(
            coordinator.machine.state == .queued(
                queuedAt: replacementQueuedAt
            )
        )
        clock.now = start.addingTimeInterval(120)
        #expect(coordinator.canSubmit)
    }

    @Test
    func staleThrowCannotRebaseReentrantReplacement() {
        let clock = CoordinatorClock(now: start)
        let writer = FakeEnforcementWriter(ids: ["doc-1", "doc-2"])
        writer.throwingEnqueueIndices = [0]
        let coordinator = makeCoordinator(writer: writer, clock: clock)
        var replaced = false
        writer.onEnqueue = {
            guard !replaced else { return }
            replaced = true
            clock.now = self.start.addingTimeInterval(60)
            _ = coordinator.submit(
                coordinate: self.coordinate,
                reporterID: "reporter",
                campusID: "ucdavis"
            )
            clock.now = self.start.addingTimeInterval(-600)
        }

        _ = coordinator.submit(
            coordinate: coordinate,
            reporterID: "reporter",
            campusID: "ucdavis"
        )

        #expect(writer.enqueuedReports.count == 1)
        #expect(
            coordinator.machine.state == .queued(
                queuedAt: start.addingTimeInterval(60)
            )
        )
        clock.now = start.addingTimeInterval(120)
        #expect(coordinator.canSubmit)
    }

    @Test
    func pendingReportAndPublishedSourceContainNoClientTimestampOrIdentity() throws {
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "Sources/AggieParkPlaceCore/EnforcementReportingCore.swift"
            ),
            encoding: .utf8
        )
        let pending = try segment(
            source,
            from: "struct PendingEnforcementReport",
            to: "protocol EnforcementReportWriting"
        )
        #expect(!pending.contains("timestamp"))
        let state = try segment(
            source,
            from: "enum EnforcementSubmissionState",
            to: "struct EnforcementSubmissionAttempt"
        )
        #expect(!state.contains("document"))
        #expect(!state.contains("token"))
        #expect(!source.contains("localizedDescription"))
        #expect(!source.contains("message: String"))
    }

    @Test(
        arguments: [
            (EnforcementSubmissionState.idle, false, "Report Enforcement"),
            (EnforcementSubmissionState.idle, true, "Report Enforcement"),
            (
                EnforcementSubmissionState.queued(queuedAt: Date(timeIntervalSince1970: 1)),
                false,
                "Report queued—will send when online"
            ),
            (
                EnforcementSubmissionState.queued(queuedAt: Date(timeIntervalSince1970: 1)),
                true,
                "Report another sighting"
            ),
            (
                EnforcementSubmissionState.acknowledged(
                    acknowledgedAt: Date(timeIntervalSince1970: 2)
                ),
                false,
                "Report sent"
            ),
            (
                EnforcementSubmissionState.acknowledged(
                    acknowledgedAt: Date(timeIntervalSince1970: 2)
                ),
                true,
                "Report another sighting"
            ),
            (
                EnforcementSubmissionState.failed(
                    reason: .enqueueFailed,
                    failedAt: Date(timeIntervalSince1970: 3)
                ),
                false,
                "Report failed—retry available shortly"
            ),
            (
                EnforcementSubmissionState.failed(
                    reason: .enqueueFailed,
                    failedAt: Date(timeIntervalSince1970: 3)
                ),
                true,
                "Report failed—tap to retry"
            )
        ]
    )
    func exactSubmissionPresentationMatrix(
        state: EnforcementSubmissionState,
        canSubmit: Bool,
        expected: String
    ) {
        #expect(
            EnforcementSubmissionPresentation.buttonTitle(
                state: state,
                canSubmit: canSubmit
            ) == expected
        )
    }

    private func makeCoordinator(
        writer: FakeEnforcementWriter,
        clock: CoordinatorClock
    ) -> EnforcementSubmissionCoordinator {
        makeCoordinator(
            writer: writer,
            clock: clock,
            scheduler: FakeCooldownScheduler()
        )
    }

    private func makeCoordinator(
        writer: FakeEnforcementWriter,
        clock: CoordinatorClock,
        scheduler: EnforcementCooldownScheduling
    ) -> EnforcementSubmissionCoordinator {
        EnforcementSubmissionCoordinator(
            writer: writer,
            clock: clock,
            scheduler: scheduler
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

private final class CoordinatorClock: AppClock {
    var now: Date
    init(now: Date) { self.now = now }
}

private enum CoordinatorWriterError: Error {
    case rejected
}

@MainActor
private final class FakeEnforcementWriter: EnforcementReportWriting, @unchecked Sendable {
    struct Enqueued {
        let report: PendingEnforcementReport
        let documentID: String
        let completion: (EnforcementWriteResult) -> Void
    }

    private var ids: [String]
    private(set) var reservedIDs: [String] = []
    private(set) var enqueuedReports: [Enqueued] = []
    var onEnqueue: (() -> Void)?
    var synchronousResult: EnforcementWriteResult?
    var shouldThrow = false
    var throwingEnqueueIndices: Set<Int> = []
    private var enqueueCallCount = 0

    init(ids: [String]) {
        self.ids = ids
    }

    func reserveDocumentID() -> String {
        let id = ids.isEmpty ? "" : ids.removeFirst()
        reservedIDs.append(id)
        return id
    }

    func enqueue(
        _ report: PendingEnforcementReport,
        documentID: String,
        completion: @escaping (EnforcementWriteResult) -> Void
    ) throws {
        let enqueueIndex = enqueueCallCount
        enqueueCallCount += 1
        onEnqueue?()
        if shouldThrow || throwingEnqueueIndices.contains(enqueueIndex) {
            throw CoordinatorWriterError.rejected
        }
        enqueuedReports.append(
            Enqueued(
                report: report,
                documentID: documentID,
                completion: completion
            )
        )
        if let synchronousResult {
            completion(synchronousResult)
        }
    }

    func complete(index: Int, with result: EnforcementWriteResult) {
        guard enqueuedReports.indices.contains(index) else { return }
        enqueuedReports[index].completion(result)
    }

    func completion(
        at index: Int
    ) -> ((EnforcementWriteResult) -> Void)? {
        guard enqueuedReports.indices.contains(index) else { return nil }
        return enqueuedReports[index].completion
    }
}

private struct UncheckedSendableCompletion: @unchecked Sendable {
    let call: (EnforcementWriteResult) -> Void

    init(_ call: @escaping (EnforcementWriteResult) -> Void) {
        self.call = call
    }
}

@MainActor
private final class FakeCooldownScheduler: EnforcementCooldownScheduling {
    private var actions: [@MainActor () -> Void] = []
    var pendingCount: Int { actions.count }

    func schedule(
        after _: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) {
        actions.append(action)
    }

    func fire(index: Int) {
        guard actions.indices.contains(index) else { return }
        actions[index]()
    }
}
