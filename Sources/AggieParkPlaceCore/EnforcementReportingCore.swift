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
