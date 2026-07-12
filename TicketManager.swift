import CoreLocation
import Foundation
import SwiftUI

#if canImport(FirebaseCore) && canImport(FirebaseFirestore)
import FirebaseCore
import FirebaseFirestore
#endif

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
enum EnforcementBackendFactory {
    static func make() -> EnforcementBackend? {
        #if canImport(FirebaseCore) && canImport(FirebaseFirestore)
        guard FirebaseApp.app() != nil else { return nil }
        return FirestoreEnforcementBackend(db: Firestore.firestore())
        #else
        return nil
        #endif
    }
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
        alertPresenter: EnforcementAlertPresenting
    ) {
        configure(
            locationProvider: locationProvider,
            alertPresenter: alertPresenter,
            backend: nil
        )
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
              let alertPresenter,
              let backend = configuredBackend
                ?? EnforcementBackendFactory.make() else { return }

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

#if canImport(FirebaseCore) && canImport(FirebaseFirestore)
private enum FirestoreEnforcementAdapterIssue: Error {
    case invalidReservation
    case writeRejected
}

@MainActor
private final class FirestoreListenerToken: EnforcementListenerCancelling {
    private let registration: ListenerRegistration

    init(registration: ListenerRegistration) {
        self.registration = registration
    }

    func cancel() {
        registration.remove()
    }
}

@MainActor
private final class FirestoreEnforcementBackend: EnforcementBackend {
    private let db: Firestore
    private let reportCollection = "ticket_reports"
    private let campusID = "ucdavis"
    private var reservedReferences: [String: DocumentReference] = [:]

    init(db: Firestore) {
        self.db = db
    }

    func reserveDocumentID() -> String {
        let reference = db.collection(reportCollection).document()
        reservedReferences[reference.documentID] = reference
        return reference.documentID
    }

    func enqueue(
        _ report: PendingEnforcementReport,
        documentID: String,
        completion: @escaping (EnforcementWriteResult) -> Void
    ) throws {
        guard let reference = reservedReferences.removeValue(
            forKey: documentID
        ) else {
            throw FirestoreEnforcementAdapterIssue.invalidReservation
        }
        let data: [String: Any] = [
            "location": FirebaseFirestore.GeoPoint(
                latitude: report.coordinate.latitude,
                longitude: report.coordinate.longitude
            ),
            "timestamp": FieldValue.serverTimestamp(),
            "reporterID": report.reporterID,
            "campus": report.campusID
        ]
        reference.setData(data) { error in
            completion(error == nil ? .acknowledged : .rejected)
        }
    }

    func startListening(
        onSnapshot: @escaping (EnforcementSnapshotInput) -> Void,
        onIssue: @escaping () -> Void
    ) -> EnforcementListenerCancelling {
        let registration = db.collection(reportCollection)
            .whereField("campus", isEqualTo: campusID)
            .order(by: "timestamp", descending: true)
            .limit(to: 50)
            .addSnapshotListener { snapshot, _ in
                guard let snapshot else {
                    onIssue()
                    return
                }
                let reports = snapshot.documents.map(Self.record)
                let addedReports = snapshot.documentChanges
                    .filter { change in change.type == .added }
                    .map { change in Self.record(change.document) }
                onSnapshot(
                    EnforcementSnapshotInput(
                        reports: reports,
                        addedReports: addedReports,
                        isFromCache: snapshot.metadata.isFromCache
                    )
                )
            }
        return FirestoreListenerToken(registration: registration)
    }

    private static func record(
        _ document: QueryDocumentSnapshot
    ) -> EnforcementReportRecord {
        let data = document.data(with: .estimate)
        let location = data["location"] as? FirebaseFirestore.GeoPoint
        let timestamp = data["timestamp"] as? FirebaseCore.Timestamp
        return EnforcementReportRecord(
            id: document.documentID,
            coordinate: GeoPoint(
                latitude: location?.latitude ?? .nan,
                longitude: location?.longitude ?? .nan
            ),
            timestamp: timestamp?.dateValue()
                ?? Date(timeIntervalSince1970: .nan),
            reporterID: data["reporterID"] as? String ?? ""
        )
    }
}
#endif
