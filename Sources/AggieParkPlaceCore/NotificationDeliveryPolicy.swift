import Foundation
import Dispatch

enum NotificationAuthorization: String, Codable, Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case ephemeral
}

enum NotificationToggle: String, Codable, Equatable, Sendable {
    case unsupported
    case disabled
    case enabled
}

enum NotificationDeliveryLimitation: String, Codable, Equatable, Hashable, Sendable {
    case notAuthorized
    case provisionalDelivery
    case noVisibleDestination
    case alertsDisabled
    case soundDisabled
    case scheduledSummary
    case timeSensitiveDisabled
}

struct NotificationSettingsSnapshot: Codable, Equatable, Sendable {
    var authorization: NotificationAuthorization
    var alert: NotificationToggle
    var lockScreen: NotificationToggle
    var notificationCenter: NotificationToggle
    var sound: NotificationToggle
    var scheduledDelivery: NotificationToggle
    var timeSensitive: NotificationToggle

    static let fullyEnabled = NotificationSettingsSnapshot(
        authorization: .authorized,
        alert: .enabled,
        lockScreen: .enabled,
        notificationCenter: .enabled,
        sound: .enabled,
        scheduledDelivery: .disabled,
        timeSensitive: .enabled
    )
}

struct NotificationDeliveryAssessment: Equatable, Sendable {
    let canSchedule: Bool
    let canPresentVisibly: Bool
    let canInterruptImmediately: Bool
    let limitations: [NotificationDeliveryLimitation]
}

enum NotificationDeliveryPolicy {
    static func assess(
        _ settings: NotificationSettingsSnapshot
    ) -> NotificationDeliveryAssessment {
        let authorized: Bool
        switch settings.authorization {
        case .authorized, .provisional, .ephemeral:
            authorized = true
        case .notDetermined, .denied:
            authorized = false
        }

        let hasVisibleDestination = settings.alert == .enabled
            || settings.lockScreen == .enabled
            || settings.notificationCenter == .enabled

        // Keep this order stable: the UI and diagnostics present limitations
        // from most fundamental to most specific.
        var limitations: [NotificationDeliveryLimitation] = []
        if !authorized {
            limitations.append(.notAuthorized)
        }
        if settings.authorization == .provisional {
            limitations.append(.provisionalDelivery)
        }
        if authorized && !hasVisibleDestination {
            limitations.append(.noVisibleDestination)
        }
        if authorized && settings.alert == .disabled {
            limitations.append(.alertsDisabled)
        }
        if settings.sound == .disabled {
            limitations.append(.soundDisabled)
        }
        if settings.scheduledDelivery == .enabled,
           settings.timeSensitive != .enabled {
            limitations.append(.scheduledSummary)
        }
        if settings.timeSensitive == .disabled {
            limitations.append(.timeSensitiveDisabled)
        }

        let canPresentVisibly = authorized && hasVisibleDestination
        let canInterruptImmediately = canPresentVisibly
            && settings.alert == .enabled
            && settings.authorization != .provisional
            && (
                settings.scheduledDelivery != .enabled
                    || settings.timeSensitive == .enabled
            )

        return NotificationDeliveryAssessment(
            canSchedule: authorized,
            canPresentVisibly: canPresentVisibly,
            canInterruptImmediately: canInterruptImmediately,
            limitations: limitations
        )
    }
}

/// Orders asynchronous notification preparation against synchronous user
/// cancellation. Tokens exist only while a settings read is outstanding, so
/// the set remains bounded and never becomes durable suppression state.
final class NotificationSubmissionCoordinator: @unchecked Sendable {
    private let operationQueue = DispatchQueue(
        label: "AggieParkPlace.NotificationSubmissionCoordinator"
    )
    private var registeredIDs = Set<String>()

    func register(_ id: String) {
        operationQueue.sync {
            _ = registeredIDs.insert(id)
        }
    }

    @discardableResult
    func submitIfRegistered(
        _ id: String,
        operation: () -> Void
    ) -> Bool {
        operationQueue.sync {
            guard registeredIDs.remove(id) != nil else { return false }
            operation()
            return true
        }
    }

    func cancel(
        _ ids: [String],
        operation: () -> Void
    ) {
        operationQueue.sync {
            registeredIDs.subtract(Set(ids))
            operation()
        }
    }

    func discard(_ id: String) {
        operationQueue.sync {
            _ = registeredIDs.remove(id)
        }
    }
}
