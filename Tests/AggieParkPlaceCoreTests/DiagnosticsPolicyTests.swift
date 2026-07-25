import Dispatch
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("DiagnosticsPolicyTests")
struct DiagnosticsPolicyTests {
    @Test
    func arrivalConfirmationEventRoundTripsWithoutLocationOrSiteIdentity() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let event = DiagnosticEvent.arrivalConfirmation(
            date: now,
            state: .stationaryWindowStarted
        )
        var snapshot = DiagnosticSnapshot()

        let recorded = snapshot.record(event, now: now)
        #expect(recorded)
        #expect(snapshot.events[.arrivalConfirmation] == event)

        let encoded = try DiagnosticSnapshotCodec.encode(snapshot, now: now)
        let decoded = try #require(
            DiagnosticSnapshotCodec.decode(encoded, now: now)
        )
        #expect(decoded.events[.arrivalConfirmation] == event)

        let text = String(decoding: encoded, as: UTF8.self)
        let forbiddenValues = [
            "parking.v2.a",
            "Hutchison Parking Structure",
            "38.539",
            "-121.75",
            "regionID",
            "speed"
        ]
        #expect(forbiddenValues.allSatisfy { !text.contains($0) })
        #expect(
            DiagnosticArrivalConfirmationState.allCases.map(\.rawValue) == [
                "candidateStarted",
                "waitingForQuality",
                "stationaryWindowStarted",
                "resetForMovement",
                "resetForLocationQuality",
                "cancelled",
                "timedOut",
                "confirmed"
            ]
        )
    }

    @Test
    func recordingSameKindReplacesPreviousEventButRejectsAnOlderCallback() throws {
        var snapshot = DiagnosticSnapshot()
        let first = DiagnosticEvent.regionEnter(
            date: Date(timeIntervalSince1970: 10),
            role: .persistentLot
        )
        let newer = DiagnosticEvent.regionEnter(
            date: Date(timeIntervalSince1970: 20),
            role: .dynamicLot
        )
        let stale = DiagnosticEvent.regionEnter(
            date: Date(timeIntervalSince1970: 15),
            role: .sentinel
        )

        let recordedFirst = snapshot.record(first)
        let recordedNewer = snapshot.record(newer)
        let recordedStale = snapshot.record(stale)
        #expect(recordedFirst)
        #expect(recordedNewer)
        #expect(!recordedStale)

        #expect(snapshot.events.count == 1)
        #expect(snapshot.events[.regionEnter] == newer)
        let encoded = try DiagnosticSnapshotCodec.encode(snapshot)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(!text.contains("regionID"))
        #expect(!text.contains("latitude"))
        #expect(!text.contains("longitude"))
    }

    @Test
    func invalidEventDatesNeverReplaceValidEvidence() {
        var snapshot = DiagnosticSnapshot()
        let valid = DiagnosticEvent.regionExit(
            date: Date(timeIntervalSince1970: 10),
            role: .persistentLot
        )
        let invalid = DiagnosticEvent.regionExit(
            date: Date(timeIntervalSinceReferenceDate: .nan),
            role: .dynamicLot
        )

        let recordedValid = snapshot.record(valid)
        let recordedInvalid = snapshot.record(invalid)
        #expect(recordedValid)
        #expect(!recordedInvalid)
        #expect(snapshot.events[.regionExit] == valid)
    }

    @Test
    func regionSummaryEnforcesCountNameAndMetricBounds() {
        let persistence = MemoryDiagnosticPersistence()
        let store = DiagnosticStore(persistence: persistence)
        let allowlistedNames = Array(
            Set(UCDavisParkingCatalog.sites.map(\.name))
        ).sorted()

        store.submit(
            .regionSummary(
                desired: DiagnosticRegionCounts(
                    sentinel: -3,
                    persistent: 99,
                    dynamic: 25
                ),
                active: DiagnosticRegionCounts(
                    sentinel: 9,
                    persistent: 99,
                    dynamic: 25
                ),
                obsoleteCount: 25,
                failedCount: 25,
                uncoveredSiteNames: [
                    "private coordinate label",
                    allowlistedNames[0],
                    allowlistedNames[0]
                ] + Array(allowlistedNames.prefix(7)),
                maximumRegionRadiusMeters: 1_000_000
            )
        )

        let snapshot = store.snapshot
        #expect(
            snapshot.desiredRegionCounts
                == DiagnosticRegionCounts(sentinel: 0, persistent: 16, dynamic: 3)
        )
        #expect(
            snapshot.activeRegionCounts
                == DiagnosticRegionCounts(sentinel: 1, persistent: 16, dynamic: 3)
        )
        #expect(snapshot.desiredRegionCounts.total == 19)
        #expect(snapshot.activeRegionCounts.total == 20)
        #expect(snapshot.obsoleteRegionCount == 0)
        #expect(snapshot.activeRegionCountIncludingObsolete == 20)
        #expect(snapshot.failedRegionCount == 20)
        #expect(snapshot.uncoveredSiteNames.count == 5)
        #expect(Set(snapshot.uncoveredSiteNames).count == 5)
        #expect(!snapshot.uncoveredSiteNames.contains("private coordinate label"))
        #expect(
            snapshot.uncoveredSiteNames.allSatisfy {
                Set(UCDavisParkingCatalog.sites.map(\.name)).contains($0)
            }
        )
        #expect(
            snapshot.maximumRegionRadiusMeters
                == DiagnosticPolicy.maximumRegionRadiusMeters
        )
    }

    @Test
    func diagnosticMaximumRegionRadiusIncludesTheSentinelAndDeviceClamp() {
        #expect(
            RegionRadiusPolicy.maximumEffectiveRadius(deviceMaximum: 10_000)
                == RegionRadiusPolicy.preferredSentinelRadius
        )
        #expect(
            RegionRadiusPolicy.maximumEffectiveRadius(deviceMaximum: 1_200)
                == 1_200
        )
        #expect(
            RegionRadiusPolicy.maximumEffectiveRadius(deviceMaximum: 100)
                == 100
        )
    }

    @Test
    func uncoveredNamesCanonicalizeIndependentOfInputOrder() {
        let persistence = MemoryDiagnosticPersistence()
        let store = DiagnosticStore(persistence: persistence)
        let names = Array(Set(UCDavisParkingCatalog.sites.map(\.name))).sorted()

        store.submit(
            .regionSummary(
                desired: DiagnosticRegionCounts(),
                active: DiagnosticRegionCounts(),
                obsoleteCount: 0,
                failedCount: 0,
                uncoveredSiteNames: Array(Array(names.prefix(8)).reversed()),
                maximumRegionRadiusMeters: 250
            )
        )
        let reverse = store.snapshot.uncoveredSiteNames
        store.submit(
            .regionSummary(
                desired: DiagnosticRegionCounts(),
                active: DiagnosticRegionCounts(),
                obsoleteCount: 0,
                failedCount: 0,
                uncoveredSiteNames: Array(names.prefix(8)),
                maximumRegionRadiusMeters: 250
            )
        )

        #expect(store.snapshot.uncoveredSiteNames == reverse)
        #expect(reverse == Array(names.prefix(5)))
    }

    @Test
    func acceptedLocationMetricsClampAndNonfiniteInputCannotEraseThem() {
        let persistence = MemoryDiagnosticPersistence()
        let store = DiagnosticStore(persistence: persistence)
        store.submit(
            .record(
                .locationAccepted(
                    date: Date(timeIntervalSince1970: 10),
                    ageSeconds: -50,
                    accuracyMeters: 1_000_000
                )
            )
        )
        let lowerClamped = store.snapshot
        #expect(lowerClamped.lastAcceptedLocationAgeSeconds == 0)
        #expect(
            lowerClamped.lastAcceptedLocationAccuracyMeters
                == DiagnosticPolicy.maximumLocationAccuracyMeters
        )
        store.submit(
            .record(
                .locationAccepted(
                    date: Date(timeIntervalSince1970: 15),
                    ageSeconds: 1_000_000,
                    accuracyMeters: 50
                )
            )
        )
        store.submit(
            .record(
                .locationAccepted(
                    date: Date(timeIntervalSince1970: 20),
                    ageSeconds: .nan,
                    accuracyMeters: .infinity
                )
            )
        )

        let snapshot = store.snapshot
        #expect(
            snapshot.lastAcceptedLocationAgeSeconds
                == DiagnosticPolicy.maximumLocationAgeSeconds
        )
        #expect(snapshot.lastAcceptedLocationAccuracyMeters == 50)
        #expect(snapshot.events[.locationAccepted]?.date == Date(timeIntervalSince1970: 15))
    }

    @Test
    func estimatedCurrentLocationAgeAdvancesAndHandlesClockRollbackSafely() {
        let recordedAt = Date(timeIntervalSince1970: 100)

        #expect(
            DiagnosticLocationAgePolicy.estimatedCurrentAge(
                sampleAgeWhenAccepted: 5,
                recordedAt: recordedAt,
                now: Date(timeIntervalSince1970: 130)
            ) == 35
        )
        #expect(
            DiagnosticLocationAgePolicy.estimatedCurrentAge(
                sampleAgeWhenAccepted: 0,
                recordedAt: recordedAt,
                now: recordedAt.addingTimeInterval(29)
            ) == 29
        )
        #expect(
            DiagnosticLocationAgePolicy.estimatedCurrentAge(
                sampleAgeWhenAccepted: 0,
                recordedAt: recordedAt,
                now: recordedAt.addingTimeInterval(31)
            ) == 31
        )
        #expect(
            DiagnosticLocationAgePolicy.estimatedCurrentAge(
                sampleAgeWhenAccepted: 5,
                recordedAt: recordedAt,
                now: Date(timeIntervalSince1970: 90)
            ) == 5
        )
        #expect(
            DiagnosticLocationAgePolicy.estimatedCurrentAge(
                sampleAgeWhenAccepted: 100_000,
                recordedAt: recordedAt,
                now: Date(timeIntervalSince1970: 200_000)
            ) == DiagnosticPolicy.maximumLocationAgeSeconds
        )
        #expect(
            DiagnosticLocationAgePolicy.estimatedCurrentAge(
                sampleAgeWhenAccepted: .nan,
                recordedAt: recordedAt,
                now: recordedAt
            ) == nil
        )
    }

    @Test
    func codecRequiresExactlySchemaVersionTwo() throws {
        let encoded = try DiagnosticSnapshotCodec.encode(DiagnosticSnapshot())
        let object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        #expect(object["schemaVersion"] as? Int == 2)

        var missing = object
        missing["schemaVersion"] = nil
        let missingData = try JSONSerialization.data(withJSONObject: missing)
        #expect(DiagnosticSnapshotCodec.decode(missingData) == nil)

        var unsupported = object
        unsupported["schemaVersion"] = 999
        let unsupportedData = try JSONSerialization.data(withJSONObject: unsupported)
        #expect(DiagnosticSnapshotCodec.decode(unsupportedData) == nil)
    }

    @Test
    func hostileUnknownFieldsAreRemovedDuringDecodeAndReencode() throws {
        var safe = DiagnosticSnapshot()
        let recorded = safe.record(
            .regionStart(
                date: Date(timeIntervalSince1970: 10),
                role: .persistentLot
            )
        )
        #expect(recorded)
        let safeData = try DiagnosticSnapshotCodec.encode(safe)
        var object = try #require(
            JSONSerialization.jsonObject(with: safeData) as? [String: Any]
        )
        object["regionID"] = "parking.v2.385351.-1217637"
        object["latitude"] = 38.5351
        object["longitude"] = -121.7637
        let hostile = try JSONSerialization.data(withJSONObject: object)

        let decoded = try #require(DiagnosticSnapshotCodec.decode(hostile))
        let sanitized = try DiagnosticSnapshotCodec.encode(decoded)
        let text = String(decoding: sanitized, as: UTF8.self)

        #expect(!text.contains("parking.v2.385351.-1217637"))
        #expect(!text.contains("regionID"))
        #expect(!text.contains("latitude"))
        #expect(!text.contains("longitude"))
    }

    @Test
    func derivedMetricsAndLaunchFlagRequireTheirTypedEvents() throws {
        let encoded = try DiagnosticSnapshotCodec.encode(DiagnosticSnapshot())
        var object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object["lastAcceptedLocationAgeSeconds"] = 10
        object["lastAcceptedLocationAccuracyMeters"] = 20
        object["wasBackgroundLocationLaunch"] = true
        let hostile = try JSONSerialization.data(withJSONObject: object)

        let decoded = try #require(DiagnosticSnapshotCodec.decode(hostile))

        #expect(decoded.lastAcceptedLocationAgeSeconds == nil)
        #expect(decoded.lastAcceptedLocationAccuracyMeters == nil)
        #expect(!decoded.wasBackgroundLocationLaunch)
    }

    @Test
    func oversizedPayloadIsRejectedBeforeDecode() {
        let oversized = Data(
            repeating: 0x7B,
            count: DiagnosticPolicy.maximumEncodedBytes + 1
        )
        #expect(DiagnosticSnapshotCodec.decode(oversized) == nil)
    }

    @Test
    func legacyPayloadIsScrubbedAndCurrentPayloadIsSanitizedOnInitialization() throws {
        let persistence = MemoryDiagnosticPersistence()
        persistence.values[DiagnosticPersistenceKey.legacy] = Data("coordinate history".utf8)

        var snapshot = DiagnosticSnapshot()
        let recorded = snapshot.record(
            .backgroundLaunch(
                date: Date(timeIntervalSince1970: 1),
                wasLocationLaunch: true
            )
        )
        #expect(recorded)
        let safe = try DiagnosticSnapshotCodec.encode(snapshot)
        var object = try #require(
            JSONSerialization.jsonObject(with: safe) as? [String: Any]
        )
        object["regionID"] = "parking.dynamic.385351.-1217637"
        persistence.values[DiagnosticPersistenceKey.current] = try JSONSerialization.data(
            withJSONObject: object
        )

        let store = DiagnosticStore(persistence: persistence)
        let loaded = store.snapshot
        let rewritten = try #require(
            persistence.values[DiagnosticPersistenceKey.current]
        )
        let text = String(decoding: rewritten, as: UTF8.self)

        #expect(persistence.values[DiagnosticPersistenceKey.legacy] == nil)
        #expect(loaded.wasBackgroundLocationLaunch)
        #expect(!text.contains("regionID"))
        #expect(!text.contains("parking.dynamic"))
    }

    @Test
    func oversizedStoredPayloadIsRemovedInsteadOfLoaded() {
        let persistence = MemoryDiagnosticPersistence()
        persistence.values[DiagnosticPersistenceKey.current] = Data(
            repeating: 0x41,
            count: DiagnosticPolicy.maximumEncodedBytes + 1
        )

        let store = DiagnosticStore(persistence: persistence)

        #expect(store.snapshot == DiagnosticSnapshot())
        #expect(persistence.values[DiagnosticPersistenceKey.current] == nil)
    }

    @Test
    func persistedLoadCompletesBeforeAnImmediateNewRecord() throws {
        let persistence = MemoryDiagnosticPersistence()
        var persisted = DiagnosticSnapshot()
        let recorded = persisted.record(
            .regionInside(
                date: Date(timeIntervalSince1970: 10),
                role: .persistentLot
            )
        )
        #expect(recorded)
        persistence.values[DiagnosticPersistenceKey.current] = try DiagnosticSnapshotCodec.encode(
            persisted
        )

        let store = DiagnosticStore(persistence: persistence)
        let newer = DiagnosticEvent.regionInside(
            date: Date(timeIntervalSince1970: 20),
            role: .dynamicLot
        )
        store.submit(.record(newer))

        #expect(store.snapshot.events[.regionInside] == newer)
    }

    @Test
    func hostileMaximumPersistedRevisionCannotPinFutureUpdates() throws {
        let persistence = MemoryDiagnosticPersistence()
        let safe = try JSONEncoder().encode(DiagnosticSnapshot())
        let safeText = try #require(String(data: safe, encoding: .utf8))
        let hostileText = safeText.replacingOccurrences(
            of: "\"revision\":0",
            with: "\"revision\":\(DiagnosticPolicy.maximumRevision)"
        )
        #expect(hostileText != safeText)
        persistence.values[DiagnosticPersistenceKey.current] = Data(hostileText.utf8)

        let store = DiagnosticStore(persistence: persistence)
        #expect(store.snapshot.revision == 0)
        store.submit(.locationAuthorization(.always, preciseLocationEnabled: true))

        #expect(store.snapshot.revision == 1)
        #expect(store.snapshot.locationAuthorization == .always)
    }

    @Test
    func farFuturePersistedEventCannotRejectNewLegitimateEvidence() throws {
        let persistence = MemoryDiagnosticPersistence()
        let now = Date(timeIntervalSince1970: 10_000)
        let farFuture = now.addingTimeInterval(
            DiagnosticPolicy.maximumFutureEventSkewSeconds + 86_400
        )
        var hostile = DiagnosticSnapshot()
        let recorded = hostile.record(
            .regionEnter(date: farFuture, role: .dynamicLot),
            now: farFuture
        )
        #expect(recorded)
        persistence.values[DiagnosticPersistenceKey.current] = try JSONEncoder().encode(hostile)

        let store = DiagnosticStore(persistence: persistence, now: { now })
        #expect(store.snapshot.events[.regionEnter] == nil)
        let legitimate = DiagnosticEvent.regionEnter(
            date: now,
            role: .persistentLot
        )
        store.submit(.record(legitimate))

        #expect(store.snapshot.events[.regionEnter] == legitimate)
    }

    @Test
    func liveClockRollbackScrubsFutureStateBeforeApplyAndPublishesExactlyPersistedState() throws {
        let persistence = MemoryDiagnosticPersistence()
        let clock = MutableDiagnosticClock(
            Date(timeIntervalSince1970: 100_000)
        )
        let publicationQueue = DispatchQueue(
            label: "DiagnosticsPolicyTests.rollbackPublication"
        )
        var publications: [DiagnosticSnapshot] = []
        let store = DiagnosticStore(
            persistence: persistence,
            publicationQueue: publicationQueue,
            now: { clock.date },
            publish: { publications.append($0) }
        )
        let beforeRollback = DiagnosticEvent.regionEnter(
            date: clock.date,
            role: .dynamicLot
        )
        store.submit(.record(beforeRollback))
        _ = store.snapshot
        publicationQueue.sync {}

        clock.date = clock.date.addingTimeInterval(-3_600)
        let afterRollback = DiagnosticEvent.regionEnter(
            date: clock.date,
            role: .persistentLot
        )
        store.submit(.record(afterRollback))
        let current = store.snapshot
        publicationQueue.sync {}
        let data = try #require(
            persistence.values[DiagnosticPersistenceKey.current]
        )
        let rawPersisted = try JSONDecoder().decode(
            DiagnosticSnapshot.self,
            from: data
        )

        #expect(current.events[.regionEnter] == afterRollback)
        #expect(publications.last == current)
        #expect(rawPersisted == current)
    }

    @Test
    func concurrentCallbacksKeepTheNewestEventDate() {
        let persistence = MemoryDiagnosticPersistence()
        let store = DiagnosticStore(persistence: persistence)

        DispatchQueue.concurrentPerform(iterations: 100) { value in
            store.submit(
                .record(
                    .regionEnter(
                        date: Date(timeIntervalSince1970: TimeInterval(value)),
                        role: value.isMultiple(of: 2) ? .persistentLot : .dynamicLot
                    )
                )
            )
        }

        #expect(
            store.snapshot.events[.regionEnter]?.date
                == Date(timeIntervalSince1970: 99)
        )
    }

    @Test
    func persistenceFailureRetainsLastValidSnapshotAndDoesNotPublish() {
        let persistence = MemoryDiagnosticPersistence()
        var published: [DiagnosticSnapshot] = []
        let publicationQueue = DispatchQueue(label: "DiagnosticsPolicyTests.publication")
        let store = DiagnosticStore(
            persistence: persistence,
            publicationQueue: publicationQueue,
            publish: { snapshot in
            published.append(snapshot)
            }
        )
        store.submit(.locationAuthorization(.always, preciseLocationEnabled: true))
        _ = store.snapshot
        publicationQueue.sync {}
        let valid = store.snapshot
        let validPublicationCount = published.count

        persistence.rejectWrites = true
        store.submit(.locationAuthorization(.denied, preciseLocationEnabled: false))
        _ = store.snapshot
        publicationQueue.sync {}

        #expect(store.snapshot == valid)
        #expect(published.count == validPublicationCount)
    }

    @Test
    func publicationGateRejectsLateOrDuplicateMainQueueRevisions() {
        let gate = DiagnosticPublicationGate()

        #expect(gate.accepts(revision: 2))
        #expect(!gate.accepts(revision: 1))
        #expect(!gate.accepts(revision: 2))
        #expect(gate.accepts(revision: 3))
    }

    @Test
    func notificationObservationGateRejectsAReorderedOlderCallback() {
        let gate = NotificationObservationGate()
        let older = gate.begin()
        let newer = gate.begin()

        #expect(gate.accepts(newer))
        #expect(!gate.accepts(older))
        #expect(!gate.accepts(newer))
    }

    @Test
    func notificationObservationGateAllowsOrderedCallbacks() {
        let gate = NotificationObservationGate()
        let first = gate.begin()
        let second = gate.begin()

        #expect(gate.accepts(first))
        #expect(gate.accepts(second))
    }

    @Test
    func publicationsReachMainInStrictRevisionOrder() async {
        let revisions = await withCheckedContinuation { continuation in
            var received: [UInt64] = []
            let store = DiagnosticStore(
                persistence: MemoryDiagnosticPersistence(),
                publicationQueue: .main,
                publish: { snapshot in
                    #expect(Thread.isMainThread)
                    received.append(snapshot.revision)
                    if received.count == 3 {
                        continuation.resume(returning: received)
                    }
                }
            )

            store.submit(.locationAuthorization(.whenInUse, preciseLocationEnabled: false))
            store.submit(.locationAuthorization(.always, preciseLocationEnabled: true))
            store.submit(.reminderState(stage: .secondScheduled))
        }

        #expect(revisions == revisions.sorted())
        #expect(Set(revisions).count == 3)
    }

    @Test
    func encodedSnapshotAlwaysStaysWithinTheHardPayloadCap() throws {
        let persistence = MemoryDiagnosticPersistence()
        let store = DiagnosticStore(persistence: persistence)
        let names = Array(Set(UCDavisParkingCatalog.sites.map(\.name))).sorted()
        store.submit(
            .regionSummary(
                desired: DiagnosticRegionCounts(sentinel: 1, persistent: 16, dynamic: 3),
                active: DiagnosticRegionCounts(sentinel: 1, persistent: 16, dynamic: 3),
                obsoleteCount: 20,
                failedCount: 20,
                uncoveredSiteNames: Array(names.prefix(20)),
                maximumRegionRadiusMeters: 100_000
            )
        )
        for role in [RegionRole.sentinel, .persistentLot, .dynamicLot] {
            store.submit(.record(.regionStart(date: Date(), role: role)))
            store.submit(.record(.regionEnter(date: Date(), role: role)))
            store.submit(.record(.regionInside(date: Date(), role: role)))
            store.submit(.record(.regionExit(date: Date(), role: role)))
        }

        let encoded = try DiagnosticSnapshotCodec.encode(store.snapshot)
        #expect(encoded.count <= DiagnosticPolicy.maximumEncodedBytes)
    }

    @Test
    func diagnosticNotificationIsExactlyFiveSecondsAndCarriesNoReminderIdentity() {
        let request = DiagnosticTestNotificationFactory.make(
            id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        )

        #expect(request.delay == 5)
        #expect(request.identifier == "diagnostic.test.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        #expect(request.categoryIdentifier.isEmpty)
        #expect(request.userInfo.isEmpty)
    }

    @Test
    func diagnosticTestSchedulingEvidenceCannotOverwriteRealSchedulingEvidence() {
        var snapshot = DiagnosticSnapshot()
        let parking = DiagnosticEvent.notificationSchedule(
            date: Date(timeIntervalSince1970: 10),
            context: .arrival,
            result: .scheduled
        )
        let test = DiagnosticEvent.diagnosticTestSchedule(
            date: Date(timeIntervalSince1970: 20),
            result: .addFailed
        )

        let recordedParking = snapshot.record(parking)
        let recordedTest = snapshot.record(test)
        #expect(recordedParking)
        #expect(recordedTest)
        #expect(snapshot.events[.notificationSchedule] == parking)
        #expect(snapshot.events[.diagnosticTestSchedule] == test)
        #expect(snapshot.events.count == 2)
    }

    @Test
    func reminderDiagnosticsUseTheTransactionalStageAndTypedRecoveryVocabulary() {
        #expect(
            [
                DiagnosticReminderStage.none,
                .initialScheduled,
                .secondScheduled,
                .finalScheduled,
                .completed
            ].map(\.rawValue) == [
                "none",
                "initialScheduled",
                "secondScheduled",
                "finalScheduled",
                "completed"
            ]
        )
        #expect(
            Set([
                DiagnosticReminderSuppressionReason.malformedActionMetadata,
                .persistenceFailure,
                .corruptStateCleanup,
                .expiredChainCleanup,
                .crossedDayBoundary,
                .staleOrDuplicateCallback
            ].map(\.rawValue)).count == 6
        )
    }

    @Test
    func scheduleOutcomeDistinguishesDeniedInvisibleAddFailureAndSuccess() {
        var denied = NotificationSettingsSnapshot.fullyEnabled
        denied.authorization = .denied
        var invisible = NotificationSettingsSnapshot.fullyEnabled
        invisible.alert = .disabled
        invisible.lockScreen = .disabled
        invisible.notificationCenter = .disabled

        #expect(
            DiagnosticScheduleOutcomePolicy.classify(
                settings: denied,
                addErrorOccurred: false
            ) == .blockedNotAuthorized
        )
        #expect(
            DiagnosticScheduleOutcomePolicy.classify(
                settings: invisible,
                addErrorOccurred: false
            ) == .blockedNotVisible
        )
        #expect(
            DiagnosticScheduleOutcomePolicy.classify(
                settings: .fullyEnabled,
                addErrorOccurred: true
            ) == .addFailed
        )
        #expect(
            DiagnosticScheduleOutcomePolicy.classify(
                settings: .fullyEnabled,
                addErrorOccurred: false
            ) == .scheduled
        )
    }

    @Test
    func diagnosticResponsePrefixIsAlwaysStateNeutral() {
        #expect(
            DiagnosticNotificationResponsePolicy.isStateNeutral(
                identifier: "diagnostic.test.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
            )
        )
        #expect(
            !DiagnosticNotificationResponsePolicy.isStateNeutral(identifier: "arrival.t0")
        )
        #expect(
            !DiagnosticNotificationResponsePolicy.isStateNeutral(identifier: "diagnostic.testing")
        )
    }

    #if SWIFT_PACKAGE
    @Test
    func appResponseHandlerReturnsForDiagnosticPrefixBeforeAnyStatefulAction() throws {
        let source = try repositorySource(path: "AggieParkPlace/NotificationHandler.swift")
        let handlerStart = try #require(
            source.range(of: "didReceive response: UNNotificationResponse")
        )
        let handler = source[handlerStart.lowerBound...]
        let neutrality = try #require(
            handler.range(of: "ReminderNotificationResponsePolicy.classify")
        )
        let removal = try #require(
            handler.range(of: "scheduler.removeDelivered([request.identifier])")
        )
        let router = try #require(
            handler.range(of: "router.handleNotificationPaid(context, completion: finish)")
        )
        let earlyReturnWindow = handler[neutrality.lowerBound..<router.lowerBound]

        #expect(neutrality.lowerBound < removal.lowerBound)
        #expect(neutrality.lowerBound < router.lowerBound)
        #expect(earlyReturnWindow.contains("case .stateNeutral:"))
        #expect(earlyReturnWindow.contains("completion.call(())"))
    }

    @Test
    func notificationDebugLogsDoNotExposeIdentifiersOrLocalizedErrors() throws {
        let source = try appSource()
            + (try repositorySource(path: "AggieParkPlace/NotificationHandler.swift"))
            + (try repositorySource(path: "AggieParkPlace/UNReminderNotificationScheduler.swift"))

        #expect(!source.contains("notifyPayNow skipped (id="))
        #expect(!source.contains("notifyPayNow add failed (id="))
        #expect(!source.contains("print(\"UN auth error:\", error.localizedDescription)"))
        #expect(!source.contains("print(\"30-min reminder schedule failed: \\(error.localizedDescription)\")"))
        #expect(!source.contains("print(\"notifyEnforcementReport add failed: \\(error.localizedDescription)\")"))
    }

    @Test
    func diagnosticsUIKeepsUnobservedAndPersistedStateTruthful() throws {
        let source = try appSource()

        #expect(source.contains("Last observed location:"))
        #expect(source.contains("Last observed notifications:"))
        #expect(source.contains("Last observed effective region radius: not observed"))
        #expect(source.contains("Region inventory: not observed"))
        #expect(source.contains("Last recorded launch: not observed"))
        #expect(source.contains("Last recorded launch: background location wake"))
        #expect(source.contains("TimelineView(.periodic(from: .now, by: 1))"))
    }

    @Test
    func operationalAdapterExposesOnlyATypedRecorderSeam() throws {
        let source = try repositorySource(
            path: "AggieParkPlace/OperationalDiagnostics.swift"
        )

        #expect(source.contains("func record(_ event: DiagnosticEvent)"))
        #expect(!source.contains("func update(_ mutation:"))
        #expect(!source.contains("CLLocation"))
        #expect(!source.contains("regionID"))
    }

    @Test
    func notificationAssessmentWiringPreservesRequestOrder() throws {
        let app = try appSource()
        let adapter = try repositorySource(
            path: "AggieParkPlace/OperationalDiagnostics.swift"
        )
        let scheduler = try repositorySource(
            path: "AggieParkPlace/UNReminderNotificationScheduler.swift"
        )
        let engine = try repositorySource(
            path: "Sources/AggieParkPlaceCore/ReminderEngine.swift"
        )

        #expect(app.contains("notificationObservationGate.begin()"))
        #expect(app.contains("notificationObservationGate.accepts(observation)"))
        #expect(
            scheduler.components(separatedBy: "recordNotificationAssessment(").count - 1
                == 3
        )
        let registration = try #require(
            scheduler.range(of: "submissions.register(identifier)")
        )
        let scheduleEntry = try #require(scheduler.range(of: "func schedule("))
        let settings = try #require(
            scheduler.range(
                of: "settingsReader.snapshot",
                range: scheduleEntry.lowerBound..<scheduler.endIndex
            )
        )
        let assessment = try #require(
            scheduler.range(
                of: "diagnostics.recordNotificationAssessment",
                range: settings.lowerBound..<scheduler.endIndex
            )
        )
        let add = try #require(
            scheduler.range(
                of: "center.add(systemRequest)",
                range: assessment.lowerBound..<scheduler.endIndex
            )
        )
        #expect(registration.lowerBound < scheduleEntry.lowerBound)
        #expect(settings.lowerBound < assessment.lowerBound)
        #expect(assessment.lowerBound < add.lowerBound)
        #expect(engine.contains("scheduler.prepare(attempt.initialID)"))
        #expect(engine.contains("scheduler.prepare(attempt.secondID)"))
        #expect(
            engine.components(separatedBy: "scheduler.prepare(attempt.candidateID)").count - 1
                == 2
        )
        #expect(
            adapter.contains(
                "recordNotificationAssessment(settings, observedAt: attemptedAt)"
            )
        )
    }

    @Test
    func locationManagerFailuresAreRecordedWithoutRawErrorDetails() throws {
        let source = try appSource()
        let callback = try #require(
            source.range(
                of: "func locationManager(_ manager: CLLocationManager, didFailWithError error: Error)"
            )
        )
        let remainder = source[callback.lowerBound...]
        let nextCallback = remainder.range(
            of: "func locationManager(",
            range: remainder.index(after: callback.lowerBound)..<remainder.endIndex
        )
        let body = nextCallback.map { remainder[..<$0.lowerBound] }
            ?? remainder[...]

        #expect(body.contains("reason: .locationServicesFailure"))
        #expect(!body.contains("recordRegionFailure(\n                role: nil,\n                reason: self.diagnosticRegionFailureReason(error)"))
    }

    private func appSource() throws -> String {
        try repositorySource(path: "AggieParkPlaceApp.swift")
    }

    private func repositorySource(path: String) throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let repositoryRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: repositoryRoot.appendingPathComponent(path),
            encoding: .utf8
        )
    }
    #endif
}

private final class MemoryDiagnosticPersistence: DiagnosticDataPersisting, @unchecked Sendable {
    private let lock = NSLock()
    var values: [String: Data] = [:]
    var rejectWrites = false

    func data(forKey key: String) -> Data? {
        lock.withLock { values[key] }
    }

    @discardableResult
    func persist(_ data: Data, forKey key: String) -> Bool {
        lock.withLock {
            guard !rejectWrites else { return false }
            values[key] = data
            return true
        }
    }

    func removeData(forKey key: String) {
        lock.withLock { values[key] = nil }
    }
}

private final class MutableDiagnosticClock: @unchecked Sendable {
    private let lock = NSLock()
    private var storedDate: Date

    init(_ date: Date) {
        storedDate = date
    }

    var date: Date {
        get { lock.withLock { storedDate } }
        set { lock.withLock { storedDate = newValue } }
    }
}
