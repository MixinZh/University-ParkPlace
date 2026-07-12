import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("ReminderNotificationMetadataTests")
struct ReminderNotificationMetadataTests {
    private let initial = ReminderActionContext(
        requestID: "initial-id",
        chainID: UUID(uuidString: "00000000-0000-0000-0000-000000000321")!,
        flowDay: "2026-07-10",
        role: .initial
    )

    @Test
    func metadataRoundTripsOnlyTheThreeStableIdentityFields() {
        let encoded = ReminderNotificationMetadata.encode(initial)
        #expect(Set(encoded.keys.compactMap { $0 as? String }) == Set([
            ReminderNotificationMetadata.chainIDKey,
            ReminderNotificationMetadata.flowDayKey,
            ReminderNotificationMetadata.roleKey
        ]))
        #expect(
            ReminderNotificationMetadata.decode(
                userInfo: encoded,
                requestID: initial.requestID
            ) == initial
        )
    }

    @Test
    func missingWrongTypeAndInvalidIdentityValuesAreRejected() {
        let valid = ReminderNotificationMetadata.encode(initial)
        for key in [
            ReminderNotificationMetadata.chainIDKey,
            ReminderNotificationMetadata.flowDayKey,
            ReminderNotificationMetadata.roleKey
        ] {
            var missing = valid
            missing[key] = nil
            #expect(
                ReminderNotificationMetadata.decode(
                    userInfo: missing,
                    requestID: initial.requestID
                ) == nil
            )

            var wrongType = valid
            wrongType[key] = 42
            #expect(
                ReminderNotificationMetadata.decode(
                    userInfo: wrongType,
                    requestID: initial.requestID
                ) == nil
            )
        }

        for requestID in ["", "   ", String(repeating: "x", count: 257)] {
            #expect(
                ReminderNotificationMetadata.decode(
                    userInfo: valid,
                    requestID: requestID
                ) == nil
            )
        }

        for (key, value) in [
            (ReminderNotificationMetadata.chainIDKey, "not-a-uuid"),
            (ReminderNotificationMetadata.flowDayKey, "2026-7-10"),
            (ReminderNotificationMetadata.flowDayKey, "2026/07/10"),
            (ReminderNotificationMetadata.flowDayKey, "2026-99-99"),
            (ReminderNotificationMetadata.flowDayKey, "2026-02-31"),
            (ReminderNotificationMetadata.flowDayKey, "2025-02-29"),
            (ReminderNotificationMetadata.roleKey, "unknown")
        ] {
            var invalid = valid
            invalid[key] = value
            #expect(
                ReminderNotificationMetadata.decode(
                    userInfo: invalid,
                    requestID: initial.requestID
                ) == nil
            )
        }

        var validLeapDay = valid
        validLeapDay[ReminderNotificationMetadata.flowDayKey] = "2024-02-29"
        #expect(
            ReminderNotificationMetadata.decode(
                userInfo: validLeapDay,
                requestID: initial.requestID
            )?.flowDay == "2024-02-29"
        )
    }

    @Test(arguments: [
        ("PAY_DECIDE", "PAY_MARK_PAID", ReminderRole.initial, ReminderNotificationAction.paid),
        ("PAY_DECIDE", "PAY_MARK_PAID", ReminderRole.second, ReminderNotificationAction.paid),
        ("PAY_DECIDE", "PAY_REMIND_LATER", ReminderRole.initial, ReminderNotificationAction.snooze),
        ("PAY_DECIDE", "PAY_REMIND_LATER", ReminderRole.second, ReminderNotificationAction.snooze),
        ("PAY_DECIDE", ReminderNotificationResponsePolicy.defaultActionIdentifier, ReminderRole.initial, ReminderNotificationAction.open),
        ("PAY_DECIDE", ReminderNotificationResponsePolicy.defaultActionIdentifier, ReminderRole.second, ReminderNotificationAction.open),
        ("PAY_OPEN", ReminderNotificationResponsePolicy.defaultActionIdentifier, ReminderRole.final, ReminderNotificationAction.open)
    ])
    func exactCategoryActionRoleMatrixRoutes(
        category: String,
        actionIdentifier: String,
        role: ReminderRole,
        action: ReminderNotificationAction
    ) {
        var context = initial
        context.role = role
        #expect(
            ReminderNotificationResponsePolicy.classify(
                requestIdentifier: context.requestID,
                categoryIdentifier: category,
                actionIdentifier: actionIdentifier,
                context: context
            ) == .route(action)
        )
    }

    @Test
    func invalidReminderCombinationsAreRejectedBeforeRouterWork() {
        for (category, action, role) in [
            ("PAY_OPEN", "PAY_MARK_PAID", ReminderRole.final),
            ("PAY_OPEN", "PAY_REMIND_LATER", ReminderRole.final),
            ("PAY_OPEN", ReminderNotificationResponsePolicy.defaultActionIdentifier, ReminderRole.initial),
            ("PAY_DECIDE", "PAY_MARK_PAID", ReminderRole.final),
            ("PAY_DECIDE", "unknown", ReminderRole.initial)
        ] {
            var context = initial
            context.role = role
            #expect(
                ReminderNotificationResponsePolicy.classify(
                    requestIdentifier: context.requestID,
                    categoryIdentifier: category,
                    actionIdentifier: action,
                    context: context
                ) == .rejectMalformedReminder
            )
        }

        #expect(
            ReminderNotificationResponsePolicy.classify(
                requestIdentifier: initial.requestID,
                categoryIdentifier: "PAY_DECIDE",
                actionIdentifier: "PAY_MARK_PAID",
                context: nil
            ) == .rejectMalformedReminder
        )
    }

    @Test
    func diagnosticsReportsDismissAndUnrelatedResponsesStayStateNeutral() {
        for (identifier, category, action) in [
            ("diagnostic.test.abc", "PAY_DECIDE", "PAY_MARK_PAID"),
            ("report.abc", "REPORT_ALERT", ReminderNotificationResponsePolicy.defaultActionIdentifier),
            ("other", "OTHER", ReminderNotificationResponsePolicy.defaultActionIdentifier),
            (initial.requestID, "PAY_DECIDE", ReminderNotificationResponsePolicy.dismissActionIdentifier)
        ] {
            #expect(
                ReminderNotificationResponsePolicy.classify(
                    requestIdentifier: identifier,
                    categoryIdentifier: category,
                    actionIdentifier: action,
                    context: initial
                ) == .stateNeutral
            )
        }
    }
}
