import CoreLocation
import Foundation
import SwiftUI

@MainActor
protocol TicketManaging: AnyObject {
    var recentReportCount: Int { get }
    var enforcementReportingAvailable: Bool { get }
    var submissionState: EnforcementSubmissionState { get }
    var canSubmitReport: Bool { get }
    var listenerIssue: EnforcementListenerIssue? { get }

    func bootstrapIfNeeded()
    func reportTicket(at coordinate: CLLocationCoordinate2D)
    func refreshSubmissionAvailability()
}

@MainActor
protocol EnforcementListenerCancelling: AnyObject {
    func cancel()
}

@MainActor
protocol EnforcementBackend: EnforcementReportWriting {
    func startListening(
        onSnapshot: @escaping (EnforcementSnapshotInput) -> Void,
        onIssue: @escaping () -> Void
    ) -> EnforcementListenerCancelling
}

@MainActor
enum ProductionEnforcementConfiguration {
    static let backend: EnforcementBackend? = nil
}

@MainActor
final class GeoManagerEnforcementLocationProvider:
    EnforcementLocationProviding {
    private let geoManager: GeoManager

    init(geoManager: GeoManager) {
        self.geoManager = geoManager
    }

    func freshCoordinate(at date: Date) -> GeoPoint? {
        geoManager.freshCoordinate(at: date)
    }
}

@MainActor
final class TicketManager: ObservableObject, TicketManaging {
    static let shared = TicketManager()

    @Published private(set) var recentReportCount: Int = 0
    @Published private(set) var enforcementReportingAvailable: Bool = false
    @Published private(set) var submissionState: EnforcementSubmissionState = .idle
    @Published private(set) var canSubmitReport: Bool = false
    @Published private(set) var listenerIssue: EnforcementListenerIssue?

    private let clock: AppClock
    private let campusID = "ucdavis"
    private let campusCenter = GeoPoint(
        latitude: 38.5390,
        longitude: -121.7500
    )
    private let reporterIDKey = "ticketManager.reporterID"

    private var backend: EnforcementBackend?
    private var configuredBackend: EnforcementBackend?
    private var locationProvider: EnforcementLocationProviding?
    private var alertPresenter: EnforcementAlertPresenting?
    private var listenerToken: EnforcementListenerCancelling?
    private var listenerGeneration: EnforcementListenerGeneration?
    private var feedRefreshTimer: Timer?
    private var submissionCoordinator: EnforcementSubmissionCoordinator?
    private var listenerCoordinator: EnforcementListenerSessionCoordinator?
    private var isConfigured = false
    private var isBootstrapped = false

    private lazy var localReporterID: String = {
        if let saved = UserDefaults.standard.string(forKey: reporterIDKey),
           Self.isValidPrivateIdentifier(saved) {
            return saved
        }
        let identifier = UUID().uuidString
        UserDefaults.standard.set(identifier, forKey: reporterIDKey)
        return identifier
    }()

    private init(clock: AppClock = SystemClock()) {
        self.clock = clock
    }

    func configure(
        locationProvider: EnforcementLocationProviding,
        alertPresenter: EnforcementAlertPresenting,
        backend: EnforcementBackend?
    ) {
        guard !isConfigured else { return }
        isConfigured = true
        self.locationProvider = locationProvider
        self.alertPresenter = alertPresenter
        configuredBackend = backend
    }

    func bootstrapIfNeeded() {
        guard isConfigured,
              !isBootstrapped,
              let locationProvider,
              let alertPresenter else { return }
        guard let backend = configuredBackend else { return }

        self.backend = backend
        let submissionCoordinator = EnforcementSubmissionCoordinator(
            writer: backend,
            clock: clock
        )
        self.submissionCoordinator = submissionCoordinator
        submissionCoordinator.onStateChange = { [weak self] machine in
            self?.applySubmission(machine)
        }

        let listenerCoordinator = EnforcementListenerSessionCoordinator(
            reducer: EnforcementSnapshotReducer(campusCenter: campusCenter),
            presenter: alertPresenter,
            clock: clock,
            locationProvider: locationProvider,
            localReporterID: localReporterID
        )
        self.listenerCoordinator = listenerCoordinator
        listenerCoordinator.onStateChange = { [weak self] state in
            self?.recentReportCount = state.recentReportCount
            self?.listenerIssue = state.listenerIssue
        }

        enforcementReportingAvailable = true
        submissionCoordinator.refreshAvailability()
        isBootstrapped = true
        replaceListener()
        startFeedRefreshTimer()
    }

    func reportTicket(at _: CLLocationCoordinate2D) {
        guard enforcementReportingAvailable,
              let submissionCoordinator,
              let locationProvider else { return }
        let now = clock.now
        guard let coordinate = locationProvider.freshCoordinate(at: now) else {
            return
        }
        _ = submissionCoordinator.submit(
            coordinate: coordinate,
            reporterID: localReporterID,
            campusID: campusID
        )
    }

    func refreshSubmissionAvailability() {
        submissionCoordinator?.refreshAvailability()
        refreshFeed()
    }

    private func replaceListener() {
        guard let backend,
              let listenerCoordinator else { return }
        listenerToken?.cancel()
        let generation = listenerCoordinator.beginSession()
        listenerGeneration = generation
        listenerToken = backend.startListening(
            onSnapshot: { [weak self] input in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = self.listenerCoordinator?.consume(
                        input,
                        generation: generation
                    )
                }
            },
            onIssue: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = self.listenerCoordinator?.recordIssue(
                        generation: generation
                    )
                }
            }
        )
    }

    private func startFeedRefreshTimer() {
        guard feedRefreshTimer == nil else { return }
        feedRefreshTimer = Timer.scheduledTimer(
            withTimeInterval: 60,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSubmissionAvailability()
            }
        }
    }

    private func refreshFeed() {
        guard let listenerGeneration else { return }
        _ = listenerCoordinator?.refresh(generation: listenerGeneration)
    }

    private func applySubmission(_ machine: EnforcementSubmissionMachine) {
        submissionState = machine.state
        canSubmitReport = enforcementReportingAvailable
            && (submissionCoordinator?.canSubmit == true)
    }

    private static func isValidPrivateIdentifier(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed == value
            && value.utf8.count <= 256
            && !value.contains("/")
    }
}
