import Foundation

enum EnforcementSubmissionFailureReason: Equatable, Sendable {
    case enqueueFailed
}

enum EnforcementSubmissionState: Equatable, Sendable {
    case idle
    case queued(queuedAt: Date)
    case acknowledged(acknowledgedAt: Date)
    case failed(reason: EnforcementSubmissionFailureReason, failedAt: Date)
}

struct EnforcementSubmissionAttempt: Equatable, Sendable {
    private let documentID: String
    private let token: UUID

    init(documentID: String, token: UUID) {
        self.documentID = documentID
        self.token = token
    }

    fileprivate var isValid: Bool {
        let trimmed = documentID.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return !trimmed.isEmpty
            && trimmed == documentID
            && documentID.utf8.count <= 256
            && !documentID.contains("/")
            && token != UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    }
}

struct EnforcementSubmissionMachine: Equatable, Sendable {
    private static let requiredCooldown: TimeInterval = 60

    private(set) var state: EnforcementSubmissionState = .idle
    private(set) var cooldownUntil: Date?
    private var currentAttempt: EnforcementSubmissionAttempt?

    func canSubmit(at date: Date) -> Bool {
        guard Self.isFinite(date) else { return false }
        guard let cooldownUntil else { return true }
        return date >= cooldownUntil
    }

    @discardableResult
    mutating func begin(
        attempt: EnforcementSubmissionAttempt,
        coordinate: GeoPoint,
        queuedAt: Date,
        cooldown: TimeInterval
    ) -> Bool {
        guard attempt.isValid,
              coordinate.isValid,
              Self.isFinite(queuedAt),
              cooldown.isFinite,
              cooldown == Self.requiredCooldown,
              canSubmit(at: queuedAt) else { return false }

        let queuedSeconds = queuedAt.timeIntervalSinceReferenceDate
        let cooldownSeconds = queuedSeconds + cooldown
        guard cooldownSeconds.isFinite,
              cooldownSeconds > queuedSeconds else { return false }
        let cooldownUntil = Date(
            timeIntervalSinceReferenceDate: cooldownSeconds
        )

        currentAttempt = attempt
        state = .queued(queuedAt: queuedAt)
        self.cooldownUntil = cooldownUntil
        return true
    }

    @discardableResult
    mutating func acknowledge(
        attempt: EnforcementSubmissionAttempt,
        at date: Date
    ) -> Bool {
        guard let queuedAt = matchingQueuedDate(
            attempt: attempt,
            completionDate: date
        ), date >= queuedAt else { return false }
        state = .acknowledged(acknowledgedAt: date)
        currentAttempt = nil
        return true
    }

    @discardableResult
    mutating func fail(
        attempt: EnforcementSubmissionAttempt,
        reason: EnforcementSubmissionFailureReason,
        at date: Date
    ) -> Bool {
        guard let queuedAt = matchingQueuedDate(
            attempt: attempt,
            completionDate: date
        ), date >= queuedAt else { return false }
        state = .failed(reason: reason, failedAt: date)
        currentAttempt = nil
        return true
    }

    private func matchingQueuedDate(
        attempt: EnforcementSubmissionAttempt,
        completionDate: Date
    ) -> Date? {
        guard Self.isFinite(completionDate),
              currentAttempt == attempt,
              case .queued(let queuedAt) = state else { return nil }
        return queuedAt
    }

    private static func isFinite(_ date: Date) -> Bool {
        date.timeIntervalSinceReferenceDate.isFinite
    }
}

struct EnforcementReportRecord: Identifiable, Equatable, Sendable {
    let id: String
    let coordinate: GeoPoint
    let timestamp: Date
    let reporterID: String
}

struct EnforcementSnapshotInput: Equatable, Sendable {
    let reports: [EnforcementReportRecord]
    let addedReports: [EnforcementReportRecord]
    let isFromCache: Bool
}

struct EnforcementSnapshotResult: Equatable, Sendable {
    let visibleReports: [EnforcementReportRecord]
    let nearbyAlertCount: Int

    static let empty = EnforcementSnapshotResult(
        visibleReports: [],
        nearbyAlertCount: 0
    )
}

protocol EnforcementSnapshotReducing {
    init(
        campusCenter: GeoPoint,
        campusRadiusMeters: Double,
        alertRadiusMeters: Double,
        reportMaxAge: TimeInterval,
        alertCooldown: TimeInterval
    )

    mutating func beginListenerGeneration()

    mutating func consume(
        _ input: EnforcementSnapshotInput,
        now: Date,
        localReporterID: String,
        userCoordinate: GeoPoint?
    ) -> EnforcementSnapshotResult

    mutating func prune(at now: Date)
}

struct EnforcementSnapshotReducer:
    EnforcementSnapshotReducing,
    Equatable,
    Sendable {
    private static let productionRadiusMeters = 2_000.0
    private static let productionReportMaxAge: TimeInterval = 30 * 60
    private static let productionAlertCooldown: TimeInterval = 120

    private let campusCenter: GeoPoint
    private let campusRadiusMeters: Double
    private let alertRadiusMeters: Double
    private let reportMaxAge: TimeInterval
    private let alertCooldown: TimeInterval
    private let isConfigurationValid: Bool

    private var isPrimedFromServer = false
    private var seenKeys: [String: Date] = [:]
    private var lastAlertAt: Date?

    var seenKeyCount: Int { seenKeys.count }

    init(campusCenter: GeoPoint) {
        self.init(
            campusCenter: campusCenter,
            campusRadiusMeters: Self.productionRadiusMeters,
            alertRadiusMeters: Self.productionRadiusMeters,
            reportMaxAge: Self.productionReportMaxAge,
            alertCooldown: Self.productionAlertCooldown
        )
    }

    init(
        campusCenter: GeoPoint,
        campusRadiusMeters: Double,
        alertRadiusMeters: Double,
        reportMaxAge: TimeInterval,
        alertCooldown: TimeInterval
    ) {
        self.campusCenter = campusCenter
        self.campusRadiusMeters = campusRadiusMeters
        self.alertRadiusMeters = alertRadiusMeters
        self.reportMaxAge = reportMaxAge
        self.alertCooldown = alertCooldown
        isConfigurationValid = campusCenter.isValid
            && campusRadiusMeters.isFinite
            && campusRadiusMeters > 0
            && alertRadiusMeters.isFinite
            && alertRadiusMeters > 0
            && reportMaxAge.isFinite
            && reportMaxAge > 0
            && alertCooldown.isFinite
            && alertCooldown > 0
    }

    mutating func beginListenerGeneration() {
        isPrimedFromServer = false
    }

    mutating func consume(
        _ input: EnforcementSnapshotInput,
        now: Date,
        localReporterID: String,
        userCoordinate: GeoPoint?
    ) -> EnforcementSnapshotResult {
        guard isConfigurationValid,
              Self.isFinite(now) else {
            return .empty
        }
        let hasLocalReporterID = Self.isValidReporterID(localReporterID)

        prune(at: now)
        if let lastAlertAt, lastAlertAt > now {
            self.lastAlertAt = now
        }
        let previouslySeen = Set(seenKeys.keys)
        let canonical = Self.canonicalize(
            reports: input.reports,
            addedReports: input.addedReports
        )

        for id in canonical.observedIDs {
            seenKeys[id] = now
        }

        let visibleReports: [EnforcementReportRecord]
        if hasLocalReporterID {
            visibleReports = canonical.reportIDs.compactMap { id in
                guard !canonical.conflictedIDs.contains(id),
                      let report = canonical.recordsByID[id],
                      isFeedEligible(
                        report,
                        now: now,
                        localReporterID: localReporterID
                      ) else { return nil }
                return report
            }.sorted(by: Self.stableOrder)
        } else {
            visibleReports = []
        }

        guard !input.isFromCache else {
            return EnforcementSnapshotResult(
                visibleReports: visibleReports,
                nearbyAlertCount: 0
            )
        }

        guard isPrimedFromServer else {
            isPrimedFromServer = true
            return EnforcementSnapshotResult(
                visibleReports: visibleReports,
                nearbyAlertCount: 0
            )
        }

        guard hasLocalReporterID else {
            return EnforcementSnapshotResult(
                visibleReports: visibleReports,
                nearbyAlertCount: 0
            )
        }

        let hasFreshCoordinate = userCoordinate?.isValid == true
        let canPresentByCooldown: Bool
        if let lastAlertAt {
            let elapsed = now.timeIntervalSince(lastAlertAt)
            canPresentByCooldown = elapsed.isFinite
                && elapsed >= alertCooldown
        } else {
            canPresentByCooldown = true
        }

        guard hasFreshCoordinate,
              let userCoordinate,
              canPresentByCooldown else {
            return EnforcementSnapshotResult(
                visibleReports: visibleReports,
                nearbyAlertCount: 0
            )
        }

        let nearbyCount = canonical.addedIDs.reduce(into: 0) { count, id in
            guard !previouslySeen.contains(id),
                  canonical.reportIDs.contains(id),
                  !canonical.conflictedIDs.contains(id),
                  let report = canonical.recordsByID[id],
                  isFeedEligible(
                    report,
                    now: now,
                    localReporterID: localReporterID
                  ),
                  ParkingCoveragePlanner.distanceMeters(
                    from: report.coordinate,
                    to: userCoordinate
                  ) <= alertRadiusMeters else { return }
            count += 1
        }

        if nearbyCount > 0 {
            lastAlertAt = now
        }
        return EnforcementSnapshotResult(
            visibleReports: visibleReports,
            nearbyAlertCount: nearbyCount
        )
    }

    mutating func prune(at now: Date) {
        guard isConfigurationValid, Self.isFinite(now) else { return }
        seenKeys = seenKeys.reduce(into: [:]) { retained, entry in
            let (id, observedAt) = entry
            guard Self.isFinite(observedAt) else { return }
            let elapsed = now.timeIntervalSince(observedAt)
            guard elapsed.isFinite, elapsed <= reportMaxAge else { return }
            retained[id] = elapsed < 0 ? now : observedAt
        }
    }

    private func isFeedEligible(
        _ report: EnforcementReportRecord,
        now: Date,
        localReporterID: String
    ) -> Bool {
        guard Self.isValidRecordIdentity(report),
              report.coordinate.isValid,
              Self.isFinite(report.timestamp),
              report.reporterID != localReporterID else { return false }

        let age = now.timeIntervalSince(report.timestamp)
        guard age.isFinite,
              age >= 0,
              age <= reportMaxAge else { return false }
        return ParkingCoveragePlanner.distanceMeters(
            from: campusCenter,
            to: report.coordinate
        ) <= campusRadiusMeters
    }

    private static func isFinite(_ date: Date) -> Bool {
        date.timeIntervalSinceReferenceDate.isFinite
    }

    private static func isValidRecordIdentity(
        _ report: EnforcementReportRecord
    ) -> Bool {
        isValidDocumentID(report.id)
            && isValidReporterID(report.reporterID)
    }

    private static func isValidDocumentID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed == id
            && id.utf8.count <= 256
            && !id.contains("/")
    }

    private static func isValidReporterID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed == id
            && id.utf8.count <= 256
    }

    private static func stableOrder(
        _ lhs: EnforcementReportRecord,
        _ rhs: EnforcementReportRecord
    ) -> Bool {
        if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
        }
        return lhs.id < rhs.id
    }

    private static func canonicalize(
        reports: [EnforcementReportRecord],
        addedReports: [EnforcementReportRecord]
    ) -> CanonicalSnapshot {
        var recordsByID: [String: EnforcementReportRecord] = [:]
        var conflictedIDs: Set<String> = []
        var reportIDs: Set<String> = []
        var addedIDs: Set<String> = []

        func record(
            _ report: EnforcementReportRecord,
            ids: inout Set<String>
        ) {
            guard !report.id.isEmpty else { return }
            ids.insert(report.id)
            guard let existing = recordsByID[report.id] else {
                recordsByID[report.id] = report
                return
            }
            if existing != report {
                conflictedIDs.insert(report.id)
            }
        }

        for report in reports {
            record(report, ids: &reportIDs)
        }
        for report in addedReports {
            record(report, ids: &addedIDs)
        }

        return CanonicalSnapshot(
            recordsByID: recordsByID,
            conflictedIDs: conflictedIDs,
            reportIDs: reportIDs,
            addedIDs: addedIDs,
            observedIDs: reportIDs.union(addedIDs)
        )
    }
}

private struct CanonicalSnapshot {
    let recordsByID: [String: EnforcementReportRecord]
    let conflictedIDs: Set<String>
    let reportIDs: Set<String>
    let addedIDs: Set<String>
    let observedIDs: Set<String>
}

struct EnforcementSnapshotCoordinator {
    private var reducer: EnforcementSnapshotReducer
    private let presenter: EnforcementAlertPresenting

    init(
        reducer: EnforcementSnapshotReducer,
        presenter: EnforcementAlertPresenting
    ) {
        self.reducer = reducer
        self.presenter = presenter
    }

    mutating func beginListenerGeneration() {
        reducer.beginListenerGeneration()
    }

    mutating func consume(
        _ input: EnforcementSnapshotInput,
        now: Date,
        localReporterID: String,
        userCoordinate: GeoPoint?
    ) -> EnforcementSnapshotResult {
        let result = reducer.consume(
            input,
            now: now,
            localReporterID: localReporterID,
            userCoordinate: userCoordinate
        )
        if result.nearbyAlertCount > 0 {
            presenter.notifyEnforcementReport(
                count: result.nearbyAlertCount
            )
        }
        return result
    }
}
