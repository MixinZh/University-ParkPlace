import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ReminderChainPersistenceTests", .serialized)
struct ReminderChainPersistenceTests {
    @Test
    func roundTripWritesShadowBeforePayloadAndClearsOnlyOwnedKeys() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        persistence.values["unrelated"] = "keep"
        let store = ReminderChainStore(persistence: persistence)
        let chain = makeChain(ids: [.initial: "t0", .second: "t30"])

        try store.save(chain)

        #expect(store.load() == .loaded(chain))
        #expect(persistence.operations.prefix(2) == [
            "strings:\(ReminderChainStore.shadowKey)",
            "data:\(ReminderChainStore.payloadKey)"
        ])

        store.clear()
        #expect(store.load() == .empty)
        #expect(persistence.values["unrelated"] as? String == "keep")
        for key in ReminderChainStore.ownedKeys {
            #expect(!persistence.containsValue(forKey: key))
        }
    }

    @Test
    func invalidChainIsEncodedBeforeAnyPersistenceMutation() {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        var invalid = makeChain(ids: [.initial: "duplicate", .second: "duplicate"])
        invalid.stage = .secondScheduled

        #expect(throws: ReminderChainCodecError.self) {
            try store.save(invalid)
        }
        #expect(persistence.operations.isEmpty)
        #expect(persistence.values.isEmpty)
    }

    @Test
    func crashBetweenShadowAndPayloadStillRecoversEveryCandidateID() {
        let persistence = MemoryReminderKeyValuePersistence()
        persistence.values[ReminderChainStore.shadowKey] = [
            "recover-t0",
            "recover-t30"
        ]
        let store = ReminderChainStore(persistence: persistence)
        #expect(
            store.load() == .corrupt(
                knownRequestIDs: ["recover-t0", "recover-t30"]
            )
        )
    }

    @Test
    func returnedPayloadWriteFailureRestoresPriorDurableChain() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        let prior = makeChain(ids: [.initial: "prior"])
        try store.save(prior)
        persistence.failedWriteKeys = [ReminderChainStore.payloadKey]
        let replacement = makeChain(ids: [.initial: "replacement"])

        #expect(throws: ReminderChainStoreError.self) {
            try store.save(replacement)
        }
        #expect(store.load() == .loaded(prior))
    }

    @Test
    func mutatingPayloadFailureRollsBackPayloadAndShadow() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        let prior = makeChain(ids: [.initial: "prior"])
        try store.save(prior)
        persistence.failedAfterMutationWriteKeys = [ReminderChainStore.payloadKey]

        #expect(throws: ReminderChainStoreError.self) {
            try store.save(makeChain(ids: [.initial: "replacement"]))
        }

        #expect(store.load() == .loaded(prior))
    }

    @Test
    func mutatingShadowFailureRollsBackThePriorShadow() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        let prior = makeChain(ids: [.initial: "prior"])
        try store.save(prior)
        persistence.failedAfterMutationWriteKeys = [ReminderChainStore.shadowKey]

        #expect(throws: ReminderChainStoreError.self) {
            try store.save(makeChain(ids: [.initial: "replacement"]))
        }

        #expect(store.load() == .loaded(prior))
    }

    @Test
    func shadowFailureNeverPublishesPayload() {
        let persistence = MemoryReminderKeyValuePersistence()
        persistence.failedWriteKeys = [ReminderChainStore.shadowKey]
        let store = ReminderChainStore(persistence: persistence)

        #expect(throws: ReminderChainStoreError.self) {
            try store.save(makeChain(ids: [.initial: "t0"]))
        }
        #expect(!persistence.containsValue(forKey: ReminderChainStore.payloadKey))
    }

    @Test
    func currentAndLegacyConflictReturnsBoundedUnionForCleanup() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        let chain = makeChain(ids: [.initial: "current"])
        try store.save(chain)
        persistence.values["router.pendingT0ID"] = "legacy-t0"
        persistence.values["router.pending30ID"] = "legacy-t30"
        persistence.values["router.pending60ID"] = "legacy-final"

        #expect(
            store.load() == .corrupt(
                knownRequestIDs: [
                    "current",
                    "legacy-final",
                    "legacy-t0",
                    "legacy-t30"
                ]
            )
        )
    }

    @Test
    func malformedTypesAndLegacyKeysRemainRecoverableAndClearIsExact() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let payload = try ReminderChainCodec.encode(
            makeChain(ids: [.initial: "payload-id"])
        )
        persistence.values[ReminderChainStore.payloadKey] = payload.data
        persistence.values[ReminderChainStore.shadowKey] = "wrong-type"
        persistence.values["router.pending30ID"] = "legacy-id"
        persistence.values["router.flowStage"] = 3
        persistence.values["router.lookalike"] = "preserve"

        let store = ReminderChainStore(persistence: persistence)
        #expect(
            store.load() == .corrupt(
                knownRequestIDs: ["legacy-id", "payload-id"]
            )
        )

        store.clear()
        #expect(persistence.values["router.lookalike"] as? String == "preserve")
        #expect(Set(ReminderChainStore.legacyKeys) == Set(ReminderLegacyMigration.allKeys))
    }

    @Test
    func fullCurrentRecoveryIdentitySetCannotBeEvictedByLegacyValues() {
        let persistence = MemoryReminderKeyValuePersistence()
        let currentIDs = (0..<ReminderChainCodec.maximumRecoverableRequestIDs)
            .map { String(format: "current-%03d", $0) }
        persistence.values[ReminderChainStore.shadowKey] = currentIDs
        persistence.values["router.pendingT0ID"] = "000-legacy-sorts-first"

        let store = ReminderChainStore(persistence: persistence)
        #expect(
            store.load() == .corrupt(knownRequestIDs: currentIDs.sorted())
        )
    }

    @Test
    func overlappingOwnersRemainIndependentAndReleaseIsTokenScoped() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)

        try store.recordCleanupCandidates(["a-only", "shared"], owner: ownerA)
        try store.recordCleanupCandidates(["b-only", "shared"], owner: ownerB)

        #expect(store.loadCleanupJournal() == snapshot([
            lease(ownerA, ["a-only", "shared"]),
            lease(ownerB, ["b-only", "shared"])
        ]))

        try store.subtractCleanupCandidates(
            ["a-only", "shared"],
            owner: ownerA
        )

        #expect(store.loadCleanupJournal() == snapshot([
            lease(ownerB, ["b-only", "shared"])
        ]))
        #expect(store.loadCleanupJournal().requestIDs == ["b-only", "shared"])
    }

    @Test
    func duplicateReleaseIsIdempotentAndCannotEraseAnotherOwner() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        try store.recordCleanupCandidates(["shared"], owner: ownerA)
        try store.recordCleanupCandidates(["shared"], owner: ownerB)
        try store.subtractCleanupCandidates(["shared"], owner: ownerA)
        let afterFirstRelease = store.loadCleanupJournal()
        let operationCount = persistence.operations.count
        persistence.failedWriteKeys = [ReminderChainStore.cleanupJournalKey]

        try store.subtractCleanupCandidates(["shared"], owner: ownerA)

        #expect(store.loadCleanupJournal() == afterFirstRelease)
        #expect(afterFirstRelease == snapshot([lease(ownerB, ["shared"])]))
        #expect(persistence.operations.count == operationCount)
    }

    @Test
    func duplicateRecordIsAWriteFreeIdempotentNoOp() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        try store.recordCleanupCandidates(["same"], owner: ownerA)
        let before = store.loadCleanupJournal()
        let operationCount = persistence.operations.count
        persistence.failedWriteKeys = [ReminderChainStore.cleanupJournalKey]

        try store.recordCleanupCandidates(["same"], owner: ownerA)

        #expect(store.loadCleanupJournal() == before)
        #expect(persistence.operations.count == operationCount)
    }

    @Test
    func exactLeaseTokensAndRecordsRecoverDeterministically() throws {
        let firstPersistence = MemoryReminderKeyValuePersistence()
        let firstStore = ReminderChainStore(persistence: firstPersistence)
        try firstStore.recordCleanupCandidates(["shared", "b"], owner: ownerB)
        try firstStore.recordCleanupCandidates(["a", "shared"], owner: ownerA)
        let expected = snapshot([
            lease(ownerA, ["a", "shared"]),
            lease(ownerB, ["b", "shared"])
        ])

        #expect(firstStore.loadCleanupJournal() == expected)
        #expect(
            ReminderChainStore(persistence: firstPersistence)
                .loadCleanupJournal() == expected
        )
        let encoded = try #require(
            firstPersistence.data(
                forKey: ReminderChainStore.cleanupJournalKey
            )
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: encoded)
                as? [String: Any]
        )
        #expect(object["schemaVersion"] as? Int == 2)

        let secondPersistence = MemoryReminderKeyValuePersistence()
        let secondStore = ReminderChainStore(persistence: secondPersistence)
        try secondStore.recordCleanupCandidates(["shared", "a"], owner: ownerA)
        try secondStore.recordCleanupCandidates(["b", "shared"], owner: ownerB)

        #expect(
            firstPersistence.data(forKey: ReminderChainStore.cleanupJournalKey)
                == secondPersistence.data(forKey: ReminderChainStore.cleanupJournalKey)
        )
    }

    @Test
    func legacyStringArrayMigratesToOneStableSyntheticLease() {
        let persistence = MemoryReminderKeyValuePersistence()
        persistence.values[ReminderChainStore.legacyCleanupJournalKey] = [
            "z", "a", "z", "", "   ", String(repeating: "x", count: 257)
        ]
        let store = ReminderChainStore(persistence: persistence)

        let recovered = store.loadCleanupJournal()

        #expect(recovered == snapshot([
            lease(ReminderCleanupJournal.legacyLeaseToken, ["a", "z"])
        ]))
        #expect(persistence.data(forKey: ReminderChainStore.cleanupJournalKey) != nil)
        #expect(
            !persistence.containsValue(
                forKey: ReminderChainStore.legacyCleanupJournalKey
            )
        )
        #expect(
            ReminderChainStore(persistence: persistence)
                .loadCleanupJournal() == recovered
        )
    }

    @Test
    func oversizedLegacyJournalIsBoundedButNeverSilentlyMigratedAway() {
        let persistence = MemoryReminderKeyValuePersistence()
        let values = (0...ReminderChainCodec.maximumRecoverableRequestIDs)
            .map { String(format: "legacy-%03d", $0) }
        persistence.values[ReminderChainStore.legacyCleanupJournalKey] = values
        let store = ReminderChainStore(persistence: persistence)

        let recovered = store.loadCleanupJournal()

        #expect(recovered.requiresReset)
        #expect(
            recovered.requestIDs
                == Array(
                    values.sorted().prefix(
                        ReminderChainCodec.maximumRecoverableRequestIDs
                    )
                )
        )
        #expect(
            persistence.stringArray(
                forKey: ReminderChainStore.legacyCleanupJournalKey
            ) == values
        )
        #expect(
            !persistence.containsValue(
                forKey: ReminderChainStore.cleanupJournalKey
            )
        )
    }

    @Test
    func failedLegacyRemovalRollsBackTheOpportunisticV2Migration() {
        let persistence = MemoryReminderKeyValuePersistence()
        let legacy = ["legacy-a", "legacy-b"]
        persistence.values[ReminderChainStore.legacyCleanupJournalKey] = legacy
        persistence.failedRemoveKeys = [
            ReminderChainStore.legacyCleanupJournalKey
        ]
        let store = ReminderChainStore(persistence: persistence)

        #expect(store.loadCleanupJournal() == snapshot([
            lease(ReminderCleanupJournal.legacyLeaseToken, legacy)
        ]))
        #expect(
            persistence.stringArray(
                forKey: ReminderChainStore.legacyCleanupJournalKey
            ) == legacy
        )
        #expect(
            !persistence.containsValue(
                forKey: ReminderChainStore.cleanupJournalKey
            )
        )
    }

    @Test
    func corruptOrOversizedV2PayloadIsRejectedWithoutMutation() {
        for data in [
            Data("not-json".utf8),
            Data(#"{"leases":[],"schemaVersion":1}"#.utf8),
            Data(repeating: 0x41, count: ReminderCleanupJournal.maximumEncodedBytes + 1)
        ] {
            let persistence = MemoryReminderKeyValuePersistence()
            persistence.values[ReminderChainStore.cleanupJournalKey] = data
            let store = ReminderChainStore(persistence: persistence)

            let snapshot = store.loadCleanupJournal()
            #expect(snapshot.isEmpty)
            #expect(snapshot.requiresReset)
            #expect(throws: ReminderChainStoreError.self) {
                try store.recordCleanupCandidates(["new"], owner: ownerA)
            }
            #expect(
                persistence.data(forKey: ReminderChainStore.cleanupJournalKey)
                    == data
            )
        }
    }

    @Test(arguments: [false, true])
    func journalOnlyResetRepairsCorruptV2WithoutErasingMainChain(
        oversized: Bool
    ) throws {
        let persistence = MemoryReminderKeyValuePersistence()
        persistence.values["unrelated"] = "keep"
        let store = ReminderChainStore(persistence: persistence)
        let chain = makeChain(ids: [.initial: "durable-main"])
        try store.save(chain)
        let corruptData = oversized
            ? Data(
                repeating: 0x41,
                count: ReminderCleanupJournal.maximumEncodedBytes + 1
            )
            : Data("not-json".utf8)
        persistence.values[ReminderChainStore.cleanupJournalKey] = corruptData

        #expect(store.loadCleanupJournal().requiresReset)

        try store.clearCleanupJournal()

        #expect(store.load() == .loaded(chain))
        #expect(store.loadCleanupJournal() == .empty)
        #expect(persistence.values["unrelated"] as? String == "keep")
        #expect(
            !persistence.containsValue(
                forKey: ReminderChainStore.cleanupJournalKey
            )
        )
        try store.recordCleanupCandidates(["after-reset"], owner: ownerA)
        #expect(store.loadCleanupJournal() == snapshot([
            lease(ownerA, ["after-reset"])
        ]))
    }

    @Test
    func malformedLegacyJournalAlsoRequiresJournalOnlyReset() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        let chain = makeChain(ids: [.initial: "durable-main"])
        try store.save(chain)
        persistence.values[ReminderChainStore.legacyCleanupJournalKey]
            = "wrong-type"

        #expect(store.loadCleanupJournal().requiresReset)

        try store.clearCleanupJournal()

        #expect(store.load() == .loaded(chain))
        #expect(store.loadCleanupJournal() == .empty)
    }

    @Test
    func validLegacyLeaseRemainsRecoverableAlongsideCorruptV2() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let legacy = ["legacy-a", "legacy-b"]
        persistence.values[ReminderChainStore.cleanupJournalKey]
            = Data("not-json".utf8)
        persistence.values[ReminderChainStore.legacyCleanupJournalKey] = legacy
        let store = ReminderChainStore(persistence: persistence)

        let recovered = store.loadCleanupJournal()

        #expect(recovered.requiresReset)
        #expect(recovered == ReminderCleanupJournalSnapshot(
            leases: [
                lease(ReminderCleanupJournal.legacyLeaseToken, legacy)
            ],
            requiresReset: true
        ))
        try store.clearCleanupJournal()
        #expect(store.loadCleanupJournal() == .empty)
    }

    @Test
    func failedJournalOnlyResetRollsBackExactCorruptV2Data() {
        let persistence = MemoryReminderKeyValuePersistence()
        let corruptData = Data("not-json".utf8)
        let legacy = ["legacy"]
        persistence.values[ReminderChainStore.cleanupJournalKey] = corruptData
        persistence.values[ReminderChainStore.legacyCleanupJournalKey] = legacy
        persistence.failedRemoveKeys = [
            ReminderChainStore.legacyCleanupJournalKey
        ]
        let store = ReminderChainStore(persistence: persistence)

        #expect(throws: ReminderChainStoreError.self) {
            try store.clearCleanupJournal()
        }

        #expect(
            persistence.data(forKey: ReminderChainStore.cleanupJournalKey)
                == corruptData
        )
        #expect(
            persistence.stringArray(
                forKey: ReminderChainStore.legacyCleanupJournalKey
            ) == legacy
        )
    }

    @Test
    func failedCompensatingRestoreRetainsExactDurableResetBackup() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let corruptData = Data("not-json".utf8)
        persistence.values[ReminderChainStore.cleanupJournalKey] = corruptData
        persistence.values[ReminderChainStore.legacyCleanupJournalKey]
            = ["legacy"]
        persistence.failedRemoveKeys = [
            ReminderChainStore.legacyCleanupJournalKey
        ]
        persistence.failedWriteKeys = [ReminderChainStore.cleanupJournalKey]
        let store = ReminderChainStore(persistence: persistence)

        #expect(throws: ReminderChainStoreError.self) {
            try store.clearCleanupJournal()
        }

        #expect(
            persistence.data(
                forKey: ReminderChainStore.cleanupJournalResetBackupKey
            ) == corruptData
        )
        #expect(store.loadCleanupJournal().requiresReset)
        #expect(store.loadCleanupJournal().requestIDs == ["legacy"])

        persistence.failedRemoveKeys = []
        persistence.failedWriteKeys = []
        try store.clearCleanupJournal()
        #expect(store.loadCleanupJournal() == .empty)
    }

    @Test
    func uniqueIDAndLeaseCapacityCannotSilentlyEvictState() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        let fullIDSet = (0..<ReminderChainCodec.maximumRecoverableRequestIDs)
            .map { String(format: "existing-%03d", $0) }
        try store.recordCleanupCandidates(fullIDSet, owner: ownerA)

        try store.recordCleanupCandidates([fullIDSet[0]], owner: ownerB)
        #expect(throws: ReminderChainStoreError.self) {
            try store.recordCleanupCandidates(["new-unique-id"], owner: ownerB)
        }
        #expect(store.loadCleanupJournal().requestIDs == fullIDSet.sorted())

        let leasePersistence = MemoryReminderKeyValuePersistence()
        let leaseStore = ReminderChainStore(persistence: leasePersistence)
        for index in 0..<ReminderCleanupJournal.maximumLeaseCount {
            try leaseStore.recordCleanupCandidates(
                ["shared"],
                owner: owner(index)
            )
        }
        #expect(throws: ReminderChainStoreError.self) {
            try leaseStore.recordCleanupCandidates(
                ["shared"],
                owner: owner(ReminderCleanupJournal.maximumLeaseCount)
            )
        }
        #expect(
            leaseStore.loadCleanupJournal().leases.count
                == ReminderCleanupJournal.maximumLeaseCount
        )
    }

    @Test(arguments: [JournalFailureMode.returned, .successfulNoOp, .mutating])
    func failedLeaseWriteRestoresExactPriorPayload(
        mode: JournalFailureMode
    ) throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        try store.recordCleanupCandidates(["existing"], owner: ownerA)
        let beforeSnapshot = store.loadCleanupJournal()
        let beforeData = persistence.data(
            forKey: ReminderChainStore.cleanupJournalKey
        )
        mode.arm(persistence, key: ReminderChainStore.cleanupJournalKey)

        #expect(throws: ReminderChainStoreError.self) {
            try store.recordCleanupCandidates(["candidate"], owner: ownerB)
        }

        #expect(store.loadCleanupJournal() == beforeSnapshot)
        #expect(
            persistence.data(forKey: ReminderChainStore.cleanupJournalKey)
                == beforeData
        )
    }

    @Test
    func failedTokenScopedSubtractionRestoresEveryLeaseExactly() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        try store.recordCleanupCandidates(["a", "shared"], owner: ownerA)
        try store.recordCleanupCandidates(["b", "shared"], owner: ownerB)
        let beforeSnapshot = store.loadCleanupJournal()
        let beforeData = persistence.data(
            forKey: ReminderChainStore.cleanupJournalKey
        )
        persistence.failedAfterMutationWriteKeys = [
            ReminderChainStore.cleanupJournalKey
        ]

        #expect(throws: ReminderChainStoreError.self) {
            try store.subtractCleanupCandidates(["a"], owner: ownerA)
        }

        #expect(store.loadCleanupJournal() == beforeSnapshot)
        #expect(
            persistence.data(forKey: ReminderChainStore.cleanupJournalKey)
                == beforeData
        )
    }

    @Test
    func failedFinalLeaseRemovalRetainsTheExactLease() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        let store = ReminderChainStore(persistence: persistence)
        try store.recordCleanupCandidates(["only"], owner: ownerA)
        let beforeSnapshot = store.loadCleanupJournal()
        let beforeData = persistence.data(
            forKey: ReminderChainStore.cleanupJournalKey
        )
        persistence.failedRemoveKeys = [ReminderChainStore.cleanupJournalKey]

        #expect(throws: ReminderChainStoreError.self) {
            try store.subtractCleanupCandidates(["only"], owner: ownerA)
        }

        #expect(store.loadCleanupJournal() == beforeSnapshot)
        #expect(
            persistence.data(forKey: ReminderChainStore.cleanupJournalKey)
                == beforeData
        )
    }

    @Test
    func mainClearPreservesLeasesAndFullClearRemovesEveryOwnedKey() throws {
        let persistence = MemoryReminderKeyValuePersistence()
        persistence.values["unrelated"] = "keep"
        let store = ReminderChainStore(persistence: persistence)
        try store.save(makeChain(ids: [.initial: "t0"]))
        try store.recordCleanupCandidates(["t0"], owner: ownerA)
        let journal = store.loadCleanupJournal()

        store.clear()

        #expect(store.load() == .empty)
        #expect(store.loadCleanupJournal() == journal)

        store.clearAllOwnedState()

        #expect(store.loadCleanupJournal().isEmpty)
        #expect(persistence.values["unrelated"] as? String == "keep")
        for key in ReminderChainStore.ownedKeys {
            #expect(!persistence.containsValue(forKey: key))
        }
    }

    private var ownerA: UUID {
        UUID(uuidString: "00000000-0000-0000-0000-00000000000a")!
    }

    private var ownerB: UUID {
        UUID(uuidString: "00000000-0000-0000-0000-00000000000b")!
    }

    private func owner(_ index: Int) -> UUID {
        UUID(
            uuidString: String(
                format: "00000000-0000-0000-0000-%012x",
                index + 1
            )
        )!
    }

    private func lease(
        _ token: UUID,
        _ requestIDs: [String]
    ) -> ReminderCleanupLease {
        ReminderCleanupLease(token: token, requestIDs: requestIDs)
    }

    private func snapshot(
        _ leases: [ReminderCleanupLease]
    ) -> ReminderCleanupJournalSnapshot {
        ReminderCleanupJournalSnapshot(leases: leases)
    }

    private func makeChain(
        ids: [ReminderRole: String]
    ) -> ReminderChain {
        let createdAt = ReminderFixture.parse("2026-07-10T10:00:00-07:00")
        return ReminderChain(
            chainID: UUID(uuidString: "00000000-0000-0000-0000-000000000123")!,
            flowDay: "2026-07-10",
            createdAt: createdAt,
            expiresAt: PacificParkingCalendar().nextBoundary(after: createdAt),
            stage: ids.keys.contains(.second) ? .secondScheduled : .initialScheduled,
            pendingRequestIDs: ids
        )
    }
}

enum JournalFailureMode: CaseIterable {
    case returned
    case successfulNoOp
    case mutating

    func arm(
        _ persistence: MemoryReminderKeyValuePersistence,
        key: String
    ) {
        switch self {
        case .returned:
            persistence.failedWriteKeys = [key]
        case .successfulNoOp:
            persistence.successfulNoOpWriteKeys = [key]
        case .mutating:
            persistence.failedAfterMutationWriteKeys = [key]
        }
    }
}

final class MemoryReminderKeyValuePersistence: ReminderKeyValuePersisting {
    var values: [String: Any] = [:]
    var failedWriteKeys: Set<String> = []
    var failedAfterMutationWriteKeys: Set<String> = []
    var successfulNoOpWriteKeys: Set<String> = []
    var failedRemoveKeys: Set<String> = []
    private(set) var operations: [String] = []

    func data(forKey key: String) -> Data? {
        values[key] as? Data
    }

    func stringArray(forKey key: String) -> [String]? {
        values[key] as? [String]
    }

    func string(forKey key: String) -> String? {
        values[key] as? String
    }

    func containsValue(forKey key: String) -> Bool {
        values[key] != nil
    }

    @discardableResult
    func persist(_ data: Data, forKey key: String) -> Bool {
        operations.append("data:\(key)")
        guard !failedWriteKeys.contains(key) else { return false }
        guard !successfulNoOpWriteKeys.contains(key) else { return true }
        values[key] = data
        if failedAfterMutationWriteKeys.remove(key) != nil { return false }
        return true
    }

    @discardableResult
    func persist(_ strings: [String], forKey key: String) -> Bool {
        operations.append("strings:\(key)")
        guard !failedWriteKeys.contains(key) else { return false }
        guard !successfulNoOpWriteKeys.contains(key) else { return true }
        values[key] = strings
        if failedAfterMutationWriteKeys.remove(key) != nil { return false }
        return true
    }

    func removeValue(forKey key: String) {
        operations.append("remove:\(key)")
        guard !failedRemoveKeys.contains(key) else { return }
        values[key] = nil
    }
}
