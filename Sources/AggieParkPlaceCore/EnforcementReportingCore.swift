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
    mutating func rebaseCooldownIfClockMovedBackward(
        to date: Date
    ) -> Bool {
        guard Self.isFinite(date), cooldownUntil != nil else { return false }
        let referenceDate: Date
        switch state {
        case .idle:
            return false
        case .queued(let queuedAt):
            referenceDate = queuedAt
        case .acknowledged(let acknowledgedAt):
            referenceDate = acknowledgedAt
        case .failed(_, let failedAt):
            referenceDate = failedAt
        }
        guard date < referenceDate else { return false }
        let rebasedUntil = date.addingTimeInterval(60)
        guard Self.isFinite(rebasedUntil), rebasedUntil > date else {
            return false
        }
        switch state {
        case .idle:
            return false
        case .queued:
            state = .queued(queuedAt: date)
        case .acknowledged:
            state = .acknowledged(acknowledgedAt: date)
        case .failed(let reason, _):
            state = .failed(reason: reason, failedAt: date)
        }
        cooldownUntil = rebasedUntil
        return true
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

    fileprivate mutating func acknowledgeMatchingAttempt(
        _ attempt: EnforcementSubmissionAttempt,
        observedAt: Date
    ) -> Bool {
        guard currentAttempt == attempt,
              case .queued(let queuedAt) = state else { return false }
        let effectiveDate = Self.isFinite(observedAt)
            ? observedAt
            : queuedAt
        if effectiveDate < queuedAt {
            _ = rebaseCooldownIfClockMovedBackward(to: effectiveDate)
        }
        return acknowledge(attempt: attempt, at: effectiveDate)
    }

    fileprivate mutating func failMatchingAttempt(
        _ attempt: EnforcementSubmissionAttempt,
        reason: EnforcementSubmissionFailureReason,
        observedAt: Date
    ) -> Bool {
        guard currentAttempt == attempt,
              case .queued(let queuedAt) = state else { return false }
        let effectiveDate = Self.isFinite(observedAt)
            ? observedAt
            : queuedAt
        if effectiveDate < queuedAt {
            _ = rebaseCooldownIfClockMovedBackward(to: effectiveDate)
        }
        return fail(
            attempt: attempt,
            reason: reason,
            at: effectiveDate
        )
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

enum EnforcementSubmissionPresentation {
    static func buttonTitle(
        state: EnforcementSubmissionState,
        canSubmit: Bool
    ) -> String {
        switch state {
        case .idle:
            return "Report Enforcement"
        case .queued:
            return canSubmit
                ? "Report another sighting"
                : "Report queued—will send when online"
        case .acknowledged:
            return canSubmit
                ? "Report another sighting"
                : "Report sent"
        case .failed:
            return canSubmit
                ? "Report failed—tap to retry"
                : "Report failed—retry available shortly"
        }
    }
}

struct EnforcementAlertContent: Equatable, Sendable {
    let title: String
    let body: String
}

enum EnforcementAlertPresentation {
    static func content(count: Int) -> EnforcementAlertContent? {
        guard count > 0 else { return nil }
        let body = count == 1
            ? "A driver reported parking enforcement near you."
            : "\(count) drivers reported parking enforcement near you."
        return EnforcementAlertContent(
            title: "Enforcement reported near you",
            body: body
        )
    }
}

struct PendingEnforcementReport: Equatable, Sendable {
    let coordinate: GeoPoint
    let reporterID: String
    let campusID: String

    fileprivate var isValid: Bool {
        coordinate.isValid
            && Self.isValidIdentifier(reporterID, allowsSlash: false)
            && Self.isValidIdentifier(campusID, allowsSlash: false)
    }

    private static func isValidIdentifier(
        _ value: String,
        allowsSlash: Bool
    ) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed == value
            && value.utf8.count <= 256
            && (allowsSlash || !value.contains("/"))
    }
}

enum EnforcementWriteResult: Equatable, Sendable {
    case acknowledged
    case rejected
}

@MainActor
protocol EnforcementReportWriting: AnyObject {
    func reserveDocumentID() -> String

    func enqueue(
        _ report: PendingEnforcementReport,
        documentID: String,
        completion: @escaping (EnforcementWriteResult) -> Void
    ) throws
}

@MainActor
protocol EnforcementCooldownScheduling: AnyObject {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    )
}

@MainActor
private final class MainQueueEnforcementCooldownScheduler:
    EnforcementCooldownScheduling {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            action()
        }
    }
}

@MainActor
protocol EnforcementSubmissionCoordinating: AnyObject {
    var machine: EnforcementSubmissionMachine { get }
    var onStateChange: ((EnforcementSubmissionMachine) -> Void)? { get set }
    var canSubmit: Bool { get }

    init(
        writer: EnforcementReportWriting,
        clock: AppClock,
        cooldown: TimeInterval
    )

    @discardableResult
    func submit(
        coordinate: GeoPoint,
        reporterID: String,
        campusID: String
    ) -> Bool

    func refreshAvailability()
}

@MainActor
final class EnforcementSubmissionCoordinator:
    EnforcementSubmissionCoordinating {
    private static let requiredCooldown: TimeInterval = 60

    private(set) var machine = EnforcementSubmissionMachine()
    var onStateChange: ((EnforcementSubmissionMachine) -> Void)?

    private let writer: EnforcementReportWriting
    private let clock: AppClock
    private let cooldown: TimeInterval
    private let scheduler: EnforcementCooldownScheduling
    private var cooldownGeneration: UUID?

    var canSubmit: Bool {
        let now = clock.now
        _ = machine.rebaseCooldownIfClockMovedBackward(to: now)
        return machine.canSubmit(at: now)
    }

    convenience init(
        writer: EnforcementReportWriting,
        clock: AppClock,
        cooldown: TimeInterval = 60
    ) {
        self.init(
            writer: writer,
            clock: clock,
            cooldown: cooldown,
            scheduler: MainQueueEnforcementCooldownScheduler()
        )
    }

    init(
        writer: EnforcementReportWriting,
        clock: AppClock,
        cooldown: TimeInterval = 60,
        scheduler: EnforcementCooldownScheduling
    ) {
        self.writer = writer
        self.clock = clock
        self.cooldown = cooldown
        self.scheduler = scheduler
    }

    @discardableResult
    func submit(
        coordinate: GeoPoint,
        reporterID: String,
        campusID: String
    ) -> Bool {
        let report = PendingEnforcementReport(
            coordinate: coordinate,
            reporterID: reporterID,
            campusID: campusID
        )
        guard report.isValid,
              cooldown == Self.requiredCooldown else { return false }

        let queuedAt = clock.now
        _ = machine.rebaseCooldownIfClockMovedBackward(to: queuedAt)
        guard machine.canSubmit(at: queuedAt) else { return false }
        let documentID = writer.reserveDocumentID()
        let attempt = EnforcementSubmissionAttempt(
            documentID: documentID,
            token: UUID()
        )
        guard machine.begin(
            attempt: attempt,
            coordinate: coordinate,
            queuedAt: queuedAt,
            cooldown: cooldown
        ) else { return false }

        scheduleCooldownRefresh()
        publish()

        do {
            try writer.enqueue(
                report,
                documentID: documentID
            ) { [weak self] result in
                Task { @MainActor [weak self] in
                    self?.complete(result, attempt: attempt)
                }
            }
        } catch {
            if machine.failMatchingAttempt(
                attempt,
                reason: .enqueueFailed,
                observedAt: clock.now
            ) {
                publish()
            }
        }
        return true
    }

    func refreshAvailability() {
        publish()
    }

    private func scheduleCooldownRefresh() {
        let generation = UUID()
        cooldownGeneration = generation
        scheduler.schedule(after: cooldown) { [weak self] in
            guard let self,
                  self.cooldownGeneration == generation else { return }
            self.publish()
        }
    }

    private func complete(
        _ result: EnforcementWriteResult,
        attempt: EnforcementSubmissionAttempt
    ) {
        let changed: Bool
        switch result {
        case .acknowledged:
            changed = machine.acknowledgeMatchingAttempt(
                attempt,
                observedAt: clock.now
            )
        case .rejected:
            changed = machine.failMatchingAttempt(
                attempt,
                reason: .enqueueFailed,
                observedAt: clock.now
            )
        }
        if changed { publish() }
    }

    private func publish() {
        onStateChange?(machine)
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
    static let productionReportMaxAge: TimeInterval = 30 * 60
    private static let productionAlertCooldown: TimeInterval = 120
    static let maximumSeenKeyCount = 4_096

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

        for id in canonical.observedIDs.sorted() {
            if seenKeys[id] != nil {
                seenKeys[id] = now
            } else if seenKeys.count < Self.maximumSeenKeyCount {
                seenKeys[id] = now
            }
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
            guard seenKeys[id] != nil,
                  !previouslySeen.contains(id),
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
            guard isValidDocumentID(report.id) else { return }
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

enum EnforcementListenerIssue: Equatable, Sendable {
    case temporarilyUnavailable
}

struct EnforcementFeedState: Equatable, Sendable {
    private(set) var recentReportCount: Int = 0
    private(set) var listenerIssue: EnforcementListenerIssue?

    mutating func apply(_ result: EnforcementSnapshotResult) {
        recentReportCount = result.visibleReports.count
        listenerIssue = nil
    }

    mutating func applyIssue() {
        listenerIssue = .temporarilyUnavailable
    }

    mutating func applyRefresh(_ result: EnforcementSnapshotResult) {
        recentReportCount = result.visibleReports.count
    }
}

@MainActor
protocol EnforcementLocationProviding: AnyObject {
    func freshCoordinate(at date: Date) -> GeoPoint?
}

struct EnforcementListenerGeneration: Equatable, Sendable {
    private let token: UUID

    fileprivate init(token: UUID) {
        self.token = token
    }
}

@MainActor
final class EnforcementListenerSessionCoordinator {
    private(set) var state = EnforcementFeedState()
    var onStateChange: ((EnforcementFeedState) -> Void)?

    private var reducer: EnforcementSnapshotReducer
    private let presenter: EnforcementAlertPresenting
    private let clock: AppClock
    private let locationProvider: EnforcementLocationProviding
    private let localReporterID: String
    private var currentGeneration: EnforcementListenerGeneration?
    private var lastReports: [EnforcementReportRecord] = []
    private var hasAcceptedSnapshot = false

    init(
        reducer: EnforcementSnapshotReducer,
        presenter: EnforcementAlertPresenting,
        clock: AppClock,
        locationProvider: EnforcementLocationProviding,
        localReporterID: String
    ) {
        self.reducer = reducer
        self.presenter = presenter
        self.clock = clock
        self.locationProvider = locationProvider
        self.localReporterID = localReporterID
    }

    func beginSession() -> EnforcementListenerGeneration {
        let generation = EnforcementListenerGeneration(token: UUID())
        currentGeneration = generation
        reducer.beginListenerGeneration()
        hasAcceptedSnapshot = false
        return generation
    }

    @discardableResult
    func consume(
        _ input: EnforcementSnapshotInput,
        generation: EnforcementListenerGeneration
    ) -> Bool {
        guard currentGeneration == generation else { return false }
        let now = clock.now
        guard currentGeneration == generation else { return false }
        let coordinate = locationProvider.freshCoordinate(at: now)
        guard currentGeneration == generation else { return false }

        let result = reducer.consume(
            input,
            now: now,
            localReporterID: localReporterID,
            userCoordinate: coordinate
        )
        guard currentGeneration == generation else { return false }
        if result.nearbyAlertCount > 0 {
            presenter.notifyEnforcementReport(
                count: result.nearbyAlertCount
            )
        }
        guard currentGeneration == generation else { return false }
        lastReports = input.reports
        hasAcceptedSnapshot = true
        state.apply(result)
        onStateChange?(state)
        return true
    }

    @discardableResult
    func refresh(
        generation: EnforcementListenerGeneration
    ) -> Bool {
        guard currentGeneration == generation,
              hasAcceptedSnapshot else { return false }
        let now = clock.now
        guard currentGeneration == generation else { return false }
        let coordinate = locationProvider.freshCoordinate(at: now)
        guard currentGeneration == generation else { return false }

        lastReports = lastReports.filter { report in
            let timestamp = report.timestamp.timeIntervalSinceReferenceDate
            guard timestamp.isFinite else { return false }
            let age = now.timeIntervalSince(report.timestamp)
            return age.isFinite
                && age <= EnforcementSnapshotReducer.productionReportMaxAge
        }
        let result = reducer.consume(
            EnforcementSnapshotInput(
                reports: lastReports,
                addedReports: [],
                isFromCache: true
            ),
            now: now,
            localReporterID: localReporterID,
            userCoordinate: coordinate
        )
        guard currentGeneration == generation else { return false }
        state.applyRefresh(result)
        onStateChange?(state)
        return true
    }

    @discardableResult
    func recordIssue(
        generation: EnforcementListenerGeneration
    ) -> Bool {
        guard currentGeneration == generation else { return false }
        state.applyIssue()
        onStateChange?(state)
        return true
    }

    func invalidate(_ generation: EnforcementListenerGeneration) {
        guard currentGeneration == generation else { return }
        currentGeneration = nil
    }
}
