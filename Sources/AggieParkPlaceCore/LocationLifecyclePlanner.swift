import Foundation

enum LocationLaunchContext: Equatable, Sendable {
    case foreground
    case backgroundLocation
}

enum LocationAuthorization: Equatable, Sendable {
    case notDetermined
    case whenInUse
    case always
    case denied
    case restricted
}

enum LocationLifecycleEvent: Equatable, Sendable {
    case authorizationChanged
    case regionCallback
    case userInterfaceAppeared
}

enum LocationApplicationState: Equatable, Sendable {
    case active
    case inactive
    case background
}

enum LocationLaunchContextResolver {
    static func resolve(
        event: LocationLifecycleEvent,
        backgroundRecoveryOnly: Bool,
        applicationState: LocationApplicationState
    ) -> LocationLaunchContext {
        switch event {
        case .userInterfaceAppeared:
            return applicationState == .background ? .backgroundLocation : .foreground
        case .regionCallback:
            return applicationState == .active ? .foreground : .backgroundLocation
        case .authorizationChanged:
            if applicationState == .background { return .backgroundLocation }
            if applicationState == .inactive, backgroundRecoveryOnly {
                return .backgroundLocation
            }
            return .foreground
        }
    }
}

struct LocationLifecyclePlan: Equatable, Sendable {
    var stopSignificantChanges = false
    var stopPrecisionMode = false
    var requestWhenInUse = false
    var requestAlwaysUpgrade = false
    var startSignificantChanges = false
    var reconcilePersistentRegions = false
    var requestRegionStates = false
    var startForegroundFixBurst = false
    var refreshRegions = false
    var reportRegionMonitoringUnavailable = false
    var stopAllServices = false
    var offerSettingsRepair = false
}

enum LaunchPromptPolicy {
    static func allowsNotificationAuthorizationRequest(context: LocationLaunchContext) -> Bool {
        context == .foreground
    }
}

final class NotificationAuthorizationRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var requestInFlight = false

    func beginIfAllowed(context: LocationLaunchContext) -> Bool {
        guard LaunchPromptPolicy.allowsNotificationAuthorizationRequest(context: context) else {
            return false
        }
        return lock.withLock {
            guard !requestInFlight else { return false }
            requestInFlight = true
            return true
        }
    }

    func finish() {
        lock.withLock { requestInFlight = false }
    }
}

final class DynamicSearchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    private var activeGeneration: Int?

    var isSearching: Bool {
        lock.withLock { activeGeneration != nil }
    }

    @discardableResult
    func beginSearch() -> Int {
        lock.withLock {
            generation &+= 1
            activeGeneration = generation
            return generation
        }
    }

    func invalidate() {
        lock.withLock {
            generation &+= 1
            activeGeneration = nil
        }
    }

    func accepts(_ candidateGeneration: Int) -> Bool {
        lock.withLock { activeGeneration == candidateGeneration }
    }

    @discardableResult
    func completeIfCurrent(_ candidateGeneration: Int) -> Bool {
        lock.withLock {
            guard activeGeneration == candidateGeneration else { return false }
            activeGeneration = nil
            return true
        }
    }
}

enum LocationLifecycleAction: Equatable, Sendable {
    case stopSignificantChanges
    case stopPrecisionMode
    case requestWhenInUse
    case requestAlwaysUpgrade
    case startSignificantChanges
    case reconcilePersistentRegions
    case requestRegionStates
    case startForegroundFixBurst
    case refreshRegions
    case reportRegionMonitoringUnavailable
    case stopAllServices
    case offerSettingsRepair
}

protocol LocationLifecycleActionApplying: AnyObject {
    func apply(_ action: LocationLifecycleAction)
}

enum LocationLifecycleExecutor {
    static func execute(
        _ plan: LocationLifecyclePlan,
        using target: LocationLifecycleActionApplying
    ) {
        if plan.stopAllServices {
            target.apply(.stopAllServices)
            if plan.offerSettingsRepair { target.apply(.offerSettingsRepair) }
            return
        }
        if plan.stopSignificantChanges { target.apply(.stopSignificantChanges) }
        if plan.stopPrecisionMode { target.apply(.stopPrecisionMode) }
        if plan.requestWhenInUse { target.apply(.requestWhenInUse) }
        if plan.requestAlwaysUpgrade { target.apply(.requestAlwaysUpgrade) }
        if plan.startSignificantChanges { target.apply(.startSignificantChanges) }
        if plan.reconcilePersistentRegions { target.apply(.reconcilePersistentRegions) }
        if plan.requestRegionStates { target.apply(.requestRegionStates) }
        if plan.startForegroundFixBurst { target.apply(.startForegroundFixBurst) }
        if plan.refreshRegions { target.apply(.refreshRegions) }
        if plan.reportRegionMonitoringUnavailable {
            target.apply(.reportRegionMonitoringUnavailable)
        }
        if plan.offerSettingsRepair { target.apply(.offerSettingsRepair) }
    }
}

enum LocationLifecyclePlanner {
    static func plan(
        context: LocationLaunchContext,
        authorization: LocationAuthorization,
        regionMonitoringAvailable: Bool,
        significantChangesAvailable: Bool
    ) -> LocationLifecyclePlan {
        switch authorization {
        case .notDetermined:
            if context == .backgroundLocation {
                return LocationLifecyclePlan(stopAllServices: true)
            }
            return LocationLifecyclePlan(
                stopSignificantChanges: true,
                stopPrecisionMode: true,
                requestWhenInUse: true
            )
        case .whenInUse:
            let isForeground = context == .foreground
            return LocationLifecyclePlan(
                stopSignificantChanges: true,
                stopPrecisionMode: true,
                requestAlwaysUpgrade: isForeground,
                reconcilePersistentRegions: regionMonitoringAvailable,
                requestRegionStates: regionMonitoringAvailable,
                startForegroundFixBurst: isForeground,
                refreshRegions: isForeground && regionMonitoringAvailable,
                reportRegionMonitoringUnavailable: isForeground && !regionMonitoringAvailable
            )
        case .always:
            let isForeground = context == .foreground
            return LocationLifecyclePlan(
                startSignificantChanges: significantChangesAvailable,
                reconcilePersistentRegions: regionMonitoringAvailable,
                requestRegionStates: regionMonitoringAvailable,
                startForegroundFixBurst: isForeground,
                refreshRegions: isForeground && regionMonitoringAvailable,
                reportRegionMonitoringUnavailable: isForeground && !regionMonitoringAvailable
            )
        case .denied:
            return LocationLifecyclePlan(
                stopAllServices: true,
                offerSettingsRepair: context == .foreground
            )
        case .restricted:
            return LocationLifecyclePlan(stopAllServices: true)
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
