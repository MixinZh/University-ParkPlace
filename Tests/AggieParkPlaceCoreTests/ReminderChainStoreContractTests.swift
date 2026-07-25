import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ReminderChainStoreContractTests")
struct ReminderChainStoreContractTests {
    private let calendar = PacificParkingCalendar()

    @Test
    func everyValidStageShapeRoundTripsThroughAKeyedVersionedEnvelope() throws {
        let shapes: [(ReminderStage, [ReminderRole: String])] = [
            (.initialScheduled, [.initial: "initial-id"]),
            (.secondScheduled, [.second: "second-id"]),
            (.secondScheduled, [.initial: "initial-id", .second: "second-id"]),
            (.finalScheduled, [.final: "final-id"]),
            (.completed, [:])
        ]

        for (stage, requestIDs) in shapes {
            let chain = validChain(stage: stage, requestIDs: requestIDs)
            let payload = try ReminderChainCodec.encode(chain)
            #expect(
                ReminderChainCodec.decode(
                    data: payload.data,
                    shadowPendingIDs: payload.shadowPendingIDs
                ) == .loaded(chain)
            )

            let object = try #require(
                JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
            )
            #expect(object["schemaVersion"] as? Int == 2)
            #expect(object["requestIDs"] is [String: String])
            #expect(!(object["requestIDs"] is [Any]))
            #expect(payload.shadowPendingIDs == requestIDs.values.sorted())
        }
    }

    @Test
    func encodingIsDeterministicAndUsesExplicitNumericDates() throws {
        let chain = validChain(
            stage: .secondScheduled,
            requestIDs: [.second: "b", .initial: "a"]
        )
        let first = try ReminderChainCodec.encode(chain)
        let second = try ReminderChainCodec.encode(chain)
        #expect(first == second)

        let text = try #require(String(data: first.data, encoding: .utf8))
        #expect(text.first == "{")
        #expect(text.contains("\"createdAtSecondsSince1970\":"))
        #expect(text.contains("\"expiresAtSecondsSince1970\":"))
        #expect(!text.contains("createdAt\":"))
        #expect(text.range(of: "\"initial\":\"a\"")!.lowerBound < text.range(of: "\"second\":\"b\"")!.lowerBound)
    }

    @Test
    func actionContextRoundTripsEveryIdentityField() throws {
        let context = ReminderActionContext(
            requestID: "request-id",
            chainID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            flowDay: "2026-07-10",
            role: .second
        )
        let data = try JSONEncoder().encode(context)
        #expect(try JSONDecoder().decode(ReminderActionContext.self, from: data) == context)
    }

    @Test
    func missingAndMalformedPayloadsHaveDistinctRecoveryResults() {
        #expect(ReminderChainCodec.decode(data: nil, shadowPendingIDs: []) == .empty)
        #expect(
            ReminderChainCodec.decode(data: nil, shadowPendingIDs: ["shadow"])
                == .corrupt(knownRequestIDs: ["shadow"])
        )
        #expect(
            ReminderChainCodec.decode(data: nil, shadowPendingIDs: [""])
                == .corrupt(knownRequestIDs: [])
        )
        #expect(
            ReminderChainCodec.decode(data: Data("not-json".utf8), shadowPendingIDs: [])
                == .corrupt(knownRequestIDs: [])
        )
        #expect(
            ReminderChainCodec.decode(
                data: Data("not-json".utf8),
                shadowPendingIDs: ["shadow"]
            ) == .corrupt(knownRequestIDs: ["shadow"])
        )
    }

    @Test
    func shadowMismatchReturnsSortedUnionForCancellation() throws {
        let payload = try ReminderChainCodec.encode(
            validChain(stage: .initialScheduled, requestIDs: [.initial: "payload"])
        )
        #expect(
            ReminderChainCodec.decode(
                data: payload.data,
                shadowPendingIDs: ["shadow"]
            ) == .corrupt(knownRequestIDs: ["payload", "shadow"])
        )
    }

    @Test
    func semanticCorruptionStillRecoversRawPayloadAndShadowIDs() throws {
        let payload = try ReminderChainCodec.encode(
            validChain(stage: .initialScheduled, requestIDs: [.initial: "payload"])
        )
        var object = try #require(
            JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
        )
        object["flowDay"] = "wrong-day"
        let corrupt = try JSONSerialization.data(withJSONObject: object)

        #expect(
            ReminderChainCodec.decode(data: corrupt, shadowPendingIDs: ["shadow"])
                == .corrupt(knownRequestIDs: ["payload", "shadow"])
        )
    }

    @Test
    func extremeFinitePersistedDatesAreCorruptInsteadOfTrapping() throws {
        let payload = try ReminderChainCodec.encode(validChain())
        var object = try #require(
            JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
        )
        let createdSeconds = Double.greatestFiniteMagnitude.nextDown
        object["flowDay"] = calendar.identifier(
            for: Date(timeIntervalSince1970: createdSeconds)
        )
        object["createdAtSecondsSince1970"] = createdSeconds
        object["expiresAtSecondsSince1970"] = Double.greatestFiniteMagnitude
        let data = try JSONSerialization.data(withJSONObject: object)

        #expect(
            ReminderChainCodec.decode(data: data, shadowPendingIDs: ["initial-id"])
                == .corrupt(knownRequestIDs: ["initial-id"])
        )
    }

    @Test
    func payloadRecoveryIdentityCannotBeEvictedByAFullHostileShadow() throws {
        let payload = try ReminderChainCodec.encode(
            validChain(requestIDs: [.initial: "zz-payload"])
        )
        var object = try #require(
            JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
        )
        object["flowDay"] = "wrong-day"
        let data = try JSONSerialization.data(withJSONObject: object)
        let shadow = (0..<ReminderChainCodec.maximumRecoverableRequestIDs)
            .map { String(format: "aa-shadow-%03d", $0) }

        guard case .corrupt(let known) = ReminderChainCodec.decode(
            data: data,
            shadowPendingIDs: shadow
        ) else {
            Issue.record("Expected corrupt result")
            return
        }
        #expect(known.contains("zz-payload"))
        #expect(known.count == ReminderChainCodec.maximumRecoverableRequestIDs)
        #expect(known == known.sorted())
    }

    @Test
    func unknownSchemaStageAndRoleRecoverKnownPayloadIDs() throws {
        let payload = try ReminderChainCodec.encode(
            validChain(stage: .initialScheduled, requestIDs: [.initial: "payload"])
        )
        let base = try #require(
            JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
        )

        for mutation in ["schema", "stage", "role"] {
            var object = base
            switch mutation {
            case "schema": object["schemaVersion"] = 99
            case "stage": object["stage"] = "unknown-stage"
            default: object["requestIDs"] = ["unknown-role": "payload"]
            }
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(
                ReminderChainCodec.decode(data: data, shadowPendingIDs: ["shadow"])
                    == .corrupt(knownRequestIDs: ["payload", "shadow"])
            )
        }
    }

    @Test
    func decodeUsesTheSameExpiryAndStageShapeValidationAsEncode() throws {
        let payload = try ReminderChainCodec.encode(validChain())
        let base = try #require(
            JSONSerialization.jsonObject(with: payload.data) as? [String: Any]
        )

        var wrongExpiry = base
        wrongExpiry["expiresAtSecondsSince1970"] =
            (try #require(base["expiresAtSecondsSince1970"] as? Double)) + 1

        var wrongShape = base
        wrongShape["stage"] = ReminderStage.secondScheduled.rawValue

        for object in [wrongExpiry, wrongShape] {
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(
                ReminderChainCodec.decode(data: data, shadowPendingIDs: ["initial-id"])
                    == .corrupt(knownRequestIDs: ["initial-id"])
            )
        }
    }

    @Test
    func wrongDayWrongExpiryAndNonfiniteDatesCannotEncode() {
        var wrongDay = validChain()
        wrongDay.flowDay = "2026-07-09"
        expectEncodeFailure(wrongDay)

        var wrongExpiry = validChain()
        wrongExpiry.expiresAt = wrongExpiry.expiresAt.addingTimeInterval(1)
        expectEncodeFailure(wrongExpiry)

        var invalidCreated = validChain()
        invalidCreated.createdAt = Date(timeIntervalSince1970: .infinity)
        expectEncodeFailure(invalidCreated)

        var extremeCreated = validChain()
        extremeCreated.createdAt = Date(
            timeIntervalSince1970: Double.greatestFiniteMagnitude
        )
        extremeCreated.expiresAt = extremeCreated.createdAt
        expectEncodeFailure(extremeCreated)
    }

    @Test
    func emptyDuplicateAndInvalidStageRequestIdentitiesCannotEncode() {
        let invalidShapes: [(ReminderStage, [ReminderRole: String])] = [
            (.initialScheduled, [:]),
            (.initialScheduled, [.initial: "   "]),
            (.secondScheduled, [.initial: "same", .second: "same"]),
            (.secondScheduled, [.initial: "only-initial"]),
            (.finalScheduled, [.second: "second", .final: "final"]),
            (.completed, [.final: "final"])
        ]
        for (stage, ids) in invalidShapes {
            expectEncodeFailure(validChain(stage: stage, requestIDs: ids))
        }
    }

    @Test
    func hostileShadowIsBoundedCanonicalAndNeverReturnedVerbatim() {
        let oversized = String(repeating: "x", count: ReminderChainCodec.maximumRequestIDLength + 1)
        let input = ["", "valid", "valid", oversized]
            + (0..<(ReminderChainCodec.maximumRecoverableRequestIDs + 20)).map { "id-\($0)" }
        guard case .corrupt(let known) = ReminderChainCodec.decode(
            data: Data("bad".utf8),
            shadowPendingIDs: input
        ) else {
            Issue.record("Expected corrupt result")
            return
        }
        #expect(known == Array(Set(known)).sorted())
        #expect(known.count <= ReminderChainCodec.maximumRecoverableRequestIDs)
        #expect(!known.contains(""))
        #expect(!known.contains(oversized))
    }

    @Test
    func legacyMigrationInventoryIsExactAndPendingValuesAreCanonical() {
        #expect(
            ReminderLegacyMigration.allKeys == [
                "router.flowDay",
                "router.flowStage",
                "router.lastNotifyAt",
                "router.pendingT0ID",
                "router.pending30ID",
                "router.pending60ID",
                "router.flowExpiration"
            ]
        )
        #expect(
            ReminderLegacyMigration.pendingIDs(in: [
                "router.pendingT0ID": "t0",
                "router.pending30ID": "same",
                "router.pending60ID": "same",
                "router.unrelated": "must-not-migrate"
            ]) == ["same", "t0"]
        )
        #expect(
            ReminderLegacyMigration.pendingIDs(in: [
                "router.pendingT0ID": "",
                "router.pending30ID": "   "
            ]).isEmpty
        )
    }

    private func validChain(
        stage: ReminderStage = .initialScheduled,
        requestIDs: [ReminderRole: String] = [.initial: "initial-id"]
    ) -> ReminderChain {
        let createdAt = parse("2026-07-10T10:00:00-07:00")
        return ReminderChain(
            chainID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            flowDay: calendar.identifier(for: createdAt),
            createdAt: createdAt,
            expiresAt: calendar.nextBoundary(after: createdAt),
            stage: stage,
            pendingRequestIDs: requestIDs
        )
    }

    private func expectEncodeFailure(_ chain: ReminderChain) {
        do {
            _ = try ReminderChainCodec.encode(chain)
            Issue.record("Expected encode to reject invalid chain")
        } catch {
            // Expected.
        }
    }

    private func parse(_ value: String) -> Date {
        guard let date = ISO8601DateFormatter().date(from: value) else {
            fatalError("Invalid test date: \(value)")
        }
        return date
    }
}
