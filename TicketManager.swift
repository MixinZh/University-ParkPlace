//
//  TicketManager.swift
//  AggieParkPlace
//
//  Created by Antigravity on 11/24/25.
//

import Foundation
import CoreLocation
import SwiftUI
import UIKit

#if canImport(FirebaseCore) && canImport(FirebaseFirestore)
// To enable enforcement reporting, add the following Swift Packages in Xcode:
//   File > Add Package Dependencies > https://github.com/firebase/firebase-ios-sdk
//   Add product: FirebaseFirestore (the Codable bridge previously named
//   FirebaseFirestoreSwift was merged into FirebaseFirestore in v11.0.0).
// Also drop GoogleService-Info.plist into the AggieParkPlace target.
import FirebaseCore
import FirebaseFirestore
#if canImport(FirebaseFirestoreSwift)
import FirebaseFirestoreSwift
#endif

struct TicketReport: Identifiable, Codable {
    @DocumentID var id: String?
    let location: FirebaseFirestore.GeoPoint
    let timestamp: Date
    let reporterID: String
    
    // Helper to convert to CLLocationCoordinate2D
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude)
    }
}

final class TicketManager: ObservableObject {
    static let shared = TicketManager()

    @Published var recentReports: [TicketReport] = []
    @Published var enforcementReportingAvailable = false
    @Published var isReporting: Bool = false
    private var db: Firestore?
    private var reportListener: ListenerRegistration?
    private let reportCollection = "ticket_reports"
    private let reporterIDKey = "ticketManager.reporterID"
    // Tags every report so a future multi-campus build can scope its listener
    // by `whereField("campus", isEqualTo:)` instead of pulling all reports
    // worldwide and filtering client-side.
    private let campusID = "ucdavis"

    // Radius in meters to listen for reports (e.g., 2km around campus)
    // Using the same campus center as AggieParkPlaceApp
    private let campusCenter = CLLocationCoordinate2D(latitude: 38.5390, longitude: -121.7500)
    private let listenRadius: Double = 2000
    private let recentReportWindow: TimeInterval = 30 * 60
    private let localAlertCooldown: TimeInterval = 120
    private let staleReportPruneInterval: TimeInterval = 60
    // Client-side throttle so a stuck button (or impatient tap-tap-tap) can't
    // flood Firestore. The server should still enforce its own limit.
    private let reportSubmissionCooldown: TimeInterval = 60
    private var primedSnapshot = false
    // Tracks keys we've already counted as "new" plus the report's timestamp,
    // so the prune timer can drop entries past the recent-report window. A
    // plain Set<String> grew without bound across the day.
    private var seenReportKeys: [String: Date] = [:]
    private var lastLocalAlertAt: Date?
    private var lastSubmissionAt: Date?
    private var recentReportPruneTimer: Timer?
    private lazy var localReporterID: String = {
        // Prefer the persisted ID so reporter identity stays stable across
        // launches. New installs get a fresh random UUID rather than the
        // device-vendor identifier, so the value isn't correlatable across
        // other apps from the same publisher.
        if let saved = UserDefaults.standard.string(forKey: reporterIDKey), !saved.isEmpty {
            return saved
        }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: reporterIDKey)
        return id
    }()

    private init() {}

    // No deinit: TicketManager.shared is a singleton that lives for the app's
    // lifetime. iOS reclaims the listener and timer at process termination.

    func bootstrapIfNeeded() {
        // @Published writes must happen on main, and the listener / timer
        // setup below assume single-threaded access. didFinishLaunching is
        // the only caller today, but enforce it defensively.
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.bootstrapIfNeeded() }
            return
        }
        guard reportListener == nil else { return }
        guard FirebaseApp.app() != nil else {
            print("Firebase not configured; skipping TicketManager bootstrap.")
            return
        }
        db = Firestore.firestore()
        enforcementReportingAvailable = true
        listenForReports()
        startRecentReportPruneTimer()
    }

    func reportTicket(at location: CLLocationCoordinate2D) {
        guard let db = db else {
            print("Cannot report ticket before Firebase is configured.")
            return
        }
        // Mutating @Published / dedupe state on main keeps SwiftUI updates and
        // the cooldown check race-free. Firestore's default callback queue is
        // also main, so the completion below stays on the same queue.
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.reportTicket(at: location) }
            return
        }
        guard !isReporting else {
            print("Ticket report already in flight; ignoring tap.")
            return
        }
        let now = Date()
        if let last = lastSubmissionAt, now.timeIntervalSince(last) < reportSubmissionCooldown {
            print("Skipping ticket report; another was submitted < \(Int(reportSubmissionCooldown))s ago.")
            return
        }
        isReporting = true

        // Use a server-side timestamp so a skewed device clock can't backdate a
        // report past the 30-min cutoff, and write as a dictionary because
        // FieldValue.serverTimestamp() can't sit in a `Date` Codable field.
        let data: [String: Any] = [
            "location": FirebaseFirestore.GeoPoint(latitude: location.latitude, longitude: location.longitude),
            "timestamp": FieldValue.serverTimestamp(),
            "reporterID": localReporterID,
            "campus": campusID,
        ]

        db.collection(reportCollection).addDocument(data: data) { [weak self] error in
            guard let self = self else { return }
            self.isReporting = false
            if let error = error {
                // Don't burn the cooldown on failure — the user should be able
                // to retry as soon as they fix the underlying issue.
                print("Error reporting ticket: \(error)")
            } else {
                self.lastSubmissionAt = now
                print("Ticket reported successfully.")
            }
        }
    }
    
    private func listenForReports() {
        guard let db = db else { return }

        // Bound the snapshot to the most recent reports. A `whereField`
        // capturing `Date().addingTimeInterval(-30*60)` would freeze the
        // cutoff at listener-setup time, so the result set would grow
        // unbounded as the app runs. Order+limit gives a sliding window;
        // the client-side `cutoff` below still trims to the last 30 min
        // for display and notification gating.
        // The campus filter scopes the wire-level result set so a future
        // multi-campus build doesn't fan out everyone's reports to every
        // device. Old documents written before the field existed simply
        // won't match — they'd age past the 30-min cutoff anyway.
        reportListener = db.collection(reportCollection)
            .whereField("campus", isEqualTo: campusID)
            .order(by: "timestamp", descending: true)
            .limit(to: 50)
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }
                guard let documents = snapshot?.documents else {
                    print("Error fetching reports: \(error?.localizedDescription ?? "Unknown error")")
                    return
                }

                let cutoff = Date().addingTimeInterval(-self.recentReportWindow)
                let center = CLLocation(latitude: self.campusCenter.latitude, longitude: self.campusCenter.longitude)
                let radius = self.listenRadius
                // .estimate fills in a local approximation for any pending
                // server timestamp, otherwise the local-write echo decodes
                // with a nil timestamp and gets dropped silently.
                let decoded = documents.compactMap { document -> TicketReport? in
                    try? document.data(as: TicketReport.self, with: .estimate)
                }.filter { report in
                    guard report.timestamp >= cutoff else { return false }
                    // Don't surface the user's own taps in the "drivers
                    // reported" UI banner — it reads as social proof and
                    // shouldn't echo back at the reporter.
                    guard report.reporterID != self.localReporterID else { return false }
                    let reportLoc = CLLocation(latitude: report.location.latitude, longitude: report.location.longitude)
                    return reportLoc.distance(from: center) <= radius
                }
                let newNearbyCount = self.newNearbyReportCount(from: snapshot?.documentChanges ?? [], cutoff: cutoff)
                self.maybeNotifyForNewNearbyReports(count: newNearbyCount)

                DispatchQueue.main.async {
                    self.recentReports = decoded
                }
            }
    }

    private func startRecentReportPruneTimer() {
        DispatchQueue.main.async {
            guard self.recentReportPruneTimer == nil else { return }
            // Scheduling on the main run loop pins the fire callback to main,
            // which is the same queue Firestore uses for snapshot listeners
            // by default — so seenReportKeys is only ever mutated from main.
            self.recentReportPruneTimer = Timer.scheduledTimer(
                withTimeInterval: self.staleReportPruneInterval,
                repeats: true
            ) { [weak self] _ in
                self?.pruneExpiredReports()
            }
        }
    }

    private func pruneExpiredReports() {
        let cutoff = Date().addingTimeInterval(-recentReportWindow)
        DispatchQueue.main.async {
            // Crash early in DEBUG if a future caller hops queues — the
            // dedupe map is intentionally lock-free on the assumption that
            // every mutation point reaches it on main.
            assert(Thread.isMainThread, "seenReportKeys must be mutated on main")
            self.recentReports.removeAll { $0.timestamp < cutoff }
            // Drop seen-key entries past the cutoff so the dedupe map doesn't
            // accumulate forever. Both this prune and the Firestore listener
            // mutate this map on the main queue, so no extra lock is needed.
            self.seenReportKeys = self.seenReportKeys.filter { $0.value >= cutoff }
        }
    }

    private func reportKey(for report: TicketReport) -> String {
        if let id = report.id, !id.isEmpty { return id }
        return "\(report.timestamp.timeIntervalSince1970)-\(report.location.latitude)-\(report.location.longitude)-\(report.reporterID)"
    }

    private func isNearbyReport(_ report: TicketReport) -> Bool {
        let center = CLLocation(latitude: campusCenter.latitude, longitude: campusCenter.longitude)
        let reportLoc = CLLocation(latitude: report.location.latitude, longitude: report.location.longitude)
        return reportLoc.distance(from: center) <= listenRadius
    }

    private func newNearbyReportCount(from changes: [DocumentChange], cutoff: Date) -> Int {
        // Same lock-free invariant as pruneExpiredReports: this is only safe
        // because Firestore delivers snapshot listener callbacks on main.
        assert(Thread.isMainThread, "seenReportKeys must be mutated on main")
        if !primedSnapshot {
            for change in changes where change.type == .added {
                guard let report = try? change.document.data(as: TicketReport.self, with: .estimate) else { continue }
                seenReportKeys[reportKey(for: report)] = report.timestamp
            }
            primedSnapshot = true
            return 0
        }

        var newCount = 0
        for change in changes where change.type == .added {
            guard let report = try? change.document.data(as: TicketReport.self, with: .estimate) else { continue }
            let key = reportKey(for: report)
            if seenReportKeys[key] != nil { continue }
            seenReportKeys[key] = report.timestamp

            guard report.timestamp >= cutoff else { continue }
            guard report.reporterID != localReporterID else { continue }
            guard isNearbyReport(report) else { continue }
            newCount += 1
        }
        return newCount
    }

    private func maybeNotifyForNewNearbyReports(count: Int) {
        guard count > 0 else { return }
        let now = Date()
        if let last = lastLocalAlertAt, now.timeIntervalSince(last) < localAlertCooldown {
            return
        }
        lastLocalAlertAt = now
        AppReminderServices.shared.scheduler.notifyEnforcementReport(count: count)
    }
}
#else
struct TicketReport: Identifiable {
    let id: String? = nil
}

final class TicketManager: ObservableObject {
    static let shared = TicketManager()

    @Published var recentReports: [TicketReport] = []
    @Published var enforcementReportingAvailable = false
    @Published var isReporting: Bool = false

    private init() {}

    func bootstrapIfNeeded() {
        print("Firebase packages unavailable; enforcement reporting is disabled.")
    }

    func reportTicket(at _: CLLocationCoordinate2D) {
        print("Cannot report enforcement without Firebase packages.")
    }
}
#endif
