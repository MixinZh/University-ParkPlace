import Foundation

protocol AppClock {
    var now: Date { get }
}

struct SystemClock: AppClock {
    var now: Date { Date() }
}

protocol ParkingDayCalculating {
    func identifier(for date: Date) -> String
    func nextBoundary(after date: Date) -> Date
}

struct PacificParkingCalendar: ParkingDayCalculating {
    private static let pacificTimeZone: TimeZone = {
        guard let timeZone = TimeZone(identifier: "America/Los_Angeles") else {
            preconditionFailure("America/Los_Angeles time zone is unavailable")
        }
        return timeZone
    }()

    func identifier(for date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year,
              let month = components.month,
              let day = components.day else {
            preconditionFailure("Unable to derive a Pacific parking day")
        }
        return String(
            format: "%04d-%02d-%02d",
            locale: Locale(identifier: "en_US_POSIX"),
            year,
            month,
            day
        )
    }

    func nextBoundary(after date: Date) -> Date {
        let start = calendar.startOfDay(for: date)
        guard let boundary = calendar.date(byAdding: .day, value: 1, to: start),
              boundary > date else {
            preconditionFailure("Unable to derive the next Pacific midnight")
        }
        return boundary
    }

    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.locale = Locale(identifier: "en_US_POSIX")
        result.timeZone = Self.pacificTimeZone
        return result
    }
}

enum ReminderRole: String, Codable, CaseIterable, Hashable, Sendable {
    case initial
    case second
    case final
}

enum ReminderStage: String, Codable, Equatable, Sendable {
    case initialScheduled
    case secondScheduled
    case finalScheduled
    case completed
}

struct ReminderChain: Equatable, Sendable {
    var chainID: UUID
    var flowDay: String
    var createdAt: Date
    var expiresAt: Date
    var stage: ReminderStage
    var pendingRequestIDs: [ReminderRole: String]
}

struct ReminderActionContext: Codable, Equatable, Sendable {
    var requestID: String
    var chainID: UUID
    var flowDay: String
    var role: ReminderRole
}

enum ReminderActionResult: Equatable, Sendable {
    case accepted
    case rejected
}

enum ReminderLifecycleEntry: String, CaseIterable, Equatable, Sendable {
    case applicationLaunch
    case foreground
    case backgroundLocationLaunch
    case significantTimeChange
}

enum ReminderNotificationMetadata {
    static let chainIDKey = "reminder.chainID"
    static let flowDayKey = "reminder.flowDay"
    static let roleKey = "reminder.role"

    static func encode(_ context: ReminderActionContext) -> [AnyHashable: Any] {
        [
            chainIDKey: context.chainID.uuidString,
            flowDayKey: context.flowDay,
            roleKey: context.role.rawValue
        ]
    }

    static func decode(
        userInfo: [AnyHashable: Any],
        requestID: String
    ) -> ReminderActionContext? {
        guard isValidRequestID(requestID),
              let rawChainID = userInfo[chainIDKey] as? String,
              let chainID = UUID(uuidString: rawChainID),
              let flowDay = userInfo[flowDayKey] as? String,
              isValidFlowDay(flowDay),
              let rawRole = userInfo[roleKey] as? String,
              let role = ReminderRole(rawValue: rawRole) else {
            return nil
        }
        return ReminderActionContext(
            requestID: requestID,
            chainID: chainID,
            flowDay: flowDay,
            role: role
        )
    }

    private static func isValidRequestID(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= ReminderChainCodec.maximumRequestIDLength
    }

    private static func isValidFlowDay(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10 else { return false }
        for index in bytes.indices {
            if index == 4 || index == 7 {
                guard bytes[index] == 45 else { return false }
            } else if !(48...57).contains(bytes[index]) {
                return false
            }
        }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(
            from: DateComponents(year: year, month: month, day: day)
        ) else { return false }
        let roundTrip = calendar.dateComponents(
            [.year, .month, .day],
            from: date
        )
        return roundTrip.year == year
            && roundTrip.month == month
            && roundTrip.day == day
    }
}

enum ReminderNotificationAction: Equatable, Sendable {
    case paid
    case snooze
    case open
}

enum ReminderNotificationResponseDisposition: Equatable, Sendable {
    case stateNeutral
    case route(ReminderNotificationAction)
    case rejectMalformedReminder
}

enum ReminderNotificationResponsePolicy {
    static let defaultActionIdentifier = "com.apple.UNNotificationDefaultActionIdentifier"
    static let dismissActionIdentifier = "com.apple.UNNotificationDismissActionIdentifier"

    static func classify(
        requestIdentifier: String,
        categoryIdentifier: String,
        actionIdentifier: String,
        context: ReminderActionContext?
    ) -> ReminderNotificationResponseDisposition {
        if requestIdentifier.hasPrefix("diagnostic.test."),
           !requestIdentifier.isEmpty {
            return .stateNeutral
        }
        if actionIdentifier == dismissActionIdentifier {
            return .stateNeutral
        }
        guard categoryIdentifier == "PAY_DECIDE"
                || categoryIdentifier == "PAY_OPEN" else {
            return .stateNeutral
        }
        guard let context,
              context.requestID == requestIdentifier else {
            return .rejectMalformedReminder
        }

        switch (categoryIdentifier, actionIdentifier, context.role) {
        case ("PAY_DECIDE", "PAY_MARK_PAID", .initial),
             ("PAY_DECIDE", "PAY_MARK_PAID", .second):
            return .route(.paid)
        case ("PAY_DECIDE", "PAY_REMIND_LATER", .initial),
             ("PAY_DECIDE", "PAY_REMIND_LATER", .second):
            return .route(.snooze)
        case ("PAY_DECIDE", defaultActionIdentifier, .initial),
             ("PAY_DECIDE", defaultActionIdentifier, .second),
             ("PAY_OPEN", defaultActionIdentifier, .final):
            return .route(.open)
        default:
            return .rejectMalformedReminder
        }
    }
}

enum ReminderTriggerDatePolicy {
    static let minimumLeadTime: TimeInterval = 1

    static func safelyFutureDate(
        requested: Date,
        observedAt: Date,
        expiresAt: Date?
    ) -> Date? {
        let requestedSeconds = requested.timeIntervalSince1970
        let observedSeconds = observedAt.timeIntervalSince1970
        guard requestedSeconds.isFinite,
              observedSeconds.isFinite else { return nil }

        let earliestWholeSecond = ceil(observedSeconds + minimumLeadTime)
        let requestedWholeSecond = ceil(requestedSeconds)
        let candidateSeconds = max(earliestWholeSecond, requestedWholeSecond)
        guard candidateSeconds.isFinite else { return nil }
        let candidate = Date(timeIntervalSince1970: candidateSeconds)
        guard candidate > observedAt else { return nil }

        if let expiresAt {
            let expirySeconds = expiresAt.timeIntervalSince1970
            guard expirySeconds.isFinite, candidate < expiresAt else { return nil }
        }
        return candidate
    }
}

enum ReminderChainLoadResult: Equatable, Sendable {
    case empty
    case loaded(ReminderChain)
    case corrupt(knownRequestIDs: [String])
}

protocol ReminderChainPersisting: AnyObject {
    func load() -> ReminderChainLoadResult
    func save(_ chain: ReminderChain) throws

    // Each transition owns a durable lease before it can schedule or replace.
    func loadCleanupJournal() -> ReminderCleanupJournalSnapshot
    func recordCleanupCandidates(
        _ requestIDs: [String],
        owner: UUID
    ) throws

    // A release can affect only the lease created by the same transition.
    func subtractCleanupCandidates(
        _ requestIDs: [String],
        owner: UUID
    ) throws

    // Repair only journal-owned keys after exact reconciliation ownership is
    // rechecked; the durable main chain is deliberately out of scope.
    func clearCleanupJournal() throws

    // Main-chain cleanup deliberately preserves the transition journal.
    func clear()
    func clearAllOwnedState()
}

protocol ReminderKeyValuePersisting: AnyObject {
    func data(forKey key: String) -> Data?
    func stringArray(forKey key: String) -> [String]?
    func string(forKey key: String) -> String?
    func containsValue(forKey key: String) -> Bool

    @discardableResult
    func persist(_ data: Data, forKey key: String) -> Bool

    @discardableResult
    func persist(_ strings: [String], forKey key: String) -> Bool

    func removeValue(forKey key: String)
}

enum ReminderChainStoreError: Error, Equatable {
    case persistenceFailure
    case invalidCleanupCandidate
    case cleanupJournalCapacityExceeded
}

struct ReminderCleanupLease: Equatable, Sendable {
    let token: UUID
    let requestIDs: [String]

    init(token: UUID, requestIDs: [String]) {
        self.token = token
        self.requestIDs = Array(Set(requestIDs)).sorted()
    }
}

struct ReminderCleanupJournalSnapshot: Equatable, Sendable {
    static let empty = ReminderCleanupJournalSnapshot(leases: [])

    let leases: [ReminderCleanupLease]
    let requestIDs: [String]
    let requiresReset: Bool

    init(
        leases: [ReminderCleanupLease],
        requiresReset: Bool = false
    ) {
        self.leases = leases.sorted {
            $0.token.uuidString < $1.token.uuidString
        }
        requestIDs = Array(Set(leases.flatMap(\.requestIDs))).sorted()
        self.requiresReset = requiresReset
    }

    var isEmpty: Bool { leases.isEmpty }

    func contains(_ requestID: String) -> Bool {
        requestIDs.contains(requestID)
    }
}

enum ReminderCleanupJournal {
    static let schemaVersion = 2
    static let maximumLeaseCount =
        ReminderChainCodec.maximumRecoverableRequestIDs
    static let maximumEncodedBytes = 64 * 1_024
    static let legacyLeaseToken = UUID(
        uuidString: "00000000-0000-0000-0000-000000000001"
    )!

    private struct Envelope: Codable {
        let schemaVersion: Int
        let leases: [LeaseRecord]
    }

    private struct LeaseRecord: Codable {
        let token: String
        let requestIDs: [String]
    }

    static func canonicalIDs(_ values: [String]) -> [String] {
        Array(Set(values.filter(isValidRequestID)))
            .sorted()
            .prefix(ReminderChainCodec.maximumRecoverableRequestIDs)
            .map { $0 }
    }

    static func validatedCanonicalIDs(
        _ values: [String]
    ) throws -> [String] {
        guard values.allSatisfy(isValidRequestID) else {
            throw ReminderChainStoreError.invalidCleanupCandidate
        }
        return Array(Set(values)).sorted()
    }

    static func encode(
        _ snapshot: ReminderCleanupJournalSnapshot
    ) throws -> Data {
        try validate(snapshot)
        let envelope = Envelope(
            schemaVersion: schemaVersion,
            leases: snapshot.leases.map {
                LeaseRecord(
                    token: $0.token.uuidString,
                    requestIDs: $0.requestIDs
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(envelope)
        guard data.count <= maximumEncodedBytes else {
            throw ReminderChainStoreError.cleanupJournalCapacityExceeded
        }
        return data
    }

    static func decode(_ data: Data) -> ReminderCleanupJournalSnapshot? {
        guard data.count <= maximumEncodedBytes,
              let envelope = try? JSONDecoder().decode(
                Envelope.self,
                from: data
              ),
              envelope.schemaVersion == schemaVersion,
              envelope.leases.count <= maximumLeaseCount else { return nil }

        var tokens = Set<UUID>()
        var leases: [ReminderCleanupLease] = []
        for record in envelope.leases {
            guard let token = UUID(uuidString: record.token),
                  tokens.insert(token).inserted,
                  !record.requestIDs.isEmpty,
                  let canonical = try? validatedCanonicalIDs(
                    record.requestIDs
                  ),
                  canonical == record.requestIDs else { return nil }
            leases.append(
                ReminderCleanupLease(token: token, requestIDs: canonical)
            )
        }
        let snapshot = ReminderCleanupJournalSnapshot(leases: leases)
        guard (try? validate(snapshot)) != nil else { return nil }
        return snapshot
    }

    static func validate(
        _ snapshot: ReminderCleanupJournalSnapshot
    ) throws {
        guard !snapshot.requiresReset,
              snapshot.leases.count <= maximumLeaseCount,
              Set(snapshot.leases.map(\.token)).count
                == snapshot.leases.count,
              snapshot.requestIDs.count
                <= ReminderChainCodec.maximumRecoverableRequestIDs else {
            throw ReminderChainStoreError.cleanupJournalCapacityExceeded
        }
        for lease in snapshot.leases {
            let canonical = try validatedCanonicalIDs(lease.requestIDs)
            guard !canonical.isEmpty, canonical == lease.requestIDs else {
                throw ReminderChainStoreError.invalidCleanupCandidate
            }
        }
    }

    static func isValidRequestID(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= ReminderChainCodec.maximumRequestIDLength
    }
}

final class ReminderChainStore: ReminderChainPersisting {
    static let payloadKey = "router.chain.v2"
    static let shadowKey = "router.chain.v2.pendingIDs"
    static let cleanupJournalKey = "router.cleanupJournal.v2"
    static let cleanupJournalResetBackupKey =
        "router.cleanupJournal.v2.resetBackup"
    static let legacyCleanupJournalKey =
        "router.cleanupJournal.v1.pendingIDs"
    static let legacyKeys = ReminderLegacyMigration.allKeys
    static let mainChainOwnedKeys = [payloadKey, shadowKey] + legacyKeys
    static let ownedKeys = mainChainOwnedKeys + [
        cleanupJournalKey,
        cleanupJournalResetBackupKey,
        legacyCleanupJournalKey
    ]

    private enum CurrentCleanupJournal {
        case absent
        case valid(ReminderCleanupJournalSnapshot)
        case corrupt
    }

    private struct LegacyCleanupJournal {
        let lease: ReminderCleanupLease?
        let isPresent: Bool
        let requiresReset: Bool
    }

    private let persistence: ReminderKeyValuePersisting
    private let lock = NSLock()

    init(persistence: ReminderKeyValuePersisting) {
        self.persistence = persistence
    }

    func load() -> ReminderChainLoadResult {
        lock.lock()
        defer { lock.unlock() }
        return loadMainChainLocked()
    }

    private func loadMainChainLocked() -> ReminderChainLoadResult {
        let payloadExists = persistence.containsValue(forKey: Self.payloadKey)
        let shadowExists = persistence.containsValue(forKey: Self.shadowKey)
        let payload = persistence.data(forKey: Self.payloadKey)
        let shadow = persistence.stringArray(forKey: Self.shadowKey)
        let malformedCurrentValue = (payloadExists && payload == nil)
            || (shadowExists && shadow == nil)

        var current = ReminderChainCodec.decode(
            data: payload,
            shadowPendingIDs: shadow ?? []
        )
        if malformedCurrentValue, current == .empty {
            current = .corrupt(knownRequestIDs: [])
        }

        let legacyPresent = Self.legacyKeys.contains {
            persistence.containsValue(forKey: $0)
        }
        guard legacyPresent else { return current }

        let legacyIDs = ReminderLegacyMigration.pendingIDs(
            in: Dictionary(
                uniqueKeysWithValues: Self.legacyKeys.compactMap { key in
                    persistence.string(forKey: key).map { (key, $0) }
                }
            )
        )
        let currentIDs: [String]
        switch current {
        case .empty:
            currentIDs = []
        case .loaded(let chain):
            currentIDs = Array(chain.pendingRequestIDs.values)
        case .corrupt(let knownRequestIDs):
            currentIDs = knownRequestIDs
        }
        return .corrupt(
            knownRequestIDs: recoveryUnion(
                prioritizing: currentIDs,
                then: legacyIDs
            )
        )
    }

    func save(_ chain: ReminderChain) throws {
        let payload = try ReminderChainCodec.encode(chain)
        lock.lock()
        defer { lock.unlock() }
        let previousPayloadExisted = persistence.containsValue(
            forKey: Self.payloadKey
        )
        let previousPayload = persistence.data(forKey: Self.payloadKey)
        let previousShadowExisted = persistence.containsValue(
            forKey: Self.shadowKey
        )
        let previousShadow = persistence.stringArray(forKey: Self.shadowKey)
        guard persistence.persist(
            payload.shadowPendingIDs,
            forKey: Self.shadowKey
        ) else {
            restoreStringsLocked(
                previousShadow,
                existed: previousShadowExisted,
                forKey: Self.shadowKey
            )
            throw ReminderChainStoreError.persistenceFailure
        }
        guard persistence.persist(payload.data, forKey: Self.payloadKey) else {
            restoreDataLocked(
                previousPayload,
                existed: previousPayloadExisted,
                forKey: Self.payloadKey
            )
            restoreStringsLocked(
                previousShadow,
                existed: previousShadowExisted,
                forKey: Self.shadowKey
            )
            throw ReminderChainStoreError.persistenceFailure
        }
    }

    func loadCleanupJournal() -> ReminderCleanupJournalSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return loadCleanupJournalLocked()
    }

    func recordCleanupCandidates(
        _ requestIDs: [String],
        owner: UUID
    ) throws {
        let requested = try ReminderCleanupJournal.validatedCanonicalIDs(
            requestIDs
        )
        guard !requested.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }
        let state = try cleanupJournalForMutationLocked()
        var leases = state.snapshot.leases
        if let index = leases.firstIndex(where: { $0.token == owner }) {
            let union = Array(
                Set(leases[index].requestIDs + requested)
            ).sorted()
            leases[index] = ReminderCleanupLease(
                token: owner,
                requestIDs: union
            )
        } else {
            leases.append(
                ReminderCleanupLease(token: owner, requestIDs: requested)
            )
        }
        let next = ReminderCleanupJournalSnapshot(leases: leases)
        try ReminderCleanupJournal.validate(next)
        guard next != state.snapshot || state.legacyPresent else { return }
        try persistCleanupJournalLocked(
            next,
            removeLegacy: state.legacyPresent
        )
    }

    func subtractCleanupCandidates(
        _ requestIDs: [String],
        owner: UUID
    ) throws {
        let requested = Set(
            try ReminderCleanupJournal.validatedCanonicalIDs(requestIDs)
        )
        guard !requested.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }
        let state = try cleanupJournalForMutationLocked()
        guard let index = state.snapshot.leases.firstIndex(
            where: { $0.token == owner }
        ) else { return }

        var leases = state.snapshot.leases
        let remaining = leases[index].requestIDs.filter {
            !requested.contains($0)
        }
        if remaining.isEmpty {
            leases.remove(at: index)
        } else if remaining == leases[index].requestIDs {
            return
        } else {
            leases[index] = ReminderCleanupLease(
                token: owner,
                requestIDs: remaining
            )
        }
        try persistCleanupJournalLocked(
            ReminderCleanupJournalSnapshot(leases: leases),
            removeLegacy: state.legacyPresent
        )
    }

    func clearCleanupJournal() throws {
        lock.lock()
        defer { lock.unlock() }

        let currentData = persistence.data(forKey: Self.cleanupJournalKey)
        let existingBackup = persistence.data(
            forKey: Self.cleanupJournalResetBackupKey
        )
        let recoverableData = currentData ?? existingBackup

        if let recoverableData {
            guard persistence.persist(
                recoverableData,
                forKey: Self.cleanupJournalResetBackupKey
            ), persistence.data(
                forKey: Self.cleanupJournalResetBackupKey
            ) == recoverableData else {
                throw ReminderChainStoreError.persistenceFailure
            }
        }

        persistence.removeValue(forKey: Self.cleanupJournalKey)
        guard !persistence.containsValue(forKey: Self.cleanupJournalKey) else {
            throw ReminderChainStoreError.persistenceFailure
        }

        persistence.removeValue(forKey: Self.legacyCleanupJournalKey)
        guard !persistence.containsValue(
            forKey: Self.legacyCleanupJournalKey
        ) else {
            if let recoverableData,
               persistence.persist(
                recoverableData,
                forKey: Self.cleanupJournalKey
               ), persistence.data(
                forKey: Self.cleanupJournalKey
               ) == recoverableData {
                persistence.removeValue(
                    forKey: Self.cleanupJournalResetBackupKey
                )
            }
            throw ReminderChainStoreError.persistenceFailure
        }

        persistence.removeValue(
            forKey: Self.cleanupJournalResetBackupKey
        )
        guard !persistence.containsValue(
            forKey: Self.cleanupJournalResetBackupKey
        ) else {
            throw ReminderChainStoreError.persistenceFailure
        }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        for key in Self.mainChainOwnedKeys {
            persistence.removeValue(forKey: key)
        }
    }

    func clearAllOwnedState() {
        lock.lock()
        defer { lock.unlock() }
        for key in Self.ownedKeys {
            persistence.removeValue(forKey: key)
        }
    }

    private func loadCleanupJournalLocked()
        -> ReminderCleanupJournalSnapshot {
        let current = currentCleanupJournalLocked()
        let resetBackup = cleanupJournalStateLocked(
            forKey: Self.cleanupJournalResetBackupKey
        )
        let currentSnapshot: ReminderCleanupJournalSnapshot
        let currentRequiresReset: Bool
        switch current {
        case .absent:
            if case .valid(let backupSnapshot) = resetBackup {
                currentSnapshot = backupSnapshot
            } else {
                currentSnapshot = .empty
            }
            if case .absent = resetBackup {
                currentRequiresReset = false
            } else {
                currentRequiresReset = true
            }
        case .corrupt:
            if case .valid(let backupSnapshot) = resetBackup {
                currentSnapshot = backupSnapshot
            } else {
                currentSnapshot = .empty
            }
            currentRequiresReset = true
        case .valid(let snapshot):
            currentSnapshot = snapshot
            if case .absent = resetBackup {
                currentRequiresReset = false
            } else {
                currentRequiresReset = true
            }
        }

        let legacy = legacyCleanupJournalLocked()
        guard let legacyLease = legacy.lease else {
            return ReminderCleanupJournalSnapshot(
                leases: currentSnapshot.leases,
                requiresReset: currentRequiresReset
                    || legacy.requiresReset
            )
        }
        let merged: ReminderCleanupJournalSnapshot
        do {
            merged = try mergingLegacyLease(
                legacyLease,
                into: currentSnapshot
            )
        } catch {
            return ReminderCleanupJournalSnapshot(
                leases: currentSnapshot.isEmpty
                    ? [legacyLease]
                    : currentSnapshot.leases,
                requiresReset: true
            )
        }

        let resetRequired = currentRequiresReset || legacy.requiresReset
        guard !resetRequired else {
            return ReminderCleanupJournalSnapshot(
                leases: merged.leases,
                requiresReset: true
            )
        }
        if legacy.isPresent {
            do {
                try persistCleanupJournalLocked(
                    merged,
                    removeLegacy: true
                )
            } catch {
                // Recovery still exposes every validated lease even when the
                // opportunistic migration cannot be made durable yet.
            }
        }
        return merged
    }

    private func cleanupJournalForMutationLocked() throws -> (
        snapshot: ReminderCleanupJournalSnapshot,
        legacyPresent: Bool
    ) {
        guard case .absent = cleanupJournalStateLocked(
            forKey: Self.cleanupJournalResetBackupKey
        ) else {
            throw ReminderChainStoreError.persistenceFailure
        }
        let current: ReminderCleanupJournalSnapshot
        switch currentCleanupJournalLocked() {
        case .absent:
            current = .empty
        case .valid(let snapshot):
            current = snapshot
        case .corrupt:
            throw ReminderChainStoreError.persistenceFailure
        }

        let legacy = legacyCleanupJournalLocked()
        guard !legacy.requiresReset else {
            throw ReminderChainStoreError.persistenceFailure
        }
        guard let legacyLease = legacy.lease else {
            return (current, legacy.isPresent)
        }
        let merged = try mergingLegacyLease(
            legacyLease,
            into: current
        )
        return (merged, true)
    }

    private func currentCleanupJournalLocked() -> CurrentCleanupJournal {
        cleanupJournalStateLocked(forKey: Self.cleanupJournalKey)
    }

    private func cleanupJournalStateLocked(
        forKey key: String
    ) -> CurrentCleanupJournal {
        guard persistence.containsValue(forKey: key) else {
            return .absent
        }
        guard let data = persistence.data(forKey: key),
              let snapshot = ReminderCleanupJournal.decode(data) else {
            return .corrupt
        }
        return .valid(snapshot)
    }

    private func legacyCleanupJournalLocked() -> LegacyCleanupJournal {
        guard persistence.containsValue(
            forKey: Self.legacyCleanupJournalKey
        ) else {
            return LegacyCleanupJournal(
                lease: nil,
                isPresent: false,
                requiresReset: false
            )
        }
        guard let values = persistence.stringArray(
            forKey: Self.legacyCleanupJournalKey
        ) else {
            return LegacyCleanupJournal(
                lease: nil,
                isPresent: true,
                requiresReset: true
            )
        }
        let allValidRequestIDs = Array(
            Set(values.filter(ReminderCleanupJournal.isValidRequestID))
        ).sorted()
        let requestIDs = Array(
            allValidRequestIDs.prefix(
                ReminderChainCodec.maximumRecoverableRequestIDs
            )
        )
        return LegacyCleanupJournal(
            lease: requestIDs.isEmpty
                ? nil
                : ReminderCleanupLease(
                    token: ReminderCleanupJournal.legacyLeaseToken,
                    requestIDs: requestIDs
                ),
            isPresent: true,
            requiresReset: requestIDs.isEmpty
                || allValidRequestIDs.count
                    > ReminderChainCodec.maximumRecoverableRequestIDs
        )
    }

    private func mergingLegacyLease(
        _ legacy: ReminderCleanupLease,
        into snapshot: ReminderCleanupJournalSnapshot
    ) throws -> ReminderCleanupJournalSnapshot {
        var leases = snapshot.leases
        if let index = leases.firstIndex(
            where: { $0.token == legacy.token }
        ) {
            leases[index] = ReminderCleanupLease(
                token: legacy.token,
                requestIDs: leases[index].requestIDs + legacy.requestIDs
            )
        } else {
            leases.append(legacy)
        }
        let merged = ReminderCleanupJournalSnapshot(leases: leases)
        try ReminderCleanupJournal.validate(merged)
        return merged
    }

    private func persistCleanupJournalLocked(
        _ snapshot: ReminderCleanupJournalSnapshot,
        removeLegacy: Bool
    ) throws {
        let previousDataExisted = persistence.containsValue(
            forKey: Self.cleanupJournalKey
        )
        let previousData = persistence.data(forKey: Self.cleanupJournalKey)
        let previousLegacyExisted = persistence.containsValue(
            forKey: Self.legacyCleanupJournalKey
        )
        let previousLegacy = persistence.stringArray(
            forKey: Self.legacyCleanupJournalKey
        )

        do {
            if snapshot.isEmpty {
                persistence.removeValue(forKey: Self.cleanupJournalKey)
                guard !persistence.containsValue(
                    forKey: Self.cleanupJournalKey
                ) else {
                    throw ReminderChainStoreError.persistenceFailure
                }
            } else {
                let data = try ReminderCleanupJournal.encode(snapshot)
                guard persistence.persist(
                    data,
                    forKey: Self.cleanupJournalKey
                ), persistence.data(forKey: Self.cleanupJournalKey) == data else {
                    throw ReminderChainStoreError.persistenceFailure
                }
            }

            if removeLegacy {
                persistence.removeValue(
                    forKey: Self.legacyCleanupJournalKey
                )
                guard !persistence.containsValue(
                    forKey: Self.legacyCleanupJournalKey
                ) else {
                    throw ReminderChainStoreError.persistenceFailure
                }
            }
        } catch {
            restoreDataLocked(
                previousData,
                existed: previousDataExisted,
                forKey: Self.cleanupJournalKey
            )
            restoreStringsLocked(
                previousLegacy,
                existed: previousLegacyExisted,
                forKey: Self.legacyCleanupJournalKey
            )
            throw error
        }
    }

    private func restoreDataLocked(
        _ value: Data?,
        existed: Bool,
        forKey key: String
    ) {
        if existed, let value {
            _ = persistence.persist(value, forKey: key)
        } else {
            persistence.removeValue(forKey: key)
        }
    }

    private func restoreStringsLocked(
        _ value: [String]?,
        existed: Bool,
        forKey key: String
    ) {
        if existed, let value {
            _ = persistence.persist(value, forKey: key)
        } else {
            persistence.removeValue(forKey: key)
        }
    }

    private func canonicalRecoveryIDs(_ values: [String]) -> [String] {
        ReminderCleanupJournal.canonicalIDs(values)
    }

    private func recoveryUnion(
        prioritizing primaryValues: [String],
        then secondaryValues: [String]
    ) -> [String] {
        let primary = canonicalRecoveryIDs(primaryValues)
        let primarySet = Set(primary)
        let remaining = max(
            0,
            ReminderChainCodec.maximumRecoverableRequestIDs - primary.count
        )
        let secondary = canonicalRecoveryIDs(secondaryValues)
            .filter { !primarySet.contains($0) }
            .prefix(remaining)
        return (primary + secondary).sorted()
    }
}

protocol EnforcementAlertPresenting: AnyObject {
    func notifyEnforcementReport(count: Int)
}

struct ReminderChainPayload: Equatable, Sendable {
    let data: Data
    let shadowPendingIDs: [String]
}

enum ReminderChainCodecError: Error, Equatable {
    case invalidChain
    case oversizedPayload
}

enum ReminderChainCodec {
    static let schemaVersion = 2
    static let maximumPayloadBytes = 64 * 1_024
    static let maximumRequestIDLength = 256
    static let maximumRecoverableRequestIDs = 64
    static let minimumSupportedTimestamp = 0.0
    static let maximumSupportedTimestamp = 32_503_680_000.0

    private struct Envelope: Codable {
        let schemaVersion: Int
        let chainID: String
        let flowDay: String
        let createdAtSecondsSince1970: Double
        let expiresAtSecondsSince1970: Double
        let stage: String
        let requestIDs: [String: String]
    }

    static func encode(_ chain: ReminderChain) throws -> ReminderChainPayload {
        guard isValid(chain) else { throw ReminderChainCodecError.invalidChain }
        let envelope = Envelope(
            schemaVersion: schemaVersion,
            chainID: chain.chainID.uuidString,
            flowDay: chain.flowDay,
            createdAtSecondsSince1970: chain.createdAt.timeIntervalSince1970,
            expiresAtSecondsSince1970: chain.expiresAt.timeIntervalSince1970,
            stage: chain.stage.rawValue,
            requestIDs: Dictionary(
                uniqueKeysWithValues: chain.pendingRequestIDs.map {
                    ($0.key.rawValue, $0.value)
                }
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(envelope)
        guard data.count <= maximumPayloadBytes else {
            throw ReminderChainCodecError.oversizedPayload
        }
        return ReminderChainPayload(
            data: data,
            shadowPendingIDs: chain.pendingRequestIDs.values.sorted()
        )
    }

    static func decode(
        data: Data?,
        shadowPendingIDs: [String]
    ) -> ReminderChainLoadResult {
        let safeShadow = canonicalRecoverableIDs(shadowPendingIDs)
        guard let data else {
            return shadowPendingIDs.isEmpty
                ? .empty
                : .corrupt(knownRequestIDs: safeShadow)
        }

        let rawPayloadIDs = recoverablePayloadIDs(from: data)
        let recoverableUnion = recoveryUnion(
            prioritizing: rawPayloadIDs,
            then: safeShadow
        )
        guard data.count <= maximumPayloadBytes,
              shadowPendingIDs == safeShadow,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.schemaVersion == schemaVersion,
              let chainID = UUID(uuidString: envelope.chainID),
              isSupportedTimestamp(envelope.createdAtSecondsSince1970),
              isSupportedTimestamp(envelope.expiresAtSecondsSince1970),
              let stage = ReminderStage(rawValue: envelope.stage) else {
            return .corrupt(knownRequestIDs: recoverableUnion)
        }

        var requestIDs: [ReminderRole: String] = [:]
        for (rawRole, requestID) in envelope.requestIDs {
            guard let role = ReminderRole(rawValue: rawRole),
                  requestIDs[role] == nil else {
                return .corrupt(knownRequestIDs: recoverableUnion)
            }
            requestIDs[role] = requestID
        }

        let chain = ReminderChain(
            chainID: chainID,
            flowDay: envelope.flowDay,
            createdAt: Date(
                timeIntervalSince1970: envelope.createdAtSecondsSince1970
            ),
            expiresAt: Date(
                timeIntervalSince1970: envelope.expiresAtSecondsSince1970
            ),
            stage: stage,
            pendingRequestIDs: requestIDs
        )
        let payloadIDs = canonicalRecoverableIDs(Array(envelope.requestIDs.values))
        guard isValid(chain),
              payloadIDs.count == envelope.requestIDs.count,
              payloadIDs == safeShadow else {
            return .corrupt(knownRequestIDs: recoverableUnion)
        }
        return .loaded(chain)
    }

    private static func isValid(_ chain: ReminderChain) -> Bool {
        guard isSupportedTimestamp(chain.createdAt.timeIntervalSince1970),
              isSupportedTimestamp(chain.expiresAt.timeIntervalSince1970),
              chain.createdAt < chain.expiresAt else { return false }

        let day = PacificParkingCalendar()
        guard chain.flowDay == day.identifier(for: chain.createdAt),
              chain.expiresAt == day.nextBoundary(after: chain.createdAt),
              chain.pendingRequestIDs.count <= ReminderRole.allCases.count else {
            return false
        }

        let ids = Array(chain.pendingRequestIDs.values)
        guard ids.allSatisfy(isValidRequestID),
              Set(ids).count == ids.count else { return false }

        let roles = Set(chain.pendingRequestIDs.keys)
        switch chain.stage {
        case .initialScheduled:
            return roles == [.initial]
        case .secondScheduled:
            return roles.contains(.second)
                && roles.isSubset(of: [.initial, .second])
        case .finalScheduled:
            return roles == [.final]
        case .completed:
            return roles.isEmpty
        }
    }

    private static func isValidRequestID(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= maximumRequestIDLength
    }

    private static func canonicalRecoverableIDs(_ values: [String]) -> [String] {
        Array(Set(values.filter(isValidRequestID)))
            .sorted()
            .prefix(maximumRecoverableRequestIDs)
            .map { $0 }
    }

    private static func recoveryUnion(
        prioritizing payloadIDs: [String],
        then shadowIDs: [String]
    ) -> [String] {
        let payload = canonicalRecoverableIDs(payloadIDs)
        let payloadSet = Set(payload)
        let remainingCapacity = max(0, maximumRecoverableRequestIDs - payload.count)
        let shadow = canonicalRecoverableIDs(shadowIDs)
            .filter { !payloadSet.contains($0) }
            .prefix(remainingCapacity)
        return (payload + shadow).sorted()
    }

    private static func isSupportedTimestamp(_ value: Double) -> Bool {
        value.isFinite
            && (minimumSupportedTimestamp...maximumSupportedTimestamp).contains(value)
    }

    private static func recoverablePayloadIDs(from data: Data) -> [String] {
        guard data.count <= maximumPayloadBytes,
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any],
              let requestIDs = dictionary["requestIDs"] as? [String: Any] else {
            return []
        }
        return canonicalRecoverableIDs(
            requestIDs.values.compactMap { $0 as? String }
        )
    }
}

enum ReminderLegacyMigration {
    static let allKeys = [
        "router.flowDay",
        "router.flowStage",
        "router.lastNotifyAt",
        "router.pendingT0ID",
        "router.pending30ID",
        "router.pending60ID",
        "router.flowExpiration"
    ]

    static let pendingKeys = [
        "router.pendingT0ID",
        "router.pending30ID",
        "router.pending60ID"
    ]

    static func pendingIDs(in values: [String: String]) -> [String] {
        Array(
            Set(
                pendingKeys.compactMap { key -> String? in
                    guard let value = values[key],
                          !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          value.utf8.count <= ReminderChainCodec.maximumRequestIDLength else {
                        return nil
                    }
                    return value
                }
            )
        ).sorted()
    }
}
