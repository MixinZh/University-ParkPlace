import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("EnforcementSubmissionMachineTests", .serialized)
struct EnforcementSubmissionMachineTests {
    private let queuedAt = Date(timeIntervalSince1970: 1_000)
    private let coordinate = GeoPoint(latitude: 38.539, longitude: -121.75)

    @Test
    func queuedStateStartsExactCooldownWithoutExposingIdentity() {
        var machine = EnforcementSubmissionMachine()
        let attempt = makeAttempt(documentID: "doc-a", token: 1)

        let began = machine.begin(
            attempt: attempt,
            coordinate: coordinate,
            queuedAt: queuedAt,
            cooldown: 60
        )
        #expect(began)

        #expect(machine.state == .queued(queuedAt: queuedAt))
        #expect(machine.cooldownUntil == queuedAt.addingTimeInterval(60))
        #expect(!machine.canSubmit(at: queuedAt.addingTimeInterval(59.999)))
        #expect(machine.canSubmit(at: queuedAt.addingTimeInterval(60)))
        #expect(machine.state == .queued(queuedAt: queuedAt))
    }

    @Test
    func matchingAcknowledgementRetainsCooldownAndIsIdempotent() {
        var machine = EnforcementSubmissionMachine()
        let attempt = makeAttempt(documentID: "doc-a", token: 1)
        let began = machine.begin(
            attempt: attempt,
            coordinate: coordinate,
            queuedAt: queuedAt,
            cooldown: 60
        )
        #expect(began)
        let acknowledgedAt = queuedAt.addingTimeInterval(5)

        let acknowledged = machine.acknowledge(
            attempt: attempt,
            at: acknowledgedAt
        )
        #expect(acknowledged)
        #expect(machine.state == .acknowledged(acknowledgedAt: acknowledgedAt))
        #expect(machine.cooldownUntil == queuedAt.addingTimeInterval(60))
        let repeatedAcknowledgement = machine.acknowledge(
            attempt: attempt,
            at: acknowledgedAt
        )
        #expect(!repeatedAcknowledgement)
        let reorderedFailure = machine.fail(
            attempt: attempt,
            reason: .enqueueFailed,
            at: acknowledgedAt
        )
        #expect(!reorderedFailure)
        #expect(machine.state == .acknowledged(acknowledgedAt: acknowledgedAt))
    }

    @Test
    func matchingTypedFailureRetainsCooldown() {
        var machine = EnforcementSubmissionMachine()
        let attempt = makeAttempt(documentID: "doc-a", token: 1)
        let began = machine.begin(
            attempt: attempt,
            coordinate: coordinate,
            queuedAt: queuedAt,
            cooldown: 60
        )
        #expect(began)
        let failedAt = queuedAt.addingTimeInterval(1)

        let failed = machine.fail(
            attempt: attempt,
            reason: .enqueueFailed,
            at: failedAt
        )
        #expect(failed)

        #expect(
            machine.state == .failed(
                reason: .enqueueFailed,
                failedAt: failedAt
            )
        )
        #expect(!machine.canSubmit(at: queuedAt.addingTimeInterval(59)))
        #expect(machine.canSubmit(at: queuedAt.addingTimeInterval(60)))
    }

    @Test
    func completionMustMatchBothDocumentAndAttemptToken() {
        var machine = EnforcementSubmissionMachine()
        let current = makeAttempt(documentID: "shared-doc", token: 1)
        let reusedDocument = makeAttempt(documentID: "shared-doc", token: 2)
        let reusedToken = makeAttempt(documentID: "other-doc", token: 1)
        let began = machine.begin(
            attempt: current,
            coordinate: coordinate,
            queuedAt: queuedAt,
            cooldown: 60
        )
        #expect(began)

        let wrongTokenAcknowledgement = machine.acknowledge(
            attempt: reusedDocument,
            at: queuedAt.addingTimeInterval(1)
        )
        #expect(!wrongTokenAcknowledgement)
        let wrongDocumentFailure = machine.fail(
            attempt: reusedToken,
            reason: .enqueueFailed,
            at: queuedAt.addingTimeInterval(1)
        )
        #expect(!wrongDocumentFailure)
        #expect(machine.state == .queued(queuedAt: queuedAt))
    }

    @Test
    func cooldownRejectsReplacementWithoutMutatingCurrentAttempt() {
        var machine = EnforcementSubmissionMachine()
        let current = makeAttempt(documentID: "doc-a", token: 1)
        let replacement = makeAttempt(documentID: "doc-b", token: 2)
        let began = machine.begin(
            attempt: current,
            coordinate: coordinate,
            queuedAt: queuedAt,
            cooldown: 60
        )
        #expect(began)

        let replacementBegan = machine.begin(
            attempt: replacement,
            coordinate: coordinate,
            queuedAt: queuedAt.addingTimeInterval(59),
            cooldown: 60
        )
        #expect(!replacementBegan)
        #expect(machine.state == .queued(queuedAt: queuedAt))
        let acknowledged = machine.acknowledge(
            attempt: current,
            at: queuedAt.addingTimeInterval(59)
        )
        #expect(acknowledged)
    }

    @Test
    func neverCompletingAttemptCanBeReplacedAtBoundaryAndLateCompletionIsStale() {
        var machine = EnforcementSubmissionMachine()
        let old = makeAttempt(documentID: "reused-doc", token: 1)
        let replacement = makeAttempt(documentID: "reused-doc", token: 2)
        let oldBegan = machine.begin(
            attempt: old,
            coordinate: coordinate,
            queuedAt: queuedAt,
            cooldown: 60
        )
        #expect(oldBegan)
        let boundary = queuedAt.addingTimeInterval(60)

        let replacementBegan = machine.begin(
            attempt: replacement,
            coordinate: coordinate,
            queuedAt: boundary,
            cooldown: 60
        )
        #expect(replacementBegan)
        let staleAcknowledgement = machine.acknowledge(
            attempt: old,
            at: boundary
        )
        #expect(!staleAcknowledgement)
        #expect(
            machine.state == .queued(queuedAt: boundary)
        )
        let replacementAcknowledgement = machine.acknowledge(
            attempt: replacement,
            at: boundary.addingTimeInterval(1)
        )
        #expect(replacementAcknowledgement)
    }

    @Test
    func invalidCompletionDatesAndReorderedCallbacksAreNoOps() {
        var machine = EnforcementSubmissionMachine()
        let attempt = makeAttempt(documentID: "doc-a", token: 1)
        let began = machine.begin(
            attempt: attempt,
            coordinate: coordinate,
            queuedAt: queuedAt,
            cooldown: 60
        )
        #expect(began)

        for invalidDate in [
            Date(timeIntervalSince1970: .nan),
            Date(timeIntervalSince1970: .infinity),
            queuedAt.addingTimeInterval(-1)
        ] {
            let acknowledged = machine.acknowledge(
                attempt: attempt,
                at: invalidDate
            )
            #expect(!acknowledged)
            let failed = machine.fail(
                attempt: attempt,
                reason: .enqueueFailed,
                at: invalidDate
            )
            #expect(!failed)
        }
        #expect(machine.state == .queued(queuedAt: queuedAt))
    }

    @Test
    func everyInvalidBeginInputIsRejectedWithoutMutation() {
        let invalidAttempts = [
            makeAttempt(documentID: "doc", token: 0),
            makeAttempt(documentID: "", token: 1),
            makeAttempt(documentID: "   ", token: 1),
            makeAttempt(documentID: "path/segment", token: 1),
            makeAttempt(documentID: String(repeating: "x", count: 257), token: 1)
        ]
        for attempt in invalidAttempts {
            var machine = EnforcementSubmissionMachine()
            let began = machine.begin(
                attempt: attempt,
                coordinate: coordinate,
                queuedAt: queuedAt,
                cooldown: 60
            )
            #expect(!began)
            expectPristine(machine)
        }

        let invalidCoordinates = [
            GeoPoint(latitude: .nan, longitude: -121.75),
            GeoPoint(latitude: 91, longitude: -121.75),
            GeoPoint(latitude: 38.539, longitude: .infinity),
            GeoPoint(latitude: 38.539, longitude: -181)
        ]
        for invalidCoordinate in invalidCoordinates {
            var machine = EnforcementSubmissionMachine()
            let began = machine.begin(
                attempt: makeAttempt(documentID: "doc", token: 1),
                coordinate: invalidCoordinate,
                queuedAt: queuedAt,
                cooldown: 60
            )
            #expect(!began)
            expectPristine(machine)
        }

        for invalidDate in [
            Date(timeIntervalSince1970: .nan),
            Date(timeIntervalSince1970: .infinity)
        ] {
            var machine = EnforcementSubmissionMachine()
            let began = machine.begin(
                attempt: makeAttempt(documentID: "doc", token: 1),
                coordinate: coordinate,
                queuedAt: invalidDate,
                cooldown: 60
            )
            #expect(!began)
            expectPristine(machine)
        }

        for invalidCooldown in [
            0.0, -1.0, 59.0, 61.0, Double.nan, Double.infinity
        ] {
            var machine = EnforcementSubmissionMachine()
            let began = machine.begin(
                attempt: makeAttempt(documentID: "doc", token: 1),
                coordinate: coordinate,
                queuedAt: queuedAt,
                cooldown: invalidCooldown
            )
            #expect(!began)
            expectPristine(machine)
        }
    }

    @Test
    func publicStateAndFailureSourceContainNoIdentityOrBackendText() throws {
        let core = try source(
            "Sources/AggieParkPlaceCore/EnforcementReportingCore.swift"
        )
        let state = try segment(
            core,
            from: "enum EnforcementSubmissionState",
            to: "struct EnforcementSubmissionAttempt"
        )
        #expect(!state.contains("String"))
        #expect(!state.contains("document"))
        #expect(!state.contains("attempt"))
        #expect(!state.contains("identifier"))
        #expect(!state.contains("UUID"))
        let attempt = try segment(
            core,
            from: "struct EnforcementSubmissionAttempt",
            to: "struct EnforcementSubmissionMachine"
        )
        #expect(attempt.contains("private let documentID"))
        #expect(attempt.contains("private let token"))
        #expect(!core.contains("localizedDescription"))
        #expect(!core.contains("message: String"))
    }

    private func makeAttempt(
        documentID: String,
        token: Int
    ) -> EnforcementSubmissionAttempt {
        EnforcementSubmissionAttempt(
            documentID: documentID,
            token: UUID(
                uuidString: String(
                    format: "00000000-0000-0000-0000-%012X",
                    token
                )
            )!
        )
    }

    private func expectPristine(_ machine: EnforcementSubmissionMachine) {
        #expect(machine.state == .idle)
        #expect(machine.cooldownUntil == nil)
        #expect(machine.canSubmit(at: queuedAt))
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(path),
            encoding: .utf8
        )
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
