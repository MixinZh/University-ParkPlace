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

enum ReminderChainLoadResult: Equatable, Sendable {
    case empty
    case loaded(ReminderChain)
    case corrupt(knownRequestIDs: [String])
}

protocol ReminderChainPersisting: AnyObject {
    func load() -> ReminderChainLoadResult
    func save(_ chain: ReminderChain) throws
    func clear()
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
