import Dispatch
import Foundation

enum DiagnosticPolicy {
    static let schemaVersion = 2
    static let maximumEncodedBytes = 16 * 1_024
    static let maximumPublishedNames = 5
    static let maximumRegionCount = 20
    static let maximumLocationAgeSeconds = 86_400.0
    static let maximumLocationAccuracyMeters = 10_000.0
    static let maximumRegionRadiusMeters = 100_000.0
    static let maximumFutureEventSkewSeconds = 5 * 60.0
    static let maximumRevision = UInt64.max / 2

    static func boundedCount(_ value: Int, maximum: Int = maximumRegionCount) -> Int {
        min(maximum, max(0, value))
    }

    static func boundedMetric(_ value: Double, maximum: Double) -> Double? {
        guard value.isFinite else { return nil }
        return min(maximum, max(0, value))
    }

    static func allowlistedSiteNames(_ names: [String]) -> [String] {
        let allowed = Set(UCDavisParkingCatalog.sites.map(\.name))
        return Array(
            Set(names.filter { allowed.contains($0) })
        ).sorted().prefix(maximumPublishedNames).map { $0 }
    }
}

enum DiagnosticLocationAgePolicy {
    static func estimatedCurrentAge(
        sampleAgeWhenAccepted: Double,
        recordedAt: Date,
        now: Date
    ) -> Double? {
        guard sampleAgeWhenAccepted.isFinite,
              recordedAt.timeIntervalSinceReferenceDate.isFinite,
              now.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let elapsed = max(0, now.timeIntervalSince(recordedAt))
        return DiagnosticPolicy.boundedMetric(
            sampleAgeWhenAccepted + elapsed,
            maximum: DiagnosticPolicy.maximumLocationAgeSeconds
        )
    }
}

enum DiagnosticEventKind: String, Codable, CaseIterable, Sendable {
    case regionStart
    case regionEnter
    case regionInside
    case regionExit
    case regionFailure
    case locationAccepted
    case locationRejected
    case notificationAssessment
    case notificationSchedule
    case diagnosticTestSchedule
    case backgroundLaunch
    case reminderSuppression
    case arrivalConfirmation
}

enum DiagnosticRegionFailureReason: String, Codable, Equatable, Sendable {
    case monitoringDenied
    case monitoringUnavailable
    case registrationFailed
    case locationServicesFailure
    case unknown
}

enum DiagnosticLocationRejectionReason: String, Codable, Equatable, Sendable {
    case stale
    case futureDated
    case invalidAccuracy
    case inaccurate
    case invalidCoordinate
    case invalidTimestamp
    case invalidPolicy
}

enum DiagnosticNotificationAssessmentResult: String, Codable, Equatable, Sendable {
    case ready
    case visiblyDeliverableWithLimitations
    case blockedNotAuthorized
    case blockedNotVisible
}

enum DiagnosticNotificationContext: String, Codable, Equatable, Sendable {
    case arrival
    case reminder
    case enforcement
}

enum DiagnosticScheduleResult: String, Codable, Equatable, Sendable {
    case scheduled
    case blockedNotAuthorized
    case blockedNotVisible
    case addFailed
}

enum DiagnosticReminderSuppressionReason: String, Codable, Equatable, Sendable {
    case chainAlreadyActiveOrCapped
    case notificationSettings
    case schedulingFailed
    case staleAction
    case malformedActionMetadata
    case persistenceFailure
    case corruptStateCleanup
    case expiredChainCleanup
    case crossedDayBoundary
    case staleOrDuplicateCallback
}

enum DiagnosticReminderStage: String, Codable, Equatable, Sendable {
    case none
    case initialScheduled
    case secondScheduled
    case finalScheduled
    case completed
}

enum DiagnosticLocationAuthorization: String, Codable, Equatable, Sendable {
    case unknown
    case notDetermined
    case whenInUse
    case always
    case denied
    case restricted
}

enum DiagnosticArrivalConfirmationState: String, Codable, CaseIterable, Equatable, Sendable {
    case candidateStarted
    case waitingForQuality
    case stationaryWindowStarted
    case resetForMovement
    case resetForLocationQuality
    case cancelled
    case timedOut
    case confirmed
}

enum DiagnosticEvent: Codable, Equatable, Sendable {
    case regionStart(date: Date, role: RegionRole)
    case regionEnter(date: Date, role: RegionRole)
    case regionInside(date: Date, role: RegionRole)
    case regionExit(date: Date, role: RegionRole)
    case regionFailure(
        date: Date,
        role: RegionRole?,
        reason: DiagnosticRegionFailureReason
    )
    case locationAccepted(date: Date, ageSeconds: Double, accuracyMeters: Double)
    case locationRejected(date: Date, reason: DiagnosticLocationRejectionReason)
    case notificationAssessment(
        date: Date,
        result: DiagnosticNotificationAssessmentResult
    )
    case notificationSchedule(
        date: Date,
        context: DiagnosticNotificationContext,
        result: DiagnosticScheduleResult
    )
    case diagnosticTestSchedule(date: Date, result: DiagnosticScheduleResult)
    case backgroundLaunch(date: Date, wasLocationLaunch: Bool)
    case reminderSuppression(
        date: Date,
        reason: DiagnosticReminderSuppressionReason
    )
    case arrivalConfirmation(
        date: Date,
        state: DiagnosticArrivalConfirmationState
    )

    var kind: DiagnosticEventKind {
        switch self {
        case .regionStart: return .regionStart
        case .regionEnter: return .regionEnter
        case .regionInside: return .regionInside
        case .regionExit: return .regionExit
        case .regionFailure: return .regionFailure
        case .locationAccepted: return .locationAccepted
        case .locationRejected: return .locationRejected
        case .notificationAssessment: return .notificationAssessment
        case .notificationSchedule: return .notificationSchedule
        case .diagnosticTestSchedule: return .diagnosticTestSchedule
        case .backgroundLaunch: return .backgroundLaunch
        case .reminderSuppression: return .reminderSuppression
        case .arrivalConfirmation: return .arrivalConfirmation
        }
    }

    var date: Date {
        switch self {
        case .regionStart(let date, _),
             .regionEnter(let date, _),
             .regionInside(let date, _),
             .regionExit(let date, _),
             .regionFailure(let date, _, _),
             .locationAccepted(let date, _, _),
             .locationRejected(let date, _),
             .notificationAssessment(let date, _),
             .notificationSchedule(let date, _, _),
             .diagnosticTestSchedule(let date, _),
             .backgroundLaunch(let date, _),
             .reminderSuppression(let date, _),
             .arrivalConfirmation(let date, _):
            return date
        }
    }

    fileprivate func sanitized(now: Date) -> DiagnosticEvent? {
        guard date.timeIntervalSinceReferenceDate.isFinite,
              now.timeIntervalSinceReferenceDate.isFinite,
              date.timeIntervalSince(now) <= DiagnosticPolicy.maximumFutureEventSkewSeconds else {
            return nil
        }
        switch self {
        case .locationAccepted(let date, let age, let accuracy):
            guard let boundedAge = DiagnosticPolicy.boundedMetric(
                age,
                maximum: DiagnosticPolicy.maximumLocationAgeSeconds
            ), let boundedAccuracy = DiagnosticPolicy.boundedMetric(
                accuracy,
                maximum: DiagnosticPolicy.maximumLocationAccuracyMeters
            ) else { return nil }
            return .locationAccepted(
                date: date,
                ageSeconds: boundedAge,
                accuracyMeters: boundedAccuracy
            )
        default:
            return self
        }
    }
}

struct DiagnosticRegionCounts: Codable, Equatable, Sendable {
    var sentinel: Int
    var persistent: Int
    var dynamic: Int

    init(sentinel: Int = 0, persistent: Int = 0, dynamic: Int = 0) {
        self.sentinel = sentinel
        self.persistent = persistent
        self.dynamic = dynamic
    }

    var total: Int {
        sentinel + persistent + dynamic
    }

    fileprivate var sanitized: DiagnosticRegionCounts {
        DiagnosticRegionCounts(
            sentinel: DiagnosticPolicy.boundedCount(sentinel, maximum: 1),
            persistent: DiagnosticPolicy.boundedCount(persistent, maximum: 16),
            dynamic: DiagnosticPolicy.boundedCount(dynamic, maximum: 3)
        )
    }
}

struct DiagnosticSnapshot: Codable, Equatable, Sendable {
    private(set) var schemaVersion = DiagnosticPolicy.schemaVersion
    fileprivate(set) var revision: UInt64 = 0
    private(set) var events: [DiagnosticEventKind: DiagnosticEvent] = [:]
    private(set) var locationAuthorization = DiagnosticLocationAuthorization.unknown
    private(set) var preciseLocationEnabled: Bool?
    private(set) var notificationSettings: NotificationSettingsSnapshot?
    private(set) var currentReminderStage = DiagnosticReminderStage.none
    private(set) var lastAcceptedLocationAgeSeconds: Double?
    private(set) var lastAcceptedLocationAccuracyMeters: Double?
    private(set) var desiredRegionCounts = DiagnosticRegionCounts()
    private(set) var activeRegionCounts = DiagnosticRegionCounts()
    private(set) var obsoleteRegionCount = 0
    private(set) var failedRegionCount = 0
    private(set) var uncoveredSiteNames: [String] = []
    private(set) var maximumRegionRadiusMeters = 0.0
    private(set) var wasBackgroundLocationLaunch = false

    var activeRegionCountIncludingObsolete: Int {
        activeRegionCounts.total + obsoleteRegionCount
    }

    @discardableResult
    mutating func record(_ event: DiagnosticEvent, now: Date = Date()) -> Bool {
        guard let event = event.sanitized(now: now) else { return false }
        if let previous = events[event.kind], previous.date > event.date {
            return false
        }

        events[event.kind] = event
        switch event {
        case .locationAccepted(_, let age, let accuracy):
            lastAcceptedLocationAgeSeconds = age
            lastAcceptedLocationAccuracyMeters = accuracy
        case .backgroundLaunch(_, let wasLocationLaunch):
            self.wasBackgroundLocationLaunch = wasLocationLaunch
        default:
            break
        }
        return true
    }

    fileprivate mutating func apply(
        _ mutation: DiagnosticMutation,
        now: Date
    ) -> Bool {
        let before = self
        switch mutation {
        case .record(let event):
            guard record(event, now: now) else { return false }
        case .locationAuthorization(let authorization, let precise):
            locationAuthorization = authorization
            preciseLocationEnabled = precise
        case .notificationAssessment(let date, let settings):
            let result = DiagnosticScheduleOutcomePolicy.assessment(settings: settings)
            guard record(
                .notificationAssessment(date: date, result: result),
                now: now
            ) else {
                return false
            }
            notificationSettings = settings
        case .regionSummary(
            let desired,
            let active,
            let obsoleteCount,
            let failedCount,
            let uncoveredSiteNames,
            let maximumRegionRadiusMeters
        ):
            desiredRegionCounts = desired.sanitized
            activeRegionCounts = active.sanitized
            let remainingActiveSlots = max(
                0,
                DiagnosticPolicy.maximumRegionCount - activeRegionCounts.total
            )
            obsoleteRegionCount = DiagnosticPolicy.boundedCount(
                obsoleteCount,
                maximum: remainingActiveSlots
            )
            self.failedRegionCount = DiagnosticPolicy.boundedCount(failedCount)
            self.uncoveredSiteNames = DiagnosticPolicy.allowlistedSiteNames(
                uncoveredSiteNames
            )
            if let radius = DiagnosticPolicy.boundedMetric(
                maximumRegionRadiusMeters,
                maximum: DiagnosticPolicy.maximumRegionRadiusMeters
            ) {
                self.maximumRegionRadiusMeters = radius
            }
        case .reminderState(let stage):
            currentReminderStage = stage
        }
        return self != before
    }

    fileprivate func sanitizedForPersistence(
        now: Date,
        rebaseRevision: Bool = false
    ) -> DiagnosticSnapshot? {
        guard schemaVersion == DiagnosticPolicy.schemaVersion else { return nil }
        var result = DiagnosticSnapshot()
        // Revision orders in-process main publication only. It is not trusted
        // persisted domain state and must be rebased after every load.
        result.revision = rebaseRevision
            ? 0
            : min(revision, DiagnosticPolicy.maximumRevision)
        result.locationAuthorization = locationAuthorization
        result.preciseLocationEnabled = preciseLocationEnabled
        result.notificationSettings = notificationSettings
        result.currentReminderStage = currentReminderStage
        result.desiredRegionCounts = desiredRegionCounts.sanitized
        result.activeRegionCounts = activeRegionCounts.sanitized
        let remainingActiveSlots = max(
            0,
            DiagnosticPolicy.maximumRegionCount - result.activeRegionCounts.total
        )
        result.obsoleteRegionCount = DiagnosticPolicy.boundedCount(
            obsoleteRegionCount,
            maximum: remainingActiveSlots
        )
        result.failedRegionCount = DiagnosticPolicy.boundedCount(failedRegionCount)
        result.uncoveredSiteNames = DiagnosticPolicy.allowlistedSiteNames(
            uncoveredSiteNames
        )
        result.maximumRegionRadiusMeters = DiagnosticPolicy.boundedMetric(
            maximumRegionRadiusMeters,
            maximum: DiagnosticPolicy.maximumRegionRadiusMeters
        ) ?? 0

        for kind in DiagnosticEventKind.allCases {
            guard let event = events[kind] else { continue }
            // A device clock rollback can make a previously recorded event
            // appear slightly future-dated. Keep five minutes of skew, but
            // drop farther-future data so it cannot pin that event kind.
            _ = result.record(event, now: now)
        }
        return result
    }
}

enum DiagnosticMutation: Sendable {
    case record(DiagnosticEvent)
    case locationAuthorization(
        DiagnosticLocationAuthorization,
        preciseLocationEnabled: Bool?
    )
    case notificationAssessment(date: Date, settings: NotificationSettingsSnapshot)
    case regionSummary(
        desired: DiagnosticRegionCounts,
        active: DiagnosticRegionCounts,
        obsoleteCount: Int,
        failedCount: Int,
        uncoveredSiteNames: [String],
        maximumRegionRadiusMeters: Double
    )
    case reminderState(stage: DiagnosticReminderStage)
}

enum DiagnosticSnapshotCodecError: Error {
    case unsupportedSchema
    case oversizedPayload
}

enum DiagnosticSnapshotCodec {
    static func encode(
        _ snapshot: DiagnosticSnapshot,
        now: Date = Date()
    ) throws -> Data {
        guard let sanitized = snapshot.sanitizedForPersistence(now: now) else {
            throw DiagnosticSnapshotCodecError.unsupportedSchema
        }
        let data = try JSONEncoder().encode(sanitized)
        guard data.count <= DiagnosticPolicy.maximumEncodedBytes else {
            throw DiagnosticSnapshotCodecError.oversizedPayload
        }
        return data
    }

    static func decode(
        _ data: Data,
        now: Date = Date()
    ) -> DiagnosticSnapshot? {
        guard data.count <= DiagnosticPolicy.maximumEncodedBytes else { return nil }
        guard let decoded = try? JSONDecoder().decode(DiagnosticSnapshot.self, from: data),
              let sanitized = decoded.sanitizedForPersistence(
                now: now,
                rebaseRevision: true
              ),
              let reencoded = try? encode(sanitized, now: now),
              reencoded.count <= DiagnosticPolicy.maximumEncodedBytes else { return nil }
        return sanitized
    }
}

enum DiagnosticPersistenceKey {
    static let current = "diagnostics.latest.v2"
    static let legacy = "diagnostics.latest.v1"
}

protocol DiagnosticDataPersisting: AnyObject {
    func data(forKey key: String) -> Data?
    @discardableResult func persist(_ data: Data, forKey key: String) -> Bool
    func removeData(forKey key: String)
}

final class DiagnosticStore: @unchecked Sendable {
    private let serialQueue: DispatchQueue
    private let publicationQueue: DispatchQueue
    private let persistence: DiagnosticDataPersisting
    private let publish: (DiagnosticSnapshot) -> Void
    private let now: () -> Date
    private var state: DiagnosticSnapshot

    init(
        persistence: DiagnosticDataPersisting,
        publicationQueue: DispatchQueue = .main,
        now: @escaping () -> Date = Date.init,
        publish: @escaping (DiagnosticSnapshot) -> Void = { _ in }
    ) {
        self.persistence = persistence
        self.publicationQueue = publicationQueue
        self.publish = publish
        self.now = now
        serialQueue = DispatchQueue(label: "AggieParkPlace.DiagnosticStore")

        var initial = DiagnosticSnapshot()
        serialQueue.sync {
            persistence.removeData(forKey: DiagnosticPersistenceKey.legacy)
            guard let stored = persistence.data(forKey: DiagnosticPersistenceKey.current) else {
                return
            }
            let referenceDate = now()
            guard let loaded = DiagnosticSnapshotCodec.decode(stored, now: referenceDate),
                  let sanitized = try? DiagnosticSnapshotCodec.encode(
                    loaded,
                    now: referenceDate
                  ),
                  persistence.persist(
                    sanitized,
                    forKey: DiagnosticPersistenceKey.current
                  ) else {
                persistence.removeData(forKey: DiagnosticPersistenceKey.current)
                return
            }
            initial = loaded
        }
        state = initial
    }

    var snapshot: DiagnosticSnapshot {
        serialQueue.sync { state }
    }

    func submit(_ mutation: DiagnosticMutation) {
        serialQueue.async { [self] in
            let referenceDate = now()
            guard var candidate = state.sanitizedForPersistence(
                now: referenceDate
            ) else { return }
            let changedBySanitization = candidate != state
            let changedByMutation = candidate.apply(
                mutation,
                now: referenceDate
            )
            guard changedBySanitization || changedByMutation else { return }
            candidate.revision = min(
                DiagnosticPolicy.maximumRevision,
                state.revision + 1
            )
            guard candidate.revision > state.revision,
                  let finalized = candidate.sanitizedForPersistence(
                    now: referenceDate
                  ),
                  let data = try? DiagnosticSnapshotCodec.encode(
                    finalized,
                    now: referenceDate
                  ),
                  persistence.persist(data, forKey: DiagnosticPersistenceKey.current) else {
                return
            }

            state = finalized
            publicationQueue.async { [publish] in
                publish(finalized)
            }
        }
    }
}

final class DiagnosticPublicationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPublishedRevision: UInt64 = 0

    func accepts(revision: UInt64) -> Bool {
        lock.withLock {
            guard revision > lastPublishedRevision else { return false }
            lastPublishedRevision = revision
            return true
        }
    }
}

final class NotificationObservationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var lastIssued: UInt64 = 0
    private var lastAccepted: UInt64 = 0

    func begin() -> UInt64 {
        lock.withLock {
            precondition(
                lastIssued < UInt64.max,
                "Notification observation generation exhausted"
            )
            lastIssued += 1
            return lastIssued
        }
    }

    func accepts(_ observation: UInt64) -> Bool {
        lock.withLock {
            guard observation > lastAccepted,
                  observation <= lastIssued else { return false }
            lastAccepted = observation
            return true
        }
    }
}

struct DiagnosticTestNotification: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
    let categoryIdentifier: String
    let userInfo: [String: String]
    let delay: TimeInterval
}

enum DiagnosticTestNotificationFactory {
    static func make(id: UUID = UUID()) -> DiagnosticTestNotification {
        DiagnosticTestNotification(
            identifier: "diagnostic.test.\(id.uuidString)",
            title: "Parking notification test",
            body: "If you can see this, local notifications are reaching this iPhone.",
            categoryIdentifier: "",
            userInfo: [:],
            delay: 5
        )
    }
}

enum DiagnosticScheduleOutcomePolicy {
    static func assessment(
        settings: NotificationSettingsSnapshot
    ) -> DiagnosticNotificationAssessmentResult {
        let assessment = NotificationDeliveryPolicy.assess(settings)
        guard assessment.canSchedule else { return .blockedNotAuthorized }
        guard assessment.canPresentVisibly else { return .blockedNotVisible }
        return assessment.limitations.isEmpty
            ? .ready
            : .visiblyDeliverableWithLimitations
    }

    static func classify(
        settings: NotificationSettingsSnapshot,
        addErrorOccurred: Bool
    ) -> DiagnosticScheduleResult {
        let assessment = NotificationDeliveryPolicy.assess(settings)
        guard assessment.canSchedule else { return .blockedNotAuthorized }
        guard assessment.canPresentVisibly else { return .blockedNotVisible }
        return addErrorOccurred ? .addFailed : .scheduled
    }
}

enum DiagnosticNotificationResponsePolicy {
    static let identifierPrefix = "diagnostic.test."

    static func isStateNeutral(identifier: String) -> Bool {
        identifier.hasPrefix(identifierPrefix)
    }
}
