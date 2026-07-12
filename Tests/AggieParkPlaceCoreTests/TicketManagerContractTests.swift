import Foundation
import Testing

@Suite("TicketManagerContractTests", .serialized)
struct TicketManagerContractTests {
    @Test
    func oneMainActorManagerExposesFivePrivacySafePublishedStates() throws {
        let source = try text("TicketManager.swift")
        #expect(occurrences(of: "final class TicketManager", in: source) == 1)
        #expect(source.contains("@MainActor\nprotocol TicketManaging"))
        #expect(source.contains("@MainActor\nfinal class TicketManager"))

        for declaration in [
            "@Published private(set) var recentReportCount: Int",
            "@Published private(set) var enforcementReportingAvailable: Bool",
            "@Published private(set) var submissionState: EnforcementSubmissionState",
            "@Published private(set) var canSubmitReport: Bool",
            "@Published private(set) var listenerIssue: EnforcementListenerIssue?"
        ] {
            #expect(source.contains(declaration), "Missing \(declaration)")
        }
        #expect(occurrences(of: "@Published private(set) var", in: source) == 5)
        #expect(!source.contains("@Published var"))
        #expect(!source.contains("struct TicketReport"))
        #expect(!source.contains("[EnforcementReportRecord]"))

        for method in [
            "func bootstrapIfNeeded()",
            "func reportTicket(at",
            "func refreshSubmissionAvailability()"
        ] {
            #expect(source.contains(method), "Missing \(method)")
        }
    }

    @Test
    func firestoreAdapterReservesThenSetsServerTimestampedDocument() throws {
        let source = try text("TicketManager.swift")
        for token in [
            "#if canImport(FirebaseCore) && canImport(FirebaseFirestore)",
            "let reference = db.collection(reportCollection).document()",
            "reference.setData(",
            "\"timestamp\": FieldValue.serverTimestamp()",
            "FirebaseFirestore.GeoPoint(",
            "as? FirebaseCore.Timestamp",
            "coordinate: GeoPoint(",
            "document.documentID",
            "snapshot.metadata.isFromCache",
            "change.type == .added"
        ] {
            #expect(source.contains(token), "Missing \(token)")
        }
        #expect(!source.contains(".addDocument("))
        #expect(!source.contains("FirebaseFirestore.Timestamp"))
        #expect(!source.contains("\"timestamp\": report.timestamp"))
        #expect(!source.contains("FirebaseFirestoreSwift"))
    }

    @Test
    func managerNeverLogsOrPublishesSensitiveBackendValues() throws {
        let source = try text("TicketManager.swift")
        let core = try text(
            "Sources/AggieParkPlaceCore/EnforcementReportingCore.swift"
        )
        for forbidden in [
            "localizedDescription",
            "print(",
            "reportKey(for:",
            "listenerErrorMessage",
            "message: String",
            "PendingEnforcementReport(\n    let timestamp"
        ] {
            #expect(
                !source.contains(forbidden) && !core.contains(forbidden),
                "Sensitive/raw surface remains: \(forbidden)"
            )
        }
        #expect(!source.contains("AppReminderServices.shared"))
        #expect(!source.contains("GeoManager.shared"))
    }

    @Test
    func locationProviderAndLaunchCompositionAreInjected() throws {
        let manager = try text("TicketManager.swift")
        let app = try text("AggieParkPlaceApp.swift")
        let core = try text(
            "Sources/AggieParkPlaceCore/EnforcementReportingCore.swift"
        )
        for token in [
            "protocol EnforcementLocationProviding: AnyObject",
            "final class GeoManagerEnforcementLocationProvider",
            "private let geoManager: GeoManager",
            "geoManager.freshCoordinate(at: date)"
        ] {
            #expect(
                manager.contains(token)
                    || app.contains(token)
                    || core.contains(token),
                "Missing \(token)"
            )
        }
        #expect(app.contains("TicketManager.shared.configure("))
        #expect(app.contains("locationProvider:"))
        #expect(app.contains("alertPresenter: reminderServices.scheduler"))
        #expect(app.contains("ticketManager.refreshSubmissionAvailability()"))
        #expect(manager.contains("let now = clock.now"))
        #expect(manager.contains("locationProvider.freshCoordinate(at: now)"))
        #expect(app.contains("if let currentFreshCoordinate = geo.lastKnownCoordinate"))
        #expect(manager.contains("Timer.scheduledTimer"))
        #expect(manager.contains("listenerCoordinator?.refresh"))
    }

    @Test
    func appUsesAuditedSubmissionMatrixAndNeutralCampusFeedCopy() throws {
        let app = try text("AggieParkPlaceApp.swift")
        let core = try text(
            "Sources/AggieParkPlaceCore/EnforcementReportingCore.swift"
        )
        let presentation = app + core
        for copy in [
            "Report Enforcement",
            "Report queued—will send when online",
            "Report another sighting",
            "Report sent",
            "Report failed—retry available shortly",
            "Report failed—tap to retry",
            "Recent enforcement report on campus."
        ] {
            #expect(presentation.contains(copy), "Missing copy: \(copy)")
        }
        #expect(!app.contains("Enforcement reported nearby!"))
        #expect(!app.contains("ticketManager.isReporting"))
        #expect(app.contains("ticketManager.canSubmitReport"))
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func text(_ path: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(path),
            encoding: .utf8
        )
    }

    private func occurrences(of needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }
}
