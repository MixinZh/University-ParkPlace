import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import AggieParkPlaceCore
#else
@testable import AggieParkPlace
#endif

@Suite("PacificParkingCalendarTests")
struct PacificParkingCalendarTests {
    private let parkingCalendar = PacificParkingCalendar()

    @Test
    func summerIdentifierAndBoundaryUsePacificCivilTime() {
        let date = parse("2026-07-10T23:50:00-07:00")
        #expect(parkingCalendar.identifier(for: date) == "2026-07-10")
        #expect(
            parkingCalendar.nextBoundary(after: date)
                == parse("2026-07-11T00:00:00-07:00")
        )
    }

    @Test
    func utcInstantsOnEitherSideOfPacificMidnightHaveDifferentDays() {
        #expect(
            parkingCalendar.identifier(for: parse("2026-07-11T06:59:59Z"))
                == "2026-07-10"
        )
        #expect(
            parkingCalendar.identifier(for: parse("2026-07-11T07:00:00Z"))
                == "2026-07-11"
        )
    }

    @Test
    func exactMidnightBelongsToNewDayAndReturnsFollowingMidnight() {
        let midnight = parse("2026-07-11T00:00:00-07:00")
        #expect(parkingCalendar.identifier(for: midnight) == "2026-07-11")
        #expect(
            parkingCalendar.nextBoundary(after: midnight)
                == parse("2026-07-12T00:00:00-07:00")
        )
    }

    @Test
    func springForwardDayEndsAtNextCivilMidnightAfterTwentyThreeHours() {
        let start = parse("2026-03-08T00:00:00-08:00")
        let boundary = parkingCalendar.nextBoundary(after: start)
        #expect(boundary == parse("2026-03-09T00:00:00-07:00"))
        #expect(boundary.timeIntervalSince(start) == 23 * 60 * 60)
    }

    @Test
    func fallBackDayEndsAtNextCivilMidnightAfterTwentyFiveHours() {
        let start = parse("2026-11-01T00:00:00-07:00")
        let boundary = parkingCalendar.nextBoundary(after: start)
        #expect(boundary == parse("2026-11-02T00:00:00-08:00"))
        #expect(boundary.timeIntervalSince(start) == 25 * 60 * 60)
    }

    @Test
    func priorDayAndBoundaryRemainStrict() {
        let before = parse("2026-01-01T23:59:59-08:00")
        let boundary = parkingCalendar.nextBoundary(after: before)
        #expect(parkingCalendar.identifier(for: before) == "2026-01-01")
        #expect(boundary == parse("2026-01-02T00:00:00-08:00"))
        #expect(parkingCalendar.identifier(for: boundary) == "2026-01-02")
        #expect(parkingCalendar.nextBoundary(after: boundary) > boundary)
    }

    private func parse(_ value: String) -> Date {
        guard let date = ISO8601DateFormatter().date(from: value) else {
            fatalError("Invalid test date: \(value)")
        }
        return date
    }
}
